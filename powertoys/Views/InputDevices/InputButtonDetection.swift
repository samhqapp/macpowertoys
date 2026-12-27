import AppKit
import SamUI
import SwiftUI

/// Waits for one press of a mouse button or one wheel tilt over the app's window. It needs no permission.
@Observable
@MainActor
final class InputButtonListener {
    private(set) var isListening: Bool
    @ObservationIgnored private var monitor: Any?

    init(isListening: Bool = false) { self.isListening = isListening }

    /// `heard` gets the button and, when macOS names it, the mouse that sent it.
    func start(_ heard: @escaping (_ button: Int, _ mouse: String?) -> Void) {
        guard monitor == nil else { return }
        isListening = true
        InputDevicesManager.shared.setListening(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                guard event.keyCode == UInt16(InputCleaningLock.escapeKey) else { return event }
                stop()
                return nil
            }
            let source = event.cgEvent
            guard let button = event.type == .scrollWheel ? source.flatMap(InputSenderCache.tilt) : event.buttonNumber
            else { return event }
            stop()
            var senders = InputSenderCache()
            heard(button, source.flatMap { senders.mouse(behind: $0) })
            return nil
        }
    }

    func stop() {
        guard isListening else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isListening = false
        InputDevicesManager.shared.setListening(false)
    }
}

/// "Detect extra button". While it listens the same row shows what to press, so nothing around it moves.
struct InputDetectRow: View {
    let listener: InputButtonListener
    let heard: (_ button: Int, _ mouse: String?) -> Void

    private var listening: Bool { listener.isListening }

    var body: some View {
        SamLinearAppletRow(listening ? "Press any extra mouse button or tilt wheel · Esc to cancel" : "Detect extra button",
                           systemImage: "computermouse") {
            if !listening {
                Button("Detect") { listener.start(heard) }.buttonStyle(SamLinearButtonStyle(.soft))
                    .help("Add a button that is not in the list.")
            }
        }
        .minimumScaleFactor(0.75)
        .background { if listening { InputListeningMark() } }
        .contentShape(Rectangle())
        .onTapGesture { listener.stop() }
        .help(listening ? "Click to cancel" : "")
        .accessibilityAction(.escape) { listener.stop() }
        .onDisappear { listener.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in listener.stop() }
    }
}

/// The live highlight of a listening row: 3 pt clear of the group's border and of both dividers, with corners concentric
/// to the group's. The dashed line and the fill breathe slowly; with Reduce Motion they stay still.
private struct InputListeningMark: View {
    /// From the row's edge, whose first point is the border at the sides and the divider at the top.
    private static let inset = SamLinearSpace.tight
    private static let hairline: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDim = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SamLinearMetrics.appletGroupRadius - Self.inset, style: .continuous)
        shape.fill(SamLinearColor.accent.opacity(0.08))
            .overlay { shape.strokeBorder(SamLinearColor.accent.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
            .padding([.horizontal, .top], Self.inset)
            .padding(.bottom, Self.inset - Self.hairline)
            .opacity(isDim ? 0.45 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) { isDim = true }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}
