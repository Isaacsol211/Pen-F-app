// Fits the liquid-glass app icon artwork (tools/app-icon-1024.png, from Arpan, Dec 2026) to each platform.
// Usage: swiftc -O tools/fit_icon.swift -o /tmp/fit_icon, then from the repo root:
//   /tmp/fit_icon tools/app-icon-1024.png Shutterlink/Assets.xcassets/AppIcon.appiconset/AppIcon.png 1024 1
//   (AppIcon-Dark.png is the same image; AppIcon-Tinted.png adds `gray`)
//   /tmp/fit_icon tools/app-icon-1024.png ShutterlinkWatch/Assets.xcassets/AppIcon.appiconset/AppIcon.png 1024 0.78
//   /tmp/fit_icon tools/app-icon-1024.png android/app/src/main/res/drawable-nodpi/ic_launcher_foreground.png 432 0.49
// 0.78 keeps the link arcs inside the Watch's round mask; 0.49 keeps them inside Android's 66 dp safe circle.
// Shrinks the square artwork to artScale of the canvas and centres it. The margin is filled by extending
// the artwork's own radial background glow (its colour profile, measured along the lower-left diagonal,
// away from the iris and the link arcs), and the artwork's square edge is feathered into it.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let a = CommandLine.arguments
let src = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(URL(fileURLWithPath: a[1]) as CFURL, nil)!, 0, nil)!
let size = Int(a[3])!, scale = Double(a[4])!, gray = a.count > 5
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let info = CGImageAlphaInfo.noneSkipLast.rawValue

func pixels(_ img: CGImage, _ w: Int) -> CGContext {
    let c = CGContext(data: nil, width: w, height: w, bitsPerComponent: 8, bytesPerRow: w * 4, space: rgb, bitmapInfo: info)!
    c.interpolationQuality = .high
    c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: w))
    return c
}

// Source radial profile (memory rows run top-down; the lower-left quadrant has no art beyond r≈400).
let S = src.width
let srcCtx = pixels(src, S)
let sp = srcCtx.data!.assumingMemoryBound(to: UInt8.self)
let maxR = Int(Double(S) * 0.7072) + 1
var profile = [[Double]](repeating: [0, 0, 0], count: maxR + 1)
for r in 0...maxR {
    var acc = [0.0, 0.0, 0.0], n = 0.0
    for k in 0...20 {  // angles 200°–250° measured from +x, y up → lower-left
        let t = (200.0 + Double(k) * 2.5) * .pi / 180
        let x = Int(Double(S) / 2 + Double(r) * cos(t)), y = Int(Double(S) / 2 - Double(r) * sin(t))
        guard x >= 0, y >= 0, x < S, y < S else { continue }
        let i = (y * S + x) * 4
        for c in 0..<3 { acc[c] += Double(sp[i + c]) }; n += 1
    }
    profile[r] = n > 0 ? acc.map { $0 / n } : profile[max(r - 1, 0)]
}

let side = Double(size) * scale
let art = pixels(src, Int(side.rounded()))
let ap = art.data!.assumingMemoryBound(to: UInt8.self), aw = art.width
let off = (size - aw) / 2
let out = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: rgb, bitmapInfo: info)!
let op = out.data!.assumingMemoryBound(to: UInt8.self)
let feather = max(4.0, side * 0.12)
for y in 0..<size { for x in 0..<size {
    let dx = Double(x) + 0.5 - Double(size) / 2, dy = Double(y) + 0.5 - Double(size) / 2
    let rs = min(Double(maxR), (dx * dx + dy * dy).squareRoot() * Double(S) / side)
    var px = profile[Int(rs)]
    let ax = x - off, ay = y - off
    if ax >= 0, ay >= 0, ax < aw, ay < aw {
        let edge = Double(min(min(ax, ay), min(aw - 1 - ax, aw - 1 - ay)))
        var w = scale >= 1 ? 1 : min(1, edge / feather); w = w * w * (3 - 2 * w)
        let i = (ay * aw + ax) * 4
        for c in 0..<3 { px[c] = px[c] * (1 - w) + Double(ap[i + c]) * w }
    }
    if gray { let l = 0.299 * px[0] + 0.587 * px[1] + 0.114 * px[2]; px = [l, l, l] }
    let o = (y * size + x) * 4
    for c in 0..<3 { op[o + c] = UInt8(max(0, min(255, px[c].rounded()))) }
    op[o + 3] = 255
} }

let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: a[2]) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, out.makeImage()!, nil)
CGImageDestinationFinalize(dest)
