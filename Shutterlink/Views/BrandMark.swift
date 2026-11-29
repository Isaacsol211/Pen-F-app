import SwiftUI

/// The Shutterlink aperture mark: the same flat drawing as the app icon and launch screen
/// (tools/make_icon.swift), drawn live so it stays sharp at any size. The opening animation moves
/// `opening`, `twist` and `link`; everywhere else shows it as the icon does.
struct ApertureMark: View {
    /// Opening radius as a fraction of the blade radius (0.41 is the icon).
    var opening: Double = 0.41
    /// Extra turn of the blades in radians: an iris turns as it closes.
    var twist: Double = 0
    /// The amber Wi-Fi arcs off the ring's top-right.
    var showsLink = true
    /// How much of the arcs shows: 0 none, 1 the inner one, 2 both (as on the icon).
    var link: Double = 2
    /// Outline-only rendering in one colour (for faint backgrounds).
    var monochrome: Color?

    private static let seam = Color.black
    /// The icon's amber (#FFB029), a little deeper than the app's accent, so the mark matches the icon.
    private static let amber = Color(red: 1, green: 176 / 255, blue: 41 / 255)
    private static let lightBlade = Color(red: 0.95, green: 0.953, blue: 0.96)
    private static let darkBlade = Color(red: 0.80, green: 0.82, blue: 0.85)

    var body: some View {
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            // Same layout as the launch mark: drawn in a 1024 box, mark centred at 45.5 %, y up.
            let k = side / 1024 * 1.12
            ctx.translateBy(x: (size.width - side) / 2, y: (size.height + side) / 2)
            ctx.scaleBy(x: 1, y: -1)
            draw(in: &ctx, center: CGPoint(x: side * 0.455, y: side * 0.455), k: k)
        }
        .accessibilityHidden(true)
    }

    private func draw(in ctx: inout GraphicsContext, center c: CGPoint, k: CGFloat) {
        func circle(_ r: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: c.x - r * k, y: c.y - r * k, width: 2 * r * k, height: 2 * r * k))
        }
        let accent = monochrome ?? Self.amber
        if monochrome == nil { ctx.fill(circle(340), with: .color(Self.seam)) }
        ctx.stroke(circle(312), with: .color(accent), lineWidth: (monochrome == nil ? 30 : 10) * k)

        let outer = 276 * k
        let inner = outer * max(0.05, min(opening, 0.6))
        let rotation = Double.pi / 12 + twist
        let vertices = (0..<6).map { i -> CGPoint in
            let a = rotation + Double(i) * .pi / 3
            return CGPoint(x: c.x + inner * cos(a), y: c.y + inner * sin(a))
        }
        func rim(_ i: Int) -> CGPoint {
            let a = vertices[(i + 5) % 6], b = vertices[i]
            let len = hypot(b.x - a.x, b.y - a.y)
            let d = CGPoint(x: (b.x - a.x) / len, y: (b.y - a.y) / len)
            let p = CGPoint(x: b.x - c.x, y: b.y - c.y)
            let dot = p.x * d.x + p.y * d.y
            let t = -dot + sqrt(max(0, dot * dot - (p.x * p.x + p.y * p.y - outer * outer)))
            return CGPoint(x: b.x + t * d.x, y: b.y + t * d.y)
        }
        for i in 0..<6 {
            let p0 = rim(i), p1 = rim((i + 1) % 6)
            var blade = Path()
            blade.move(to: vertices[i])
            blade.addLine(to: p0)
            blade.addArc(center: c, radius: outer, startAngle: .radians(atan2(p0.y - c.y, p0.x - c.x)),
                         endAngle: .radians(atan2(p1.y - c.y, p1.x - c.x)), clockwise: false)
            blade.addLine(to: vertices[(i + 1) % 6])
            blade.closeSubpath()
            if let monochrome {
                ctx.stroke(blade, with: .color(monochrome), lineWidth: 6 * k)
                continue
            }
            ctx.fill(blade, with: .color(i % 2 == 0 ? Self.lightBlade : Self.darkBlade))
            ctx.stroke(blade, with: .color(Self.seam), style: StrokeStyle(lineWidth: 12 * k, lineJoin: .round))
        }
        if monochrome == nil {
            var hole = Path()
            hole.addLines(vertices)
            hole.closeSubpath()
            ctx.fill(hole, with: .color(accent))
            ctx.stroke(hole, with: .color(Self.seam), lineWidth: 12 * k)
        }
        if showsLink {
            let origin = CGPoint(x: c.x + 250 * k, y: c.y + 250 * k)
            for (index, r) in [104.0, 176.0].enumerated() {
                // Each arc fades in and travels out a little as it arrives.
                let shown = max(0, min(1, link - Double(index)))
                guard shown > 0 else { continue }
                var arc = Path()
                arc.addArc(center: origin, radius: r * (0.82 + 0.18 * shown) * k, startAngle: .radians(.pi * 0.06),
                           endAngle: .radians(.pi * 0.44), clockwise: false)
                ctx.stroke(arc, with: .color(accent.opacity(shown)), style: StrokeStyle(lineWidth: 46 * k, lineCap: .round))
            }
        }
    }
}

/// Mark + name, as at the top of the Connect screen.
struct BrandLockup: View {
    var markSize: CGFloat = 48

    var body: some View {
        // The design's lockup: the mark at about 30 pt and the name in 18 pt semibold (a little larger
        // on the workspace home).
        let scale = max(1, markSize / 44)
        HStack(spacing: 10) {
            ApertureMark()
                .frame(width: 32 * scale, height: 32 * scale)
            Text("Shutterlink")
                .font(.system(size: 18 * scale, weight: .semibold))
                .foregroundStyle(Theme.text)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Shutterlink")
        .accessibilityAddTraits(.isHeader)
    }
}

/// Continues the launch screen: the same mark in the same place, then the shutter fires (the blades
/// snap shut and open again), the Wi-Fi arcs link up one after the other, the dusk picture and the
/// name come in, and it all clears to the app. About a second and a half; a tap skips it. With
/// Reduce Motion the mark stays still and everything cross-fades.
struct LaunchHandoff: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Shown once per launch.
    @MainActor static var shown = false
    @State private var visible = !LaunchHandoff.shown
    @State private var leaving = false
    @State private var sceneIn = false
    @State private var firing = false

    /// The mark's state as the animation runs; the starting values are the launch screen's.
    private struct Iris {
        var opening = 0.41
        var twist = 0.0
        var link = 2.0
    }

    var body: some View {
        if visible {
            ZStack {
                Theme.background.ignoresSafeArea()
                // The design's launch (101): the dusk picture behind the mark, dimmed, and the name.
                ZStack {
                    DuskScene()
                    LinearGradient(colors: [LiveBackdrop.wash.opacity(0.25), LiveBackdrop.wash.opacity(0.55)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .ignoresSafeArea()
                .opacity(sceneIn ? 1 : 0)
                KeyframeAnimator(initialValue: Iris(), trigger: firing) { iris in
                    ApertureMark(opening: iris.opening, twist: iris.twist, link: iris.link)
                } keyframes: { _ in
                    // Held as on the launch screen, snapped shut like a shutter firing, then open again.
                    KeyframeTrack(\.opening) {
                        LinearKeyframe(0.41, duration: 0.10)
                        CubicKeyframe(0.06, duration: 0.14)
                        SpringKeyframe(0.41, duration: 0.36, spring: .snappy(duration: 0.36))
                    }
                    KeyframeTrack(\.twist) {
                        LinearKeyframe(0, duration: 0.10)
                        CubicKeyframe(-0.35, duration: 0.14)
                        SpringKeyframe(0, duration: 0.36, spring: .snappy(duration: 0.36))
                    }
                    // The arcs drop as it fires and link up again, inner then outer, as it opens.
                    KeyframeTrack(\.link) {
                        LinearKeyframe(2, duration: 0.10)
                        CubicKeyframe(0, duration: 0.10)
                        LinearKeyframe(0, duration: 0.20)
                        CubicKeyframe(1, duration: 0.16)
                        CubicKeyframe(2, duration: 0.16)
                    }
                }
                .frame(width: 180, height: 180)
                .scaleEffect(leaving && !reduceMotion ? 0.88 : 1)
                .overlay(alignment: .bottom) {
                    Text("Shutterlink")
                        .font(.num(40))
                        .tracking(0.8)
                        .foregroundStyle(Theme.text)
                        .fixedSize()
                        .offset(y: sceneIn || reduceMotion ? 46 : 54)
                        .opacity(sceneIn ? 1 : 0)
                }
            }
            .opacity(leaving ? 0 : 1)
            .contentShape(.rect)
            .onTapGesture { leave() }
            .allowsHitTesting(!leaving)
            .accessibilityHidden(true)
            .task {
                LaunchHandoff.shown = true
                if reduceMotion {
                    withAnimation(.easeOut(duration: 0.3)) { sceneIn = true }
                    try? await Task.sleep(for: .milliseconds(900))
                } else {
                    firing = true
                    // The picture comes in as the blades close, like the shot being taken; the
                    // finished mark then holds for half a second.
                    try? await Task.sleep(for: .milliseconds(240))
                    withAnimation(.easeInOut(duration: 0.4)) { sceneIn = true }
                    try? await Task.sleep(for: .milliseconds(960))
                }
                leave()
            }
        }
    }

    private func leave() {
        guard !leaving else { return }
        withAnimation(.easeOut(duration: reduceMotion ? 0.2 : 0.35)) { leaving = true }
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            visible = false
        }
    }
}

/// The design's sample picture, dusk over a lake (dkit.py `scene`), for screens with no live view:
/// the first-run cover, and blurred behind the camera list and connecting screens. Drawn in the
/// design's 390 × 292 space and cropped to fill, like the SVG's `slice`.
struct DuskScene: View {
    var night = false

    var body: some View {
        Canvas { ctx, size in
            let w = 390.0, h = 292.0
            let k = max(size.width / w, size.height / h)
            ctx.translateBy(x: (size.width - w * k) / 2, y: (size.height - h * k) / 2)
            ctx.scaleBy(x: k, y: k)
            func c(_ hex: UInt32) -> Color { Color(hex: hex) }
            let sky: [Gradient.Stop] = night
                ? [.init(color: c(0x04060F), location: 0), .init(color: c(0x0F1530), location: 0.7), .init(color: c(0x1D2347), location: 1)]
                : [.init(color: c(0x0E1430), location: 0), .init(color: c(0x4B4470), location: 0.42),
                   .init(color: c(0xC77F6E), location: 0.7), .init(color: c(0xF3B36F), location: 0.82)]
            ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: 226)),
                     with: .linearGradient(Gradient(stops: sky), startPoint: .zero, endPoint: CGPoint(x: 0, y: 226)))
            let stars: [(Double, Double, Double)] = night
                ? [(22, 30, 1.1), (60, 70, 0.8), (96, 22, 1.4), (130, 96, 0.8), (168, 48, 1.1), (204, 120, 0.9), (236, 30, 1.3),
                   (270, 84, 0.9), (306, 46, 1.2), (340, 110, 0.8), (368, 26, 1), (44, 130, 0.9), (150, 150, 0.7), (290, 150, 0.8)]
                : [(40, 30, 1.1), (110, 18, 1), (170, 54, 1.2), (250, 26, 1), (330, 60, 1.1), (70, 84, 0.8), (300, 100, 0.8)]
            for (x, y, r) in stars {
                ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(.white))
            }
            if night {
                ctx.fill(Path(ellipseIn: CGRect(x: 291, y: 51, width: 18, height: 18)), with: .color(c(0xC9D3E8)))
                ctx.fill(Path(ellipseIn: CGRect(x: 288, y: 49, width: 16, height: 16)), with: .color(c(0x0A0E20)))
            } else {
                ctx.fill(Path(ellipseIn: CGRect(x: 216, y: 144, width: 92, height: 92)), with: .color(c(0xFFE2A6).opacity(0.22)))
                ctx.fill(Path(ellipseIn: CGRect(x: 245, y: 173, width: 34, height: 34)), with: .color(c(0xFFE2A6)))
            }
            func poly(_ pts: [(Double, Double)]) -> Path {
                var p = Path(); p.move(to: CGPoint(x: pts[0].0, y: pts[0].1))
                for q in pts.dropFirst() { p.addLine(to: CGPoint(x: q.0, y: q.1)) }
                p.closeSubpath(); return p
            }
            ctx.fill(poly([(0, 206), (50, 168), (92, 192), (150, 140), (204, 188), (256, 160), (310, 196), (390, 170), (390, 226), (0, 226)]),
                     with: .color(night ? c(0x141A36) : c(0x3A3460)))
            ctx.fill(poly([(0, 222), (70, 200), (140, 216), (210, 194), (290, 218), (390, 204), (390, 226), (0, 226)]),
                     with: .color(night ? c(0x0A0D1C) : c(0x1B1C33)))
            ctx.fill(Path(CGRect(x: 0, y: 224, width: w, height: 68)),
                     with: .linearGradient(Gradient(colors: night ? [c(0x141A36), c(0x05070D)] : [c(0xB97C66), c(0x14172B)]),
                                           startPoint: CGPoint(x: 0, y: 224), endPoint: CGPoint(x: 0, y: 292)))
            if !night {
                var refl = Path()
                refl.move(to: CGPoint(x: 240, y: 234)); refl.addLine(to: CGPoint(x: 284, y: 234))
                refl.move(to: CGPoint(x: 230, y: 247)); refl.addLine(to: CGPoint(x: 294, y: 247))
                refl.move(to: CGPoint(x: 246, y: 262)); refl.addLine(to: CGPoint(x: 278, y: 262))
                ctx.stroke(refl, with: .color(c(0xFFE2A6).opacity(0.6)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The design's backdrop with no live view (103, 104): the dusk picture blurred and dimmed, fading to
/// near-black at the bottom.
struct DuskBackdrop: View {
    var dim = 0.35

    var body: some View {
        ZStack {
            Theme.background
            DuskScene()
                .scaleEffect(1.2)
                .blur(radius: 36, opaque: true)
                .opacity(dim)
            LinearGradient(stops: [.init(color: LiveBackdrop.wash.opacity(0), location: 0.44),
                                   .init(color: LiveBackdrop.wash.opacity(0.96), location: 0.81)],
                           startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
