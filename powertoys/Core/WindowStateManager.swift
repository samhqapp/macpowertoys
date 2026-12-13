//
//  WindowStateManager.swift
//  powertoys
//

import Foundation
import AppKit
import CoreGraphics
import SamUI

@Observable
@MainActor
final class WindowStateManager {
    static let shared = WindowStateManager()
    static weak var current: WindowStateManager?

    private let userDefaultsPrefix = "windowState"
    private var observers: [NSObjectProtocol] = []
    private let restoredWindows = NSHashTable<NSWindow>.weakObjects()
    private let closedSceneWindows = NSHashTable<NSWindow>.weakObjects()

    var observerOwnerCount: Int { observers.count }

    private init() {
        Self.current = self
        setupObservers()
    }

    deinit {
        MainActor.assumeIsolated {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
        }
    }

    nonisolated static let saveDelay: TimeInterval = 0.5
    nonisolated static let screenChangeQuietPeriod: TimeInterval = 2
    @ObservationIgnored private var pendingSaves: [ObjectIdentifier: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastScreenChange: TimeInterval?

    // A frame moved by a display-mode change (a game, a monitor unplug) is not the owner's choice.
    nonisolated static func shouldSaveFrame(now: TimeInterval, lastScreenChange: TimeInterval?) -> Bool {
        guard let lastScreenChange else { return true }
        return now - lastScreenChange >= screenChangeQuietPeriod
    }

    /// Stage Manager parks a window by tucking it into a screen corner; that spot is never the owner's choice.
    nonisolated static func isMostlyOnScreen(_ frame: NSRect, screenFrames: [NSRect]) -> Bool {
        let onScreen = screenFrames.reduce(0) { sum, screen in
            let part = frame.intersection(screen)
            return sum + (part.isNull ? 0 : part.width * part.height)
        }
        return onScreen * 2 >= frame.width * frame.height && onScreen > 0
    }

    private var screenChangeAllowsSave: Bool {
        Self.shouldSaveFrame(now: ProcessInfo.processInfo.systemUptime, lastScreenChange: lastScreenChange)
    }

    private func scheduleSave(for window: NSWindow) {
        let id = ObjectIdentifier(window)
        pendingSaves.removeValue(forKey: id)?.cancel()
        guard restoredWindows.contains(window), screenChangeAllowsSave else { return }
        pendingSaves[id] = Task { [weak self, weak window] in
            try? await Task.sleep(nanoseconds: UInt64(Self.saveDelay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.pendingSaves[id] = nil
            guard let window, self.screenChangeAllowsSave else { return }
            self.saveState(for: window)
        }
    }

    /// A move saves only after `saveDelay`, so a quit or a permission reopen right after it would lose the place.
    func saveOpenWindows() {
        guard screenChangeAllowsSave else { return }
        for window in NSApp.windows where window.isVisible {
            pendingSaves.removeValue(forKey: ObjectIdentifier(window))?.cancel()
            saveState(for: window)
        }
    }

    private func flushPendingSave(for window: NSWindow) {
        guard let task = pendingSaves.removeValue(forKey: ObjectIdentifier(window)) else { return }
        task.cancel()
        if screenChangeAllowsSave { saveState(for: window) }
    }

    private func setupObservers() {
        let moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let window = notification.object as? NSWindow else { return }
                self.scheduleSave(for: window)
            }
        }

        let resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let window = notification.object as? NSWindow else { return }
                self.scheduleSave(for: window)
            }
        }

        let screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lastScreenChange = ProcessInfo.processInfo.systemUptime
                self.pendingSaves.values.forEach { $0.cancel() }
                self.pendingSaves.removeAll()
            }
        }

        let closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let window = notification.object as? NSWindow else { return }
                self.flushPendingSave(for: window)
                guard !(window is BackgroundToolWindow),
                      let identifier = window.identifier?.rawValue,
                      let id = Self.storageIdentifier(for: identifier), id != "portman" else { return }
                self.closedSceneWindows.add(window)
            }
        }

        observers = [moveObserver, resizeObserver, screenObserver, closeObserver]
    }

    func isClosedSceneWindow(_ window: NSWindow) -> Bool {
        closedSceneWindows.contains(window)
    }

    nonisolated private static let knownWindowIdentifiers = [
        "main",
        "rclone",
        "logs",
        "color-picker",
        "text-extractor",
        "input-devices",
        "portman",
        "mac-tweaks",
        "open-with"
    ]

    nonisolated static func storageIdentifier(for identifier: String) -> String? {
        knownWindowIdentifiers.first { knownIdentifier in
            identifier == knownIdentifier || identifier.hasPrefix("\(knownIdentifier)-")
        }
    }

    nonisolated static func restoresPositionOnly(_ identifier: String) -> Bool {
        storageIdentifier(for: identifier) != nil
    }

    func saveState(for window: NSWindow) {
        guard !AppRuntime.isUITesting else { return }
        guard restoredWindows.contains(window) else { return }
        guard let identifier = window.identifier?.rawValue,
              let storageIdentifier = Self.storageIdentifier(for: identifier) else { return }

        let frame = window.frame
        guard Self.isMostlyOnScreen(frame, screenFrames: NSScreen.screens.map(\.frame)) else { return }
        let screen = window.screen
        let state = WindowState(
            x: frame.origin.x,
            y: frame.origin.y,
            width: frame.size.width,
            height: frame.size.height,
            screenIdentifier: screen.flatMap(Self.screenIdentifier(for:)),
            screenOriginX: screen?.visibleFrame.minX,
            screenOriginY: screen?.visibleFrame.minY
        )

        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: key(for: storageIdentifier))
        }
    }

    func restoreState(for window: NSWindow) {
        // A newly attached scene root can reuse its native window object.
        closedSceneWindows.remove(window)
        guard !AppRuntime.isUITesting else { return }
        guard !restoredWindows.contains(window) else { return }
        guard let identifier = window.identifier?.rawValue,
              let storageIdentifier = Self.storageIdentifier(for: identifier) else { return }
        defer { restoredWindows.add(window) }

        let data = Self.storedStateData(for: storageIdentifier, in: .standard)
        guard let data,
              let state = try? JSONDecoder().decode(WindowState.self, from: data) else {
            return
        }

        var frame = NSRect(x: state.x, y: state.y, width: state.width, height: state.height)

        if let canvas = SamWindowCanvas.appTool(storageIdentifier), canvas.resizable {
            // A resizable window keeps the user's size, never below its canvas minimum.
            frame.size.width = max(frame.width, canvas.size.width)
            frame.size.height = max(frame.height, canvas.size.height)
        } else if Self.restoresPositionOnly(storageIdentifier) {
            frame = Self.positionOnlyFrame(saved: frame, currentSize: window.frame.size)
        }

        if let savedScreenIdentifier = state.screenIdentifier,
           let savedScreenOriginX = state.screenOriginX,
           let savedScreenOriginY = state.screenOriginY,
           let screen = NSScreen.screens.first(where: {
               Self.screenIdentifier(for: $0) == savedScreenIdentifier
           }) {
            frame.origin.x += screen.visibleFrame.minX - savedScreenOriginX
            frame.origin.y += screen.visibleFrame.minY - savedScreenOriginY
            window.setFrame(Self.clamped(frame, to: screen.visibleFrame), display: false)
            return
        }

        window.setFrame(Self.frameOnSurvivingScreen(
            frame, visibleFrames: NSScreen.screens.map(\.visibleFrame),
            currentScreen: window.screen?.visibleFrame
        ), display: false)
    }

    static func storedStateData(for storageIdentifier: String, in defaults: UserDefaults) -> Data? {
        defaults.data(forKey: "windowState.\(storageIdentifier)")
    }

    private static func screenIdentifier(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[
            NSDeviceDescriptionKey("NSScreenNumber")
        ] as? NSNumber else { return nil }
        let displayID = CGDirectDisplayID(number.uint32Value)
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private func key(for windowId: String) -> String {
        "\(userDefaultsPrefix).\(windowId)"
    }
}

private struct WindowState: Codable {
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat
    let screenIdentifier: String?
    let screenOriginX: CGFloat?
    let screenOriginY: CGFloat?
}
