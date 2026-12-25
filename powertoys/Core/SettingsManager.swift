//
//  SettingsManager.swift
//  powertoys
//

import Foundation
import AppKit
import SwiftUI

extension Notification.Name {
    static let toolEnablementChanged = Notification.Name("toolEnablementChanged")
}

@Observable
@MainActor
final class SettingsManager {
    static let shared = SettingsManager()

    private let defaults = UserDefaults.standard
    private(set) var disabledToolIDs: Set<String>
    private(set) var transitioningToolIDs: Set<String> = []

    private init() {
        disabledToolIDs = Set(UserDefaults.standard.stringArray(forKey: "powertoys.disabledTools") ?? [])
    }

    func isToolEnabled(_ toolID: String) -> Bool {
        if let companion = Companion.toolID { return companion == toolID }
        // A separate app is on while it is installed, also when its tool was off inside an older MacPowerToys.
        return !disabledToolIDs.contains(toolID) || SeparateApps.shared.tool(toolID) != nil
    }

    func isToolTransitioning(_ toolID: String) -> Bool {
        transitioningToolIDs.contains(toolID)
    }

    func setToolEnabled(_ enabled: Bool, for toolID: String) {
        guard enabled != isToolEnabled(toolID) else { return }
        persistToolEnabled(enabled, toolID: toolID)

        guard !AppRuntime.isRunningTests else { return }
        postEnablementChange(enabled, toolID: toolID)
        applyLifecycle(enabled: enabled, toolID: toolID)
        if !enabled { AppDelegate.closeAllToolWindows(toolID) }
    }

    private func persistToolEnabled(_ enabled: Bool, toolID: String) {
        if enabled {
            disabledToolIDs.remove(toolID)
        } else {
            disabledToolIDs.insert(toolID)
        }
        defaults.set(disabledToolIDs.sorted(), forKey: "powertoys.disabledTools")
    }

    private func postEnablementChange(_ enabled: Bool, toolID: String) {
        NotificationCenter.default.post(
            name: .toolEnablementChanged,
            object: toolID,
            userInfo: ["enabled": enabled]
        )
    }

    private func applyLifecycle(enabled: Bool, toolID: String) {
        if let applet = AppletHooks.find(toolID) {
            if enabled { applet.startTracking?() }
            else { applet.stop?() }
            return
        }
        switch toolID {
        case "awake":
            enabled ? AwakeService.shared.resume() : AwakeService.shared.shutdown()
        case "input-devices":
            if enabled { InputDevicesManager.startTrackingIfNeeded() }
            else { InputDevicesManager.current?.stop() }
        case "stage-manager":
            enabled ? StageManagerService.shared.startIfNeeded() : StageManagerService.shared.stop()
        case "text-extractor":
            enabled ? TextExtractorService.shared.prewarm() : TextExtractorService.shared.stop()
        case "color-picker":
            // Launch skips the service while the tool is off, and the shortcut needs it listening.
            if enabled { _ = ColorPickerService.shared }
            ProPackage.setEnabled(enabled, toolID: toolID)
        case "rclone":
            transitioningToolIDs.insert(toolID)
            Task {
                if enabled {
                    let hasOpenWindow = NSApp.windows.contains {
                        ToolActionRouter.windowIdentifier($0.identifier?.rawValue, matches: toolID)
                    }
                    if hasOpenWindow || UserDefaults.standard.bool(forKey: "tool.rclone.startAtLaunch") {
                        await RcloneJobManager.shared.start()
                    }
                } else {
                    await RcloneJobManager.shared.shutdown()
                }
                transitioningToolIDs.remove(toolID)
            }
        default:
            ProPackage.setEnabled(enabled, toolID: toolID)
        }
    }
}
