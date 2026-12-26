import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Images and PDF files to read text from: the clipboard, or files and image data dropped on the menu bar panel.
nonisolated enum TextImageSource: Sendable {
    case files([URL])
    case data([Data])

    static let dropTypes: [UTType] = [.fileURL, .image, .pdf]

    init?(pasteboard: NSPasteboard) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            // A copied file also puts its Finder icon on the clipboard, which must not be read instead.
            self.init(files: urls)
        } else if let type = pasteboard.types?.first(where: { UTType($0.rawValue).map(Self.isReadable) == true }),
                  let data = pasteboard.data(forType: type) {
            self = .data([data])
        } else { return nil }
    }

    init?(files: [URL]) {
        let readable = files.filter { UTType(filenameExtension: $0.pathExtension).map(Self.isReadable) == true }
        guard !readable.isEmpty else { return nil }
        self = .files(readable)
    }

    @MainActor init?(providers: [NSItemProvider]) async {
        var files: [URL] = [], items: [Data] = []
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                if let data = await Self.load(.fileURL, from: provider), let url = URL(dataRepresentation: data, relativeTo: nil) {
                    files.append(url)
                }
            } else if let type = provider.registeredTypeIdentifiers.compactMap({ UTType($0) }).first(where: Self.isReadable),
                      let data = await Self.load(type, from: provider) {
                items.append(data)
            }
        }
        if !files.isEmpty { self.init(files: files) } else if !items.isEmpty { self = .data(items) } else { return nil }
    }

    private static func isReadable(_ type: UTType) -> Bool { type.conforms(to: .image) || type.conforms(to: .pdf) }

    @MainActor private static func load(_ type: UTType, from provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(for: type) { data, _ in continuation.resume(returning: data) }
        }
    }

    @concurrent func pages() async -> [TextImagePage] {
        let items = switch self {
        case .files(let urls): urls.compactMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
        case .data(let items): items
        }
        return items.flatMap { data -> [TextImagePage] in
            guard let document = TextImagePage.pdf(data) else { return [TextImagePage(data: data, pdfPage: nil)] }
            // shortcut: reads the first 50 pages of a PDF; add progress and a Stop button before raising it.
            return (1...max(1, min(document.numberOfPages, 50))).map { TextImagePage(data: data, pdfPage: $0) }
        }
    }
}

/// One image or one PDF page, drawn only when its turn comes.
nonisolated struct TextImagePage: Sendable {
    let data: Data
    let pdfPage: Int?
    private static let maximumSide: CGFloat = 8000

    static func pdf(_ data: Data) -> CGPDFDocument? {
        data.starts(with: Data("%PDF".utf8)) ? CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init) : nil
    }

    @concurrent func image() async -> CGImage? {
        guard let pdfPage else {
            // The thumbnail call also turns a photo upright and keeps a huge image inside the size limit.
            return CGImageSourceCreateWithData(data as CFData, nil).flatMap {
                CGImageSourceCreateThumbnailAtIndex($0, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: Self.maximumSide,
                ] as CFDictionary)
            }
        }
        guard let page = Self.pdf(data)?.page(at: pdfPage) else { return nil }
        let box = page.getBoxRect(.cropBox)
        let isSideways = page.rotationAngle % 180 != 0
        let size = isSideways ? CGSize(width: box.height, height: box.width) : box.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(2.5, Self.maximumSide / max(size.width, size.height))
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }
}
