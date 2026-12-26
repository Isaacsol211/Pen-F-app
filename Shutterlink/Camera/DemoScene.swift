import CoreGraphics
import CoreImage
import Foundation

/// Everything about the settings that shows in the demo picture.
struct DemoLook: Equatable {
    var aperture: Double
    /// How long the shutter is open; nil for an open-ended exposure (the pinwheel is all blur).
    var seconds: Double?
    var stops: Double
    var iso: Double
    var whiteBalance: String
    var tone: String
    /// 0 = the pinwheel is in focus, 1 = the town behind it.
    var focus: Double

    init(_ settings: DemoSettings, focus: Double) {
        aperture = settings.aperture
        seconds = settings.seconds
        stops = settings.stops
        iso = settings.iso
        whiteBalance = settings.values["wbvalue"] ?? "0"
        tone = settings.values["colortone"] ?? "natural"
        self.focus = focus
    }
}

/// The demo camera's view, drawn by the app: a spinning pinwheel in front of a harbour town at dusk.
/// Opening the aperture turns the town's lights into discs, a slow shutter smears the pinwheel, and
/// exposure, ISO, white balance and picture mode do what they do on a camera.
/// Not thread-safe: use it from one queue.
final class DemoScene {
    /// Photos are this size; live view is 640×480.
    static let size = CGSize(width: 1600, height: 1200)
    static let liveScale = 0.4
    /// Middle of the pinwheel and its radius (origin bottom left).
    private static let hub = CGPoint(x: 1010, y: 680)
    private static let radius = 300.0
    /// Turns a second.
    private static let speed = 0.8

    private let context = CIContext(options: [.cacheIntermediates: false])
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private lazy var town = draw(Self.size, Self.drawTown)
    private lazy var lights = draw(Self.size, Self.drawLights)
    private lazy var stick = draw(Self.size, Self.drawStick)
    private lazy var wheel = draw(CGSize(width: Self.radius * 2.2, height: Self.radius * 2.2), Self.drawWheel)

    /// The layers with depth and motion blur in them, kept while the settings that shape them stay the
    /// same, so a live-view frame only has to turn the wheel and develop the picture.
    private struct Layers {
        var aperture, focus: Double
        var seconds: Double?
        var back, stick, wheel: CGImage
    }
    private var kept: Layers?

    /// Whether a tap (0…1, origin top left) lands on the pinwheel rather than on the town.
    static func isPinwheel(_ p: CGPoint) -> Bool {
        let x = p.x * size.width - hub.x, y = (1 - p.y) * size.height - hub.y
        return hypot(x, y) < radius || (abs(x) < 50 && y < 0)
    }

    /// The picture at `time` seconds, as the camera would take it.
    func jpeg(_ look: DemoLook, at time: Double, live: Bool) -> Data? {
        let scale = live ? Self.liveScale : 1
        guard let layers = layers(look, scale: scale, keep: live) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: Self.size.width * scale, height: Self.size.height * scale)
        let side = CGFloat(layers.wheel.width) / 2
        let turn = CGAffineTransform(translationX: Self.hub.x * scale, y: Self.hub.y * scale)
            .rotated(by: -time * Self.speed * 2 * .pi)
            .translatedBy(x: -side, y: -side)
        let picture = CIImage(cgImage: layers.wheel).transformed(by: turn)
            .composited(over: CIImage(cgImage: layers.stick))
            .composited(over: CIImage(cgImage: layers.back))
            .cropped(to: frame)
        let developed = develop(picture, look, frame: frame, grainSeed: time)
        return context.jpegRepresentation(of: developed, colorSpace: sRGB,
                                          options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): live ? 0.8 : 0.92])
    }

    // MARK: - Depth and motion

    private func layers(_ look: DemoLook, scale: Double, keep: Bool) -> Layers? {
        if keep, let kept, kept.aperture == look.aperture, kept.focus == look.focus, kept.seconds == look.seconds { return kept }
        /// Blur radius of a layer this far (0…1) from the plane of focus.
        func blur(_ distance: Double) -> Double { max(0, 52 / look.aperture * distance - 1.6) * scale }
        let frame = CGRect(x: 0, y: 0, width: Self.size.width * scale, height: Self.size.height * scale)
        let far = blur(1 - look.focus), near = blur(look.focus)
        // The lights are far brighter than white, so out of focus they stay bright discs.
        let glow = defocused(CIImage(cgImage: lights).applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: min(4.2, 0.6 + far / scale * 0.22)]),
                             far, scale: scale, frame: frame)
        let back = glow.applyingFilter("CIAdditionCompositing", parameters: [
            kCIInputBackgroundImageKey: defocused(CIImage(cgImage: town), far, scale: scale, frame: frame, opaque: true),
        ])
        guard let spun = spin(look.seconds, scale: scale) else { return nil }
        let square = CGRect(x: 0, y: 0, width: spun.width, height: spun.height)
        guard let backImage = context.createCGImage(back, from: frame, format: .RGBA8, colorSpace: sRGB),
              let stickImage = context.createCGImage(defocused(CIImage(cgImage: stick), near, scale: scale, frame: frame), from: frame,
                                                     format: .RGBA8, colorSpace: sRGB),
              let wheelImage = context.createCGImage(defocused(CIImage(cgImage: spun), near, scale: 1, frame: square), from: square,
                                                     format: .RGBA8, colorSpace: sRGB) else { return nil }
        let made = Layers(aperture: look.aperture, focus: look.focus, seconds: look.seconds,
                          back: backImage, stick: stickImage, wheel: wheelImage)
        if keep { kept = made }
        return made
    }

    private func defocused(_ image: CIImage, _ radius: Double, scale: Double, frame: CGRect, opaque: Bool = false) -> CIImage {
        let scaled = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale])
        guard radius > 0.3 else { return scaled.cropped(to: frame) }
        return (opaque ? scaled.clampedToExtent() : scaled)
            .applyingFilter("CIDiscBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: frame)
    }

    /// The pinwheel as it smears while the shutter is open. Averaging the wheel with itself turned by
    /// twice the angle each time makes 2ⁿ positions out of n steps.
    private func spin(_ seconds: Double?, scale: Double) -> CGImage? {
        let side = (CGFloat(wheel.width) * scale).rounded()
        let turn = min((seconds ?? 60) * Self.speed, 1) * 2 * .pi
        let steps = turn < 0.01 ? 0 : min(8, max(1, Int(log2(turn * Self.radius * scale / 2).rounded(.up))))
        var image = draw(CGSize(width: side, height: side)) { ctx in
            ctx.interpolationQuality = .high
            ctx.draw(self.wheel, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        for step in 0..<steps {
            let angle = turn * Double(1 << step) / Double(1 << steps)
            let once = image
            image = draw(CGSize(width: side, height: side)) { ctx in
                ctx.interpolationQuality = .high
                ctx.setAlpha(0.5)
                ctx.setBlendMode(.plusLighter)
                let whole = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
                ctx.translateBy(x: side / 2, y: side / 2)
                ctx.draw(once, in: whole)
                ctx.rotate(by: -angle)
                ctx.draw(once, in: whole)
            }
        }
        return image
    }

    // MARK: - Exposure and colour

    private static let kelvin: [String: Double] = ["18": 5600, "16": 7600, "17": 6500, "20": 3000, "35": 4000, "23": 5900]
    /// The colour of the scene's own light, which Auto white balance finds.
    private static let sceneKelvin = 5000.0

    private func develop(_ picture: CIImage, _ look: DemoLook, frame: CGRect, grainSeed: Double) -> CIImage {
        var image = picture
        // Past three stops over there's nothing more to see than white.
        let stops = min(look.stops, 3)
        if stops != 0 { image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: stops]) }
        if let kelvin = Self.kelvin[look.whiteBalance] {
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: kelvin, y: 0), "inputTargetNeutral": CIVector(x: Self.sceneKelvin, y: 0),
            ])
        }
        let tone: (saturation: Double, contrast: Double)? = switch look.tone {
        case "vivid": (1.35, 1.08)
        case "i_finish": (1.18, 1.03)
        case "flat": (0.72, 0.84)
        case "monotone": (0, 1.05)
        default: nil
        }
        if let tone {
            image = image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: tone.saturation,
                                                                        kCIInputContrastKey: tone.contrast])
        }
        // Noise shows from about ISO 1600: grey grain around the middle, which soft light leaves alone.
        let noise = min(0.6, max(0, log2(look.iso / 1000)) * 0.12)
        if noise > 0 {
            // A different part of the grain for each picture.
            let offset = CGAffineTransform(translationX: -(grainSeed * 977).truncatingRemainder(dividingBy: 1) * Self.grainMargin,
                                           y: -(grainSeed * 613).truncatingRemainder(dividingBy: 1) * Self.grainMargin)
            let middle = 0.5 - noise / 2
            let grain = grain.transformed(by: offset).applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: noise, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: noise, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: noise, w: 0),
                "inputBiasVector": CIVector(x: middle, y: middle, z: middle, w: 0),
            ])
            image = grain.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: image])
        }
        return image.cropped(to: frame)
    }

    private static let grainMargin = 200.0

    /// Grey grain centred on the middle, a little larger than a photo.
    private lazy var grain: CIImage = {
        let width = Int(Self.size.width + Self.grainMargin), height = Int(Self.size.height + Self.grainMargin)
        var dice = Dice(state: 3)
        var pixels = Data(count: width * height)
        for i in pixels.indices {
            let n = dice.next()
            pixels[i] = UInt8(((n >> 24 & 0xFF) + (n >> 40 & 0xFF)) / 2)
        }
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                            provider: CGDataProvider(data: pixels as CFData)!, decode: nil, shouldInterpolate: false,
                            intent: .defaultIntent)!
        // The numbers as they are, not as sRGB greys.
        return CIImage(cgImage: image, options: [.colorSpace: NSNull()])
    }()

    // MARK: - Drawing

    private func draw(_ size: CGSize, _ paint: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        paint(ctx)
        return ctx.makeImage()!
    }

    private static func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, alpha: alpha)
    }

    /// The same "random" numbers every time, so the town never changes.
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (state ^ (state >> 29)) &* 0xBF58_476D_1CE4_E5B9
        }
    }

    private static let shore = 430.0

    /// The hills' outline, `height` above the shore.
    private static func ridge(_ height: Double, _ phase: Double, rough: Double) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: shore))
        for x in stride(from: 0.0, through: size.width, by: 8) {
            let wave = sin(x / 310 + phase) * 0.32 + sin(x / 127 + phase * 2.3) * 0.13 + sin(x / 41 + phase * 4.1) * 0.035 * rough
            path.addLine(to: CGPoint(x: x, y: shore + height * (0.62 + wave)))
        }
        path.addLine(to: CGPoint(x: size.width, y: shore))
        path.closeSubpath()
        return path
    }

    private static func gradient(_ ctx: CGContext, _ stops: [(Double, CGColor)], from: CGPoint, to: CGPoint) {
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.1) as CFArray,
                                  locations: stops.map { CGFloat($0.0) })!
        ctx.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func drawTown(_ ctx: CGContext) {
        // Sky, with the last light low on the left.
        gradient(ctx, [(0, color(0xE8965A)), (0.16, color(0xC97B6B)), (0.42, color(0x6C6690)), (1, color(0x1E2B52))],
                 from: CGPoint(x: 0, y: shore + 40), to: CGPoint(x: 0, y: size.height))
        let sun = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                             colors: [color(0xFFD9A0, 0.75), color(0xFFB070, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(sun, startCenter: CGPoint(x: 360, y: shore + 90), startRadius: 0,
                               endCenter: CGPoint(x: 360, y: shore + 90), endRadius: 620, options: [])
        // Thin clouds, lit from below.
        var dice = Dice(state: 7)
        for _ in 0..<16 {
            let y = Double.random(in: 740...1130, using: &dice), w = Double.random(in: 240...620, using: &dice)
            let x = Double.random(in: -200...1500, using: &dice)
            ctx.setFillColor(color(0xF0A88C, Double.random(in: 0.05...0.14, using: &dice)))
            ctx.fillEllipse(in: CGRect(x: x, y: y, width: w, height: Double.random(in: 8...22, using: &dice)))
        }
        ctx.setFillColor(color(0x565479)); ctx.addPath(ridge(330, 0.7, rough: 0.5)); ctx.fillPath()
        ctx.setFillColor(color(0x343A5E)); ctx.addPath(ridge(210, 2.6, rough: 1)); ctx.fillPath()
        // Water, holding the sky's colours.
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: size.width, height: shore))
        gradient(ctx, [(0, color(0xA86E63)), (0.35, color(0x55537A)), (1, color(0x161F3D))],
                 from: CGPoint(x: 0, y: shore), to: .zero)
        for _ in 0..<420 {
            let y = shore * pow(Double.random(in: 0...1, using: &dice), 0.8), near = 1 - y / shore
            let w = 30 + 150 * near
            ctx.setFillColor(color(Bool.random(using: &dice) ? 0xF2B48E : 0x10182F, Double.random(in: 0.05...0.2, using: &dice)))
            ctx.fillEllipse(in: CGRect(x: Double.random(in: -80...1600, using: &dice), y: y, width: w, height: 1.5 + 5 * near))
        }
        ctx.restoreGState()
        // Houses along the shore and a church.
        var x = 0.0
        while x < size.width {
            let w = Double.random(in: 26...62, using: &dice), h = Double.random(in: 26...74, using: &dice)
            ctx.setFillColor(color([0x23284A, 0x2B2F52, 0x1D2342][Int.random(in: 0...2, using: &dice)]))
            ctx.fill(CGRect(x: x, y: shore - 4, width: w + 1, height: h))
            ctx.move(to: CGPoint(x: x - 3, y: shore + h - 5))
            ctx.addLine(to: CGPoint(x: x + w / 2, y: shore + h + 14))
            ctx.addLine(to: CGPoint(x: x + w + 3, y: shore + h - 5))
            ctx.fillPath()
            x += w
        }
        ctx.setFillColor(color(0x1D2342))
        ctx.fill(CGRect(x: 470, y: shore, width: 40, height: 128))
        ctx.move(to: CGPoint(x: 464, y: shore + 126)); ctx.addLine(to: CGPoint(x: 490, y: shore + 206))
        ctx.addLine(to: CGPoint(x: 516, y: shore + 126)); ctx.fillPath()
    }

    /// Windows and street lamps, and their reflections: a layer of its own because they are so bright.
    private static func drawLights(_ ctx: CGContext) {
        var dice = Dice(state: 42)
        let warm: [UInt32] = [0xFFC46B, 0xFFD89A, 0xFFAE52, 0xFFE9C4, 0xFF8A5C, 0x9FD8FF]
        func lamp(_ x: Double, _ y: Double, _ r: Double, _ hex: UInt32) {
            ctx.setFillColor(color(hex, 0.9))
            ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        }
        for _ in 0..<70 {
            let x = Double.random(in: 0...1600, using: &dice)
            lamp(x, shore + Double.random(in: 8...58, using: &dice), Double.random(in: 2...3.4, using: &dice), warm.randomElement(using: &dice)!)
        }
        // Up the hillside.
        for _ in 0..<26 {
            lamp(Double.random(in: 0...1600, using: &dice), shore + Double.random(in: 64...120, using: &dice),
                 Double.random(in: 1.4...2.4, using: &dice), warm.randomElement(using: &dice)!)
        }
        // Lamps on the quay, each with a broken line of light in the water.
        for i in 0..<15 {
            let x = 40 + Double(i) * 109 + Double.random(in: -22...22, using: &dice), hex = warm[i % warm.count]
            lamp(x, shore + 20, 4.4, hex)
            var y = shore - 16
            while y > shore - 190 {
                let fade = (y - shore + 190) / 190
                ctx.setFillColor(color(hex, 0.34 * fade))
                ctx.fillEllipse(in: CGRect(x: x - 9 + Double.random(in: -7...7, using: &dice), y: y, width: 18, height: 3))
                y -= Double.random(in: 8...15, using: &dice)
            }
        }
    }

    private static func drawStick(_ ctx: CGContext) {
        ctx.saveGState()
        ctx.clip(to: CGRect(x: hub.x - 9, y: 0, width: 18, height: hub.y))
        gradient(ctx, [(0, color(0xF1E3C6)), (0.5, color(0xD2B78C)), (1, color(0x8A6C4A))],
                 from: CGPoint(x: hub.x - 9, y: 0), to: CGPoint(x: hub.x + 9, y: 0))
        ctx.restoreGState()
    }

    /// Four folded paper blades, seen from the front.
    private static func drawWheel(_ ctx: CGContext) {
        let r = radius, middle = radius * 1.1
        let papers: [(front: UInt32, back: UInt32)] = [(0xFFB02E, 0xC9770F), (0xF2EDE0, 0xB9B2A2), (0xF0604D, 0xAE3527), (0x3FB6B0, 0x1F7672)]
        ctx.translateBy(x: middle, y: middle)
        for (i, paper) in papers.enumerated() {
            ctx.saveGState()
            ctx.rotate(by: Double(i) * .pi / 2)
            // The sheet's flat half.
            ctx.move(to: .zero)
            ctx.addLine(to: CGPoint(x: r * 0.96, y: 0))
            ctx.addLine(to: CGPoint(x: r * 0.71, y: r * 0.71))
            ctx.closePath()
            ctx.setFillColor(color(paper.back)); ctx.fillPath()
            // The corner folded over to the middle, bulging towards the camera.
            let fold = CGMutablePath()
            fold.move(to: .zero)
            fold.addQuadCurve(to: CGPoint(x: r * 0.71, y: r * 0.71), control: CGPoint(x: r * 0.62, y: r * 0.06))
            fold.addQuadCurve(to: .zero, control: CGPoint(x: r * 0.2, y: r * 0.52))
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 14, color: color(0x000000, 0.4))
            ctx.addPath(fold); ctx.setFillColor(color(paper.front)); ctx.fillPath()
            ctx.restoreGState()
            ctx.addPath(fold); ctx.clip()
            gradient(ctx, [(0, color(0xFFFFFF, 0.34)), (0.5, color(0xFFFFFF, 0)), (1, color(0x000000, 0.22))],
                     from: CGPoint(x: r * 0.22, y: r * 0.5), to: CGPoint(x: r * 0.55, y: r * 0.15))
            ctx.restoreGState()
        }
        ctx.setFillColor(color(0x2A2622)); ctx.fillEllipse(in: CGRect(x: -21, y: -21, width: 42, height: 42))
        ctx.setFillColor(color(0xF6D9A0)); ctx.fillEllipse(in: CGRect(x: -14, y: -14, width: 28, height: 28))
    }
}
