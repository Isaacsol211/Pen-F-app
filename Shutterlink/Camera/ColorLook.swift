import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers

/// A 3D colour lookup table from a `.cube` file (the Adobe/Resolve format most LUTs come in).
/// Photos saved to this device get its look; RAW files and videos are left alone.
struct ColorLUT: Sendable {
    let name: String
    /// Points along each axis (2…128).
    let size: Int
    /// RGBA float32 entries, red changing fastest, as both `.cube` and CIColorCube lay them out.
    let cube: Data

    struct ParseError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// Reads a `.cube` file: `LUT_3D_SIZE n`, optional `TITLE` / `DOMAIN_MIN` / `DOMAIN_MAX`, then n³
    /// lines of "r g b". 1D LUTs and domains other than 0…1 aren't supported.
    static func parse(_ text: String, name: String) throws -> ColorLUT {
        var size = 0
        var values: [Float] = []
        var domainMin: [Float] = [0, 0, 0], domainMax: [Float] = [1, 1, 1]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first else { continue }
            if let red = Float(first) {
                guard size > 0 else { throw ParseError("This file has colour values before its LUT_3D_SIZE line.") }
                guard parts.count >= 3, let green = Float(parts[1]), let blue = Float(parts[2]) else {
                    throw ParseError("This .cube file has a line that isn't three numbers: \(line.prefix(40))")
                }
                values.append(contentsOf: [red, green, blue, 1])
                continue
            }
            switch first.uppercased() {
            case "LUT_3D_SIZE":
                guard parts.count > 1, let n = Int(parts[1]), (2...128).contains(n) else {
                    throw ParseError("LUT_3D_SIZE must be between 2 and 128.")
                }
                size = n
                values.reserveCapacity(n * n * n * 4)
            case "LUT_1D_SIZE":
                throw ParseError("This is a 1D LUT. Shutterlink needs a 3D LUT (a .cube file with LUT_3D_SIZE).")
            case "DOMAIN_MIN":
                domainMin = parts.dropFirst().compactMap { Float($0) }
            case "DOMAIN_MAX":
                domainMax = parts.dropFirst().compactMap { Float($0) }
            default:
                continue  // TITLE, LUT_IN_VIDEO_RANGE and other keywords
            }
        }
        guard size > 0 else { throw ParseError("This isn't a .cube LUT: it has no LUT_3D_SIZE line.") }
        guard domainMin == [0, 0, 0], domainMax == [1, 1, 1] else {
            throw ParseError("This LUT's input range isn't 0 to 1, which Shutterlink can't use yet.")
        }
        guard values.count == size * size * size * 4 else {
            throw ParseError("This LUT should have \(size * size * size) colour values but has \(values.count / 4).")
        }
        let cube = values.withUnsafeBufferPointer { Data(buffer: $0) }
        return ColorLUT(name: name, size: size, cube: cube)
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// The photo with this look, as a JPEG with the original's metadata (date, exposure, GPS,
    /// orientation). Nil when the data isn't an image this device can read.
    func apply(to photo: Data, quality: Double = 0.92) -> Data? {
        guard let source = CGImageSourceCreateWithData(photo as CFData, nil),
              var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let input = CIImage(data: photo, options: [.applyOrientationProperty: false]),
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = input
        filter.cubeDimension = Float(size)
        filter.cubeData = cube
        filter.colorSpace = sRGB
        guard let output = filter.outputImage,
              let rendered = Self.context.createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: sRGB) else { return nil }

        // The pixels are written again: drop the fields that describe the old ones.
        properties[kCGImagePropertyPixelWidth] = nil
        properties[kCGImagePropertyPixelHeight] = nil
        properties[kCGImagePropertyProfileName] = nil
        properties[kCGImageDestinationLossyCompressionQuality] = quality
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, rendered, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }
}

/// The LUTs someone has imported (kept in Application Support/LUTs as `.cube` files) and the one in
/// use, if any. More ▸ Color look picks it; every photo saved to Photos afterwards gets it.
@MainActor @Observable
final class ColorLooks {
    static let shared = ColorLooks()

    private(set) var names: [String] = []
    /// The look in use, or nil for none.
    var selected: String? = UserDefaults.standard.string(forKey: "colorLook") {
        didSet {
            UserDefaults.standard.set(selected, forKey: "colorLook")
            cached = nil
        }
    }

    private var cached: ColorLUT?

    private init() {
        reload()
        if let selected, !names.contains(selected) { self.selected = nil }
    }

    static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "LUTs", directoryHint: .isDirectory)
    }

    private func file(_ name: String) -> URL { Self.folder.appending(path: name + ".cube") }

    private func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        names = files.filter { $0.pathExtension.lowercased() == "cube" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The LUT to apply to the next saved photo, read from its file the first time.
    var active: ColorLUT? {
        guard let selected else { return nil }
        if let cached, cached.name == selected { return cached }
        guard let text = try? String(contentsOf: file(selected), encoding: .utf8),
              let lut = try? ColorLUT.parse(text, name: selected) else { return nil }
        cached = lut
        return lut
    }

    /// Copies a `.cube` file in (replacing one of the same name) and selects it.
    func importCube(from url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw ColorLUT.ParseError("This file isn't text, so it can't be a .cube LUT.")
        }
        let name = url.deletingPathExtension().lastPathComponent
        _ = try ColorLUT.parse(text, name: name)
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file(name), options: .atomic)
        reload()
        cached = nil
        selected = name
    }

    func remove(_ name: String) {
        try? FileManager.default.removeItem(at: file(name))
        if selected == name { selected = nil }
        reload()
    }
}
