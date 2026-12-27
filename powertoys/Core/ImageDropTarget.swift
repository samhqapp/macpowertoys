import AppKit
import UniformTypeIdentifiers

/// Lets a menu bar icon take images and PDF files. A drag that rests on the icon opens the panel, because a click
/// in Finder to start the drag closes a panel that is already open.
final class ImageDropTarget: NSObject, NSWindowDelegate, NSDraggingDestination {
    private let canAccept: () -> Bool
    private let openPanel: () -> Void
    private let accept: (TextImageSource?) -> Bool
    private var opening: Task<Void, Never>?

    init(canAccept: @escaping () -> Bool, openPanel: @escaping () -> Void, accept: @escaping (TextImageSource?) -> Bool) {
        self.canAccept = canAccept
        self.openPanel = openPanel
        self.accept = accept
    }

    func attach(to window: NSWindow?) {
        window?.registerForDraggedTypes([.fileURL, .png, .tiff, .pdf])
        window?.delegate = self
    }

    static func canRead(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier, UTType.pdf.identifier],
        ]) || pasteboard.availableType(from: [.png, .tiff, .pdf]) != nil
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        opening?.cancel()
        guard canAccept(), Self.canRead(sender.draggingPasteboard) else { return [] }
        opening = Task { [canAccept, openPanel] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled, canAccept() { openPanel() }
        }
        return .copy
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        canAccept() && Self.canRead(sender.draggingPasteboard) ? .copy : []
    }

    func draggingExited(_ sender: NSDraggingInfo?) { opening?.cancel() }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        performDrop(from: sender.draggingPasteboard)
    }

    func performDrop(from pasteboard: NSPasteboard) -> Bool {
        opening?.cancel()
        guard canAccept() else { return false }
        // A quick drop beats the hover timer. The panel shows both success and failure.
        openPanel()
        return accept(TextImageSource(pasteboard: pasteboard))
    }
}
