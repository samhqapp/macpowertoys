// Keeps the edges of icon tiles clean.
//   swift scripts/icon_edges.swift render <source.icon> <out.png or out.icns>   without the light rim that Icon Composer draws
//   swift scripts/icon_edges.swift check <image>...                             fails on a square corner or a light edge
import AppKit

struct Failure: Error, CustomStringConvertible { let description: String }

/// Pixels as 0...255 values, not multiplied by alpha.
struct Bitmap {
    let width: Int, height: Int, space: CGColorSpace
    var rgb: [SIMD3<Double>], alpha: [Double]

    init(_ path: String) throws {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure(description: "\(path): not an image") }
        width = image.width; height = image.height
        space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure(description: "\(path): cannot be drawn") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        alpha = (0..<width * height).map { Double(bytes[$0 * 4 + 3]) }
        rgb = []
        for i in alpha.indices {
            let value = SIMD3(Double(bytes[i * 4]), Double(bytes[i * 4 + 1]), Double(bytes[i * 4 + 2]))
            rgb.append(alpha[i] > 0 ? value * (255 / alpha[i]) : value)
        }
    }

    func image() throws -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in alpha.indices {
            for c in 0..<3 { bytes[i * 4 + c] = UInt8((min(max(rgb[i][c], 0), 255) * alpha[i] / 255).rounded()) }
            bytes[i * 4 + 3] = UInt8(alpha[i])
        }
        let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let image = context?.makeImage() else { throw Failure(description: "The icon cannot be drawn") }
        return image
    }

    func light(_ x: Int, _ y: Int) -> Double {
        let value = rgb[min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)]
        return value.x * 0.2126 + value.y * 0.7152 + value.z * 0.0722
    }
}

// MARK: - Render

/// Icon Composer lights the edge of every tile. Subtracting an empty tile with the same fill leaves the drawing as it is.
func render(_ document: String, to out: String) throws {
    let isApp = out.hasSuffix(".icns")
    let side = isApp ? 824 : 512 // the tile of a 1024 px app icon
    let xcode = try run("/usr/bin/xcode-select", ["-p"]).trimmingCharacters(in: .whitespacesAndNewlines)
    let tool = URL(fileURLWithPath: xcode).deletingLastPathComponent()
        .appendingPathComponent("Applications/Icon Composer.app/Contents/Executables/ictool").path
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("icon_edges_\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    func export(_ icon: String, _ name: String) throws -> Bitmap {
        let file = work.appendingPathComponent(name).path
        _ = try run(tool, [icon, "--export-image", "--output-file", file, "--platform", "macOS", "--rendition", "Default",
                           "--width", "\(side)", "--height", "\(side)", "--scale", "1", "--design-generation", "27"])
        return try Bitmap(file)
    }
    let empty = work.appendingPathComponent("empty.icon"), json = empty.appendingPathComponent("icon.json")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: document), to: empty)
    guard var info = try JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [String: Any] else { throw Failure(description: "\(document): no icon.json") }
    info["groups"] = [Any]()
    try JSONSerialization.data(withJSONObject: info).write(to: json)

    var icon = try export(document, "icon.png")
    let tile = try export(empty.path, "tile.png"), rim = side * 24 / 512
    for y in 0..<icon.height {
        // The fill runs from top to bottom, so the middle of a row has its true color. The first and last rows are all rim.
        // Icon Composer adds noise of up to 3 levels: the fill is the average of some rows, and a light below 3 is none.
        let middle = min(max(y, rim), icon.height - 1 - rim), near = max(middle - 6, rim)...min(middle + 6, icon.height - 1 - rim)
        let fill = near.reduce(SIMD3<Double>()) { $0 + tile.rgb[$1 * icon.width + icon.width / 2] } / Double(near.count)
        for i in y * icon.width..<(y + 1) * icon.width where icon.alpha[i] > 0 {
            var light = tile.rgb[i] - fill
            for c in 0..<3 { light[c] = light[c] > 3 ? light[c] - 3 : light[c] < -3 ? light[c] + 3 : 0 }
            // The light is white, but a bright fill has no room for all of it. A drawing over the edge got the full light.
            let full = light.max() > -light.min() ? light.max() : light.min()
            for c in 0..<3 where abs(icon.rgb[i][c] - tile.rgb[i][c]) > 40 { light[c] = full }
            icon.rgb[i] -= light
        }
    }
    guard isApp else { return try write(icon.image(), to: out) }

    // macOS 26 and later put an app icon file with 16 and 32 pt pictures on a gray plate, so the smallest is 128 pt.
    let set = work.appendingPathComponent("icon.iconset"), picture = try icon.image()
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for points in [128, 256, 512] {
        for scale in [1, 2] {
            let pixels = points * scale, unit = CGFloat(pixels) / 1024
            guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: icon.space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure(description: "The icon cannot be drawn") }
            context.interpolationQuality = .medium
            context.setShadow(offset: CGSize(width: 0, height: -10 * unit), blur: 20 * unit, color: CGColor(gray: 0, alpha: 0.3))
            context.draw(picture, in: CGRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit))
            guard let image = context.makeImage() else { throw Failure(description: "The icon cannot be drawn") }
            try write(image, to: set.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png").path)
        }
    }
    _ = try run("/usr/bin/iconutil", ["-c", "icns", set.path, "-o", out])
}

func write(_ image: CGImage, to path: String) throws {
    guard let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else {
        throw Failure(description: "\(path): cannot be written")
    }
    CGImageDestinationAddImage(out, image, nil)
    guard CGImageDestinationFinalize(out) else { throw Failure(description: "\(path): cannot be written") }
}

func run(_ tool: String, _ arguments: [String]) throws -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = pipe
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure(description: "\(tool) failed") }
    return String(decoding: output, as: UTF8.self)
}

// MARK: - Check

/// What is wrong with the edges of a tile, or nil. A margin around the tile, as in a Mac app icon, is fine.
func problem(_ image: Bitmap) -> String? {
    let solid = image.alpha.indices.filter { image.alpha[$0] > 127 }
    guard let top = solid.first.map({ $0 / image.width }), let bottom = solid.last.map({ $0 / image.width }) else { return "is empty" }
    let columns = solid.map { $0 % image.width }, left = columns.min()!, right = columns.max()!
    let side = Double(min(right - left, bottom - top) + 1)
    let corner = max(1, Int(side * 0.04))
    for (x, y) in [(left, top), (right - corner + 1, top), (left, bottom - corner + 1), (right - corner + 1, bottom - corner + 1)] {
        for row in y..<y + corner where (x..<x + corner).contains(where: { image.alpha[row * image.width + $0] > 25 }) {
            return "has a corner that is not rounded"
        }
    }
    // Walks from each edge pixel straight in, and in a corner towards the center of its curve.
    let inset = side * 0.3
    var edges = 0, bright = 0
    for i in solid {
        let x = i % image.width, y = i / image.width
        let isEdge = x == 0 || y == 0 || x == image.width - 1 || y == image.height - 1
            || [i - 1, i + 1, i - image.width, i + image.width].contains { image.alpha[$0] <= 127 }
        guard isEdge else { continue }
        let toX = min(max(Double(x), Double(left) + inset), Double(right) - inset) - Double(x)
        let toY = min(max(Double(y), Double(top) + inset), Double(bottom) - inset) - Double(y)
        let length = (toX * toX + toY * toY).squareRoot()
        guard length > inset / 2 else { continue } // a hole inside the drawing
        func light(at depth: Double) -> Double {
            image.light(Int((Double(x) + toX / length * depth).rounded()), Int((Double(y) + toY / length * depth).rounded()))
        }
        edges += 1
        let outer = max(light(at: 0), light(at: side * 0.006), light(at: side * 0.012))
        if outer - light(at: side * 0.06) > 14 { bright += 1 }
    }
    let share = Double(bright) / Double(max(edges, 1))
    // A drawing that crosses the edge, such as the dark ruler on orange, counts for up to 7%. A rim starts at 30%.
    return share > 0.15 ?"has a light edge on \(Int((share * 100).rounded()))% of its outline" : nil
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments.count == 3, arguments[0] == "render" {
        try render(arguments[1], to: arguments[2])
    } else if arguments.count > 1, arguments[0] == "check" {
        let bad = try arguments.dropFirst().compactMap { file in try problem(Bitmap(file)).map { "\(file) \($0)." } }
        guard bad.isEmpty else {
            throw Failure(description: (bad + ["Render it again: swift scripts/icon_edges.swift render <source.icon> <out.png>"]).joined(separator: "\n"))
        }
    } else {
        throw Failure(description: "Usage: icon_edges.swift render <source.icon> <out.png or out.icns> | check <image>...")
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
