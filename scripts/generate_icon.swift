import AppKit
import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Color & Geometry Helpers

private struct RGBA {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let a: CGFloat

    init(_ hex: UInt32, a: CGFloat = 1.0) {
        self.r = CGFloat((hex >> 16) & 0xFF) / 255.0
        self.g = CGFloat((hex >> 8) & 0xFF) / 255.0
        self.b = CGFloat(hex & 0xFF) / 255.0
        self.a = a
    }

    init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    var cgColor: CGColor {
        CGColor(
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            components: [r, g, b, a]
        )!
    }
}

private enum Palette {
    static func chassisTop(dark: Bool) -> RGBA { dark ? RGBA(0x3A3937) : RGBA(0xEFECE6) }
    static func chassisMid(dark: Bool) -> RGBA { dark ? RGBA(0x282726) : RGBA(0xDFDCD5) }
    static func chassisBot(dark: Bool) -> RGBA { dark ? RGBA(0x1B1A19) : RGBA(0xC9C5BC) }

    static func grooveTop(dark: Bool) -> RGBA { dark ? RGBA(0x0E0E0F) : RGBA(0x1B1C1E) }
    static func grooveBot(dark: Bool) -> RGBA { dark ? RGBA(0x171718) : RGBA(0x28292B) }

    static func bossTop(dark: Bool) -> RGBA { dark ? RGBA(0x363533) : RGBA(0xEAE7E1) }
    static func bossBot(dark: Bool) -> RGBA { dark ? RGBA(0x232221) : RGBA(0xDAD6CE) }

    static func arcTop(dark: Bool) -> RGBA { dark ? RGBA(0xF2EFE9) : RGBA(0xFAF8F4) }
    static func arcMid(dark: Bool) -> RGBA { dark ? RGBA(0xDDD9D0) : RGBA(0xEDEAE3) }
    static func arcBot(dark: Bool) -> RGBA { dark ? RGBA(0xB9B4AA) : RGBA(0xD5D1C8) }

    static func dotHighlight(dark: Bool) -> RGBA { dark ? RGBA(0xFF8042) : RGBA(0xFF7A3D) }
    static func dotCore(dark: Bool) -> RGBA { dark ? RGBA(0xF2541B) : RGBA(0xEB4F19) }
    static func dotRim(dark: Bool) -> RGBA { dark ? RGBA(0xB5320C) : RGBA(0xAE2F0B) }
}

private func srgbColorSpace() -> CGColorSpace {
    CGColorSpace(name: CGColorSpace.sRGB)!
}

private func makeContext(width: Int, height: Int) -> CGContext {
    CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: srgbColorSpace(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
}

private func drawGradient(_ ctx: CGContext, stops: [(CGFloat, RGBA)], start: CGPoint, end: CGPoint) {
    let colors = stops.map { $0.1.cgColor } as CFArray
    let locs = stops.map { $0.0 }
    if let grad = CGGradient(colorsSpace: srgbColorSpace(), colors: colors, locations: locs) {
        ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
}

private func drawRadial(_ ctx: CGContext, stops: [(CGFloat, RGBA)], center: CGPoint, startRadius: CGFloat = 0, endRadius: CGFloat) {
    let colors = stops.map { $0.1.cgColor } as CFArray
    let locs = stops.map { $0.0 }
    if let grad = CGGradient(colorsSpace: srgbColorSpace(), colors: colors, locations: locs) {
        ctx.drawRadialGradient(
            grad,
            startCenter: center,
            startRadius: startRadius,
            endCenter: center,
            endRadius: endRadius,
            options: [.drawsAfterEndLocation]
        )
    }
}

/// Exact Apple continuous squircle via SwiftUI Shape (symmetric around rect center).
private func squircleCGPath(rect: CGRect, cornerRatio: CGFloat = 0.225) -> CGPath {
    let shape = RoundedRectangle(cornerRadius: rect.width * cornerRatio, style: .continuous)
    return shape.path(in: rect).cgPath
}

private func hash01(_ x: Int, _ y: Int) -> Double {
    var h = UInt64(bitPattern: Int64(x)) &* 0x9E3779B185EBCA87
    h ^= UInt64(bitPattern: Int64(y)) &* 0xC2B2AE3D27D4EB4F
    h ^= h >> 30
    h &*= 0xBF58476D1CE4E5B9
    h ^= h >> 27
    h &*= 0x94D049BB133111EB
    h ^= h >> 31
    return Double(h & 0xFFFF) / 65535.0
}

private func clampByte(_ v: Double) -> UInt8 {
    UInt8(max(0, min(255, Int(v.rounded()))))
}

// MARK: - Pixel Micro-Texture Helpers (Supersampled Contexts)

/// Applies subtle deterministic monochrome bead-blasted aluminum grain within alpha > 0 pixels.
private func applyBeadBlastGrain(to ctx: CGContext, amplitude: Double, excludeAnnulus center: CGPoint? = nil, innerR: CGFloat = 0, outerR: CGFloat = 0) {
    guard let raw = ctx.data else { return }
    let w = ctx.width
    let h = ctx.height
    let bpr = ctx.bytesPerRow
    let ptr = raw.assumingMemoryBound(to: UInt8.self)
    let grainScale = amplitude * 255.0
    let rInSq = innerR * innerR
    let rOutSq = outerR * outerR

    for y in 0..<h {
        let dy = center.map { CGFloat(h - 1 - y) - $0.y } ?? 0
        for x in 0..<w {
            let offset = y * bpr + x * 4
            let a = ptr[offset + 3]
            if a == 0 { continue }
            if let center {
                let dx = CGFloat(x) - center.x
                let d2 = dx * dx + dy * dy
                if d2 > rInSq && d2 < rOutSq { continue }
            }
            // Centered triangular-like dithering from two hashes for natural sandblast look
            let n = (hash01(x / 2, y / 2) + hash01(x / 2 + 17, y / 2 + 31) - 1.0)
            let alphaFactor = Double(a) / 255.0
            let delta = n * grainScale * alphaFactor
            ptr[offset] = clampByte(Double(ptr[offset]) + delta)
            ptr[offset + 1] = clampByte(Double(ptr[offset + 1]) + delta)
            ptr[offset + 2] = clampByte(Double(ptr[offset + 2]) + delta)
        }
    }
}

/// Applies circular CNC lathe brushing + subtle 2-lobe conical anisotropic sheen inside `radius`.
private func applyLatheTexture(to ctx: CGContext, center: CGPoint, maxRadius: CGFloat, pixelPitch: CGFloat, dark: Bool, fineDetail: Bool) {
    guard let raw = ctx.data else { return }
    let w = ctx.width
    let h = ctx.height
    let bpr = ctx.bytesPerRow
    let ptr = raw.assumingMemoryBound(to: UInt8.self)
    let rMaxSq = maxRadius * maxRadius
    let anisoAmp = (dark ? 0.030 : 0.022) * 255.0
    let ringAmp = (dark ? 0.011 : 0.0085) * 255.0
    let ringFreq = 2.0 * Double.pi / Double(pixelPitch)

    for y in 0..<h {
        let cy = CGFloat(h - 1 - y)
        let dy = cy - center.y
        for x in 0..<w {
            let dx = CGFloat(x) - center.x
            let d2 = dx * dx + dy * dy
            if d2 > rMaxSq { continue }
            let offset = y * bpr + x * 4
            let a = ptr[offset + 3]
            if a == 0 { continue }

            let dist = sqrt(Double(d2))
            let angle = atan2(Double(dy), Double(dx))
            // Anisotropic sheen aligned along top-left (~115 deg) & bottom-right highlights
            let lobe = cos(2.0 * (angle - 1.92))
            let radialFade = min(1.0, dist / Double(maxRadius * 0.16))
            var delta = lobe * anisoAmp * radialFade

            if fineDetail {
                let ringJitter = hash01(Int(dist * 0.4), 9) - 0.5
                let rings = sin(dist * ringFreq + ringJitter * 1.4)
                delta += rings * ringAmp * (0.35 + 0.65 * radialFade)
            }

            let alphaFactor = Double(a) / 255.0
            let signedDelta = delta * alphaFactor
            ptr[offset] = clampByte(Double(ptr[offset]) + signedDelta)
            ptr[offset + 1] = clampByte(Double(ptr[offset + 1]) + signedDelta)
            ptr[offset + 2] = clampByte(Double(ptr[offset + 2]) + signedDelta)
        }
    }
}

/// Applies faint circular brushed tracks inside groove annulus.
private func applyGrooveTracks(to ctx: CGContext, center: CGPoint, rIn: CGFloat, rOut: CGFloat, pixelPitch: CGFloat) {
    guard let raw = ctx.data else { return }
    let w = ctx.width
    let h = ctx.height
    let bpr = ctx.bytesPerRow
    let ptr = raw.assumingMemoryBound(to: UInt8.self)
    let rInSq = rIn * rIn
    let rOutSq = rOut * rOut
    let amp = 0.014 * 255.0
    let freq = 2.0 * Double.pi / Double(pixelPitch)

    for y in 0..<h {
        let dy = CGFloat(h - 1 - y) - center.y
        for x in 0..<w {
            let dx = CGFloat(x) - center.x
            let d2 = dx * dx + dy * dy
            if d2 < rInSq || d2 > rOutSq { continue }
            let offset = y * bpr + x * 4
            let a = ptr[offset + 3]
            if a < 16 { continue }
            let dist = sqrt(Double(d2))
            let track = sin(dist * freq) * amp * (Double(a) / 255.0)
            ptr[offset] = clampByte(Double(ptr[offset]) + track)
            ptr[offset + 1] = clampByte(Double(ptr[offset + 1]) + track)
            ptr[offset + 2] = clampByte(Double(ptr[offset + 2]) + track)
        }
    }
}

// MARK: - Core Artwork Drawing

private struct Metrics {
    let canvas: CGFloat
    let W: CGFloat
    let cx: CGFloat
    let cy: CGFloat
    let fineDetail: Bool
    let isTiny: Bool

    var rCollar: CGFloat { isTiny ? 0.396 * W : 0.382 * W }
    var rOut: CGFloat { isTiny ? 0.372 * W : 0.354 * W }
    var rBoss: CGFloat { isTiny ? 0.168 * W : 0.186 * W }
    var rMid: CGFloat { (rOut + rBoss) * 0.5 }
    var arcWidth: CGFloat { isTiny ? 0.132 * W : 0.112 * W }
    var dotRadius: CGFloat { isTiny ? 0.068 * W : 0.059 * W }

    var center: CGPoint { CGPoint(x: cx, y: cy) }

    /// 10:00 position in +y-up space (150 deg)
    var dotCenter: CGPoint {
        let theta: CGFloat = 5.0 * .pi / 6.0
        return CGPoint(x: cx + rMid * cos(theta), y: cy + rMid * sin(theta))
    }

    var squircleRect: CGRect {
        CGRect(x: cx - W * 0.5, y: cy - W * 0.5, width: W, height: W)
    }
}

private func drawDirectionalBevelArc(
    _ ctx: CGContext,
    center: CGPoint,
    radius: CGFloat,
    lineWidth: CGFloat,
    topColor: RGBA,
    bottomColor: RGBA,
    topAtTop: Bool
) {
    ctx.saveGState()
    let path = CGMutablePath()
    path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    let stroked = path.copy(strokingWithWidth: lineWidth, lineCap: .butt, lineJoin: .miter, miterLimit: 4)
    ctx.addPath(stroked)
    ctx.clip()

    let cTop = topAtTop ? topColor : bottomColor
    let cBot = topAtTop ? bottomColor : topColor
    drawGradient(
        ctx,
        stops: [(0.0, cTop), (0.5, RGBA(r: (cTop.r + cBot.r) * 0.5, g: (cTop.g + cBot.g) * 0.5, b: (cTop.b + cBot.b) * 0.5, a: (cTop.a + cBot.a) * 0.5)), (1.0, cBot)],
        start: CGPoint(x: center.x, y: center.y + radius + lineWidth),
        end: CGPoint(x: center.x, y: center.y - radius - lineWidth)
    )
    ctx.restoreGState()
}

private func drawChassisSurface(_ ctx: CGContext, m: Metrics, dark: Bool, fullBleed: Bool) {
    ctx.saveGState()
    if !fullBleed {
        ctx.addPath(squircleCGPath(rect: m.squircleRect))
        ctx.clip()
    }

    drawGradient(
        ctx,
        stops: [
            (0.0, Palette.chassisTop(dark: dark)),
            (0.50, Palette.chassisMid(dark: dark)),
            (1.0, Palette.chassisBot(dark: dark))
        ],
        start: CGPoint(x: m.cx, y: m.cy + m.W * 0.5),
        end: CGPoint(x: m.cx, y: m.cy - m.W * 0.5)
    )

    // Top studio dome highlight
    drawRadial(
        ctx,
        stops: [
            (0.0, RGBA(0xFFFFFF, a: dark ? 0.08 : 0.16)),
            (0.65, RGBA(0xFFFFFF, a: dark ? 0.02 : 0.04)),
            (1.0, RGBA(0xFFFFFF, a: 0.0))
        ],
        center: CGPoint(x: m.cx, y: m.cy + 0.30 * m.W),
        endRadius: 0.62 * m.W
    )

    // Subtle warm ground bounce at bottom corners
    drawRadial(
        ctx,
        stops: [
            (0.0, RGBA(dark ? 0x000000 : 0x5E584F, a: dark ? 0.18 : 0.07)),
            (1.0, RGBA(0x000000, a: 0.0))
        ],
        center: CGPoint(x: m.cx, y: m.cy - 0.42 * m.W),
        endRadius: 0.52 * m.W
    )

    // CNC inner rim bevel on squircle icons (.icns)
    if !fullBleed {
        let sq = squircleCGPath(rect: m.squircleRect)
        let innerStroke = sq.copy(strokingWithWidth: max(2.0, 0.008 * m.W), lineCap: .round, lineJoin: .round, miterLimit: 4)
        ctx.saveGState()
        ctx.addPath(innerStroke)
        ctx.clip()
        drawGradient(
            ctx,
            stops: [
                (0.0, RGBA(0xFFFFFF, a: dark ? 0.24 : 0.78)),
                (0.35, RGBA(0xFFFFFF, a: dark ? 0.06 : 0.18)),
                (0.75, RGBA(0x000000, a: dark ? 0.18 : 0.08)),
                (1.0, RGBA(0x000000, a: dark ? 0.42 : 0.26))
            ],
            start: CGPoint(x: m.cx, y: m.cy + m.W * 0.5),
            end: CGPoint(x: m.cx, y: m.cy - m.W * 0.5)
        )
        ctx.restoreGState()

        if m.isTiny && !dark {
            // Crisp subtle perimeter for 16px/32px Light Finder lists
            let edge = sq.copy(strokingWithWidth: max(2.0, 0.014 * m.W), lineCap: .round, lineJoin: .round, miterLimit: 4)
            ctx.addPath(edge)
            ctx.setFillColor(RGBA(0x000000, a: 0.14).cgColor)
            ctx.fillPath()
        }
    }

    ctx.restoreGState()
}

private func drawChassisSheenOverlay(_ ctx: CGContext, m: Metrics, dark: Bool) {
    // Full-bleed translucent dome highlight + subtle edge vignette for .icon bundle
    drawRadial(
        ctx,
        stops: [
            (0.0, RGBA(0xFFFFFF, a: dark ? 0.07 : 0.16)),
            (0.65, RGBA(0xFFFFFF, a: dark ? 0.015 : 0.04)),
            (1.0, RGBA(0xFFFFFF, a: 0.0))
        ],
        center: CGPoint(x: m.cx, y: m.cy + 0.30 * m.W),
        endRadius: 0.62 * m.W
    )
}

private func drawGrooveAndCollar(_ ctx: CGContext, m: Metrics, dark: Bool, includeInlayContactShadow: Bool, collarHighlightScale: CGFloat = 1.0) {
    // 1. Subtle 12:00 datum micro-tick
    if m.fineDetail {
        let tickY0 = m.cy + 0.398 * m.W
        let tickY1 = m.cy + 0.428 * m.W
        let tickW = max(1.5, 0.0065 * m.W)

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineWidth(tickW)
        ctx.setStrokeColor(RGBA(dark ? 0x090909 : 0x706B62, a: dark ? 0.78 : 0.48).cgColor)
        ctx.move(to: CGPoint(x: m.cx, y: tickY0))
        ctx.addLine(to: CGPoint(x: m.cx, y: tickY1))
        ctx.strokePath()

        ctx.setLineWidth(max(1.0, 0.0022 * m.W))
        ctx.setStrokeColor(RGBA(0xFFFFFF, a: dark ? 0.14 : 0.52).cgColor)
        ctx.move(to: CGPoint(x: m.cx - tickW * 0.25, y: tickY0 - tickW * 0.3))
        ctx.addLine(to: CGPoint(x: m.cx + tickW * 0.25, y: tickY0 - tickW * 0.3))
        ctx.strokePath()
        ctx.restoreGState()
    }

    // 2. Outer chamfered collar (between rOut and rCollar) — physically concave: upper shaded, lower highlighted
    ctx.saveGState()
    let collarPath = CGMutablePath()
    collarPath.addEllipse(in: CGRect(x: m.cx - m.rCollar, y: m.cy - m.rCollar, width: m.rCollar * 2, height: m.rCollar * 2))
    collarPath.addEllipse(in: CGRect(x: m.cx - m.rOut, y: m.cy - m.rOut, width: m.rOut * 2, height: m.rOut * 2))
    ctx.addPath(collarPath)
    ctx.clip(using: .evenOdd)

    drawGradient(
        ctx,
        stops: [
            (0.0, RGBA(0x000000, a: dark ? 0.44 : 0.21)),
            (0.44, RGBA(0x000000, a: dark ? 0.10 : 0.03)),
            (0.58, RGBA(0xFFFFFF, a: (dark ? 0.10 : 0.34) * collarHighlightScale)),
            (1.0, RGBA(0xFFFFFF, a: (dark ? 0.22 : 0.72) * collarHighlightScale))
        ],
        start: CGPoint(x: m.cx, y: m.cy + m.rCollar),
        end: CGPoint(x: m.cx, y: m.cy - m.rCollar)
    )
    ctx.restoreGState()

    // Crisp micro-lip at outer collar perimeter
    drawDirectionalBevelArc(
        ctx,
        center: m.center,
        radius: m.rCollar,
        lineWidth: max(1.5, 0.0032 * m.W),
        topColor: RGBA(0x000000, a: dark ? 0.42 : 0.17),
        bottomColor: RGBA(0xFFFFFF, a: (dark ? 0.16 : 0.58) * collarHighlightScale),
        topAtTop: true
    )

    // 3. Recessed matte charcoal annular groove
    ctx.saveGState()
    let grooveRing = CGMutablePath()
    grooveRing.addEllipse(in: CGRect(x: m.cx - m.rOut, y: m.cy - m.rOut, width: m.rOut * 2, height: m.rOut * 2))
    grooveRing.addEllipse(in: CGRect(x: m.cx - m.rBoss, y: m.cy - m.rBoss, width: m.rBoss * 2, height: m.rBoss * 2))
    ctx.addPath(grooveRing)
    ctx.clip(using: .evenOdd)

    drawGradient(
        ctx,
        stops: [
            (0.0, Palette.grooveTop(dark: dark)),
            (0.55, RGBA(dark ? 0x131315 : 0x222325)),
            (1.0, Palette.grooveBot(dark: dark))
        ],
        start: CGPoint(x: m.cx, y: m.cy + m.rOut),
        end: CGPoint(x: m.cx, y: m.cy - m.rOut)
    )

    // Upper rim casts a soft downward recess shadow onto the charcoal floor
    ctx.saveGState()
    let outerWallCut = CGMutablePath()
    outerWallCut.addRect(CGRect(x: m.cx - m.W, y: m.cy - m.W, width: m.W * 2, height: m.W * 2))
    outerWallCut.addEllipse(in: CGRect(x: m.cx - m.rOut, y: m.cy - m.rOut, width: m.rOut * 2, height: m.rOut * 2))
    ctx.setShadow(offset: CGSize(width: 0, height: -0.015 * m.W), blur: 0.026 * m.W, color: RGBA(0x000000, a: 0.72).cgColor)
    ctx.setFillColor(RGBA(0x000000, a: 1.0).cgColor)
    ctx.addPath(outerWallCut)
    ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()

    // Central raised boss casts a downward shadow into the lower groove channel
    ctx.saveGState()
    let bossOccluder = CGMutablePath()
    bossOccluder.addEllipse(in: CGRect(x: m.cx - m.rBoss, y: m.cy - m.rBoss, width: m.rBoss * 2, height: m.rBoss * 2))
    ctx.setShadow(offset: CGSize(width: 0, height: -0.013 * m.W), blur: 0.022 * m.W, color: RGBA(0x000000, a: 0.68).cgColor)
    ctx.setFillColor(RGBA(0x000000, a: 1.0).cgColor)
    ctx.addPath(bossOccluder)
    ctx.fillPath()
    ctx.restoreGState()

    // Subtle grazing catchlight along the bottom inner wall of the groove
    drawDirectionalBevelArc(
        ctx,
        center: m.center,
        radius: m.rOut - 0.004 * m.W,
        lineWidth: max(1.5, 0.008 * m.W),
        topColor: RGBA(0x000000, a: 0.35),
        bottomColor: RGBA(0xFFFFFF, a: dark ? 0.09 : 0.14),
        topAtTop: true
    )

    if includeInlayContactShadow {
        // Arc drop shadow + groove floor contact bounce
        ctx.saveGState()
        let arcShadowPath = CGMutablePath()
        arcShadowPath.addArc(
            center: m.center,
            radius: m.rMid,
            startAngle: .pi / 2.0,
            endAngle: -5.0 * .pi / 6.0,
            clockwise: true
        )
        let strokedArc = arcShadowPath.copy(strokingWithWidth: m.arcWidth, lineCap: .round, lineJoin: .round, miterLimit: 4)
        ctx.setShadow(offset: CGSize(width: 0, height: -0.008 * m.W), blur: 0.016 * m.W, color: RGBA(0x000000, a: 0.62).cgColor)
        ctx.setFillColor(RGBA(0x000000, a: 0.7).cgColor)
        ctx.addPath(strokedArc)
        ctx.fillPath()
        ctx.restoreGState()

        // Tight subtle orange floor bounce directly around 10:00 dot (never neon)
        drawRadial(
            ctx,
            stops: [
                (0.0, RGBA(0xEB4F19, a: dark ? 0.22 : 0.14)),
                (0.55, RGBA(0xEB4F19, a: dark ? 0.07 : 0.04)),
                (1.0, RGBA(0xEB4F19, a: 0.0))
            ],
            center: CGPoint(x: m.dotCenter.x, y: m.dotCenter.y - 0.002 * m.W),
            endRadius: m.dotRadius + 0.028 * m.W
        )

        // Dot drop shadow onto groove floor
        ctx.saveGState()
        let dotShadowPath = CGPath(
            ellipseIn: CGRect(
                x: m.dotCenter.x - m.dotRadius,
                y: m.dotCenter.y - m.dotRadius,
                width: m.dotRadius * 2,
                height: m.dotRadius * 2
            ),
            transform: nil
        )
        ctx.setShadow(offset: CGSize(width: 0, height: -0.008 * m.W), blur: 0.015 * m.W, color: RGBA(0x000000, a: 0.64).cgColor)
        ctx.setFillColor(RGBA(0x000000, a: 0.75).cgColor)
        ctx.addPath(dotShadowPath)
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.restoreGState()
}

private func drawCentralBoss(_ ctx: CGContext, m: Metrics, dark: Bool) {
    let bossRect = CGRect(x: m.cx - m.rBoss, y: m.cy - m.rBoss, width: m.rBoss * 2, height: m.rBoss * 2)
    let bossPath = CGPath(ellipseIn: bossRect, transform: nil)

    ctx.saveGState()
    ctx.addPath(bossPath)
    ctx.clip()

    drawGradient(
        ctx,
        stops: [
            (0.0, Palette.bossTop(dark: dark)),
            (1.0, Palette.bossBot(dark: dark))
        ],
        start: CGPoint(x: m.cx, y: m.cy + m.rBoss),
        end: CGPoint(x: m.cx, y: m.cy - m.rBoss)
    )

    // Subtle soft crown light on top half of central hub
    drawRadial(
        ctx,
        stops: [
            (0.0, RGBA(0xFFFFFF, a: dark ? 0.08 : 0.14)),
            (1.0, RGBA(0xFFFFFF, a: 0.0))
        ],
        center: CGPoint(x: m.cx - 0.02 * m.W, y: m.cy + 0.08 * m.W),
        endRadius: 0.18 * m.W
    )

    // Raised island edge bevel: bright top rim, shaded bottom edge
    drawDirectionalBevelArc(
        ctx,
        center: m.center,
        radius: m.rBoss - max(1.0, 0.003 * m.W),
        lineWidth: max(1.5, 0.007 * m.W),
        topColor: RGBA(0xFFFFFF, a: dark ? 0.24 : 0.76),
        bottomColor: RGBA(0x000000, a: dark ? 0.45 : 0.22),
        topAtTop: true
    )

    // Inner step-chamfer hint for machined precision
    if m.fineDetail {
        drawDirectionalBevelArc(
            ctx,
            center: m.center,
            radius: m.rBoss - 0.010 * m.W,
            lineWidth: max(1.0, 0.0022 * m.W),
            topColor: RGBA(0x000000, a: dark ? 0.18 : 0.07),
            bottomColor: RGBA(0xFFFFFF, a: dark ? 0.08 : 0.26),
            topAtTop: true
        )
    }

    ctx.restoreGState()
}

private func drawIvoryArc(_ ctx: CGContext, m: Metrics, dark: Bool, withShadow: Bool) {
    let centerPath = CGMutablePath()
    centerPath.addArc(
        center: m.center,
        radius: m.rMid,
        startAngle: .pi / 2.0,
        endAngle: -5.0 * .pi / 6.0,
        clockwise: true
    )
    let arcShape = centerPath.copy(strokingWithWidth: m.arcWidth, lineCap: .round, lineJoin: .round, miterLimit: 4)

    if withShadow {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -0.008 * m.W), blur: 0.015 * m.W, color: RGBA(0x000000, a: 0.58).cgColor)
        ctx.setFillColor(RGBA(0x000000, a: 0.7).cgColor)
        ctx.addPath(arcShape)
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(arcShape)
    ctx.clip()

    // Main satin PBT/ceramic body gradient
    drawGradient(
        ctx,
        stops: [
            (0.0, Palette.arcTop(dark: dark)),
            (0.45, Palette.arcMid(dark: dark)),
            (1.0, Palette.arcBot(dark: dark))
        ],
        start: CGPoint(x: m.cx, y: m.cy + m.rMid + m.arcWidth * 0.5),
        end: CGPoint(x: m.cx, y: m.cy - m.rMid - m.arcWidth * 0.5)
    )

    // Molded cylindrical 3D crown highlight ribbon shifted slightly up (+y)
    ctx.saveGState()
    let ridgeStroke = centerPath.copy(strokingWithWidth: m.arcWidth * 0.48, lineCap: .round, lineJoin: .round, miterLimit: 4)
    ctx.translateBy(x: -m.arcWidth * 0.04, y: m.arcWidth * 0.15)
    ctx.setShadow(offset: .zero, blur: m.arcWidth * 0.24, color: RGBA(0xFFFFFF, a: dark ? 0.36 : 0.50).cgColor)
    ctx.setFillColor(RGBA(0xFFFFFF, a: dark ? 0.22 : 0.34).cgColor)
    ctx.addPath(ridgeStroke)
    ctx.fillPath()
    ctx.restoreGState()

    // Soft cylindrical edge falloff (no hard outline stroke)
    ctx.saveGState()
    let softEdge = centerPath.copy(strokingWithWidth: m.arcWidth, lineCap: .round, lineJoin: .round, miterLimit: 4)
    let outerClip = CGMutablePath()
    outerClip.addRect(CGRect(x: m.cx - m.W, y: m.cy - m.W, width: m.W * 2, height: m.W * 2))
    outerClip.addPath(softEdge)
    ctx.setShadow(offset: CGSize(width: 0, height: 0.010 * m.W), blur: 0.022 * m.W, color: RGBA(0x000000, a: dark ? 0.26 : 0.14).cgColor)
    ctx.setFillColor(RGBA(0x000000, a: 1.0).cgColor)
    ctx.addPath(outerClip)
    ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()

    // Subtle upper rim specular glaze
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -0.006 * m.W), blur: 0.014 * m.W, color: RGBA(0xFFFFFF, a: dark ? 0.34 : 0.56).cgColor)
    ctx.setFillColor(RGBA(0xFFFFFF, a: 1.0).cgColor)
    ctx.addPath(outerClip)
    ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()

    ctx.restoreGState()
}

private func drawOrangeDot(_ ctx: CGContext, m: Metrics, dark: Bool, withShadow: Bool) {
    let dc = m.dotCenter
    let r = m.dotRadius
    let dotRect = CGRect(x: dc.x - r, y: dc.y - r, width: r * 2, height: r * 2)
    let dotPath = CGPath(ellipseIn: dotRect, transform: nil)

    if withShadow {
        drawRadial(
            ctx,
            stops: [
                (0.0, RGBA(0xEB4F19, a: dark ? 0.22 : 0.14)),
                (0.55, RGBA(0xEB4F19, a: dark ? 0.07 : 0.04)),
                (1.0, RGBA(0xEB4F19, a: 0.0))
            ],
            center: dc,
            endRadius: r + 0.025 * m.W
        )

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -0.008 * m.W), blur: 0.014 * m.W, color: RGBA(0x000000, a: 0.62).cgColor)
        ctx.setFillColor(RGBA(0x000000, a: 0.75).cgColor)
        ctx.addPath(dotPath)
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(dotPath)
    ctx.clip()

    // Spherical enameled gradient (top-left crown -> international orange -> deep vermilion rim)
    drawRadial(
        ctx,
        stops: [
            (0.0, Palette.dotHighlight(dark: dark)),
            (0.56, Palette.dotCore(dark: dark)),
            (1.0, Palette.dotRim(dark: dark))
        ],
        center: CGPoint(x: dc.x - r * 0.26, y: dc.y + r * 0.34),
        startRadius: 0,
        endRadius: r * 1.38
    )

    // Crisp domed catchlight near 11 o'clock
    drawRadial(
        ctx,
        stops: [
            (0.0, RGBA(0xFFFFFF, a: dark ? 0.44 : 0.50)),
            (0.55, RGBA(0xFFFFFF, a: 0.12)),
            (1.0, RGBA(0xFFFFFF, a: 0.0))
        ],
        center: CGPoint(x: dc.x - r * 0.25, y: dc.y + r * 0.36),
        startRadius: 0,
        endRadius: r * 0.54
    )

    // Fine rim darkening on underside
    drawRadial(
        ctx,
        stops: [
            (0.68, RGBA(0x000000, a: 0.0)),
            (1.0, RGBA(0x3B0E00, a: 0.24))
        ],
        center: CGPoint(x: dc.x, y: dc.y + r * 0.12),
        startRadius: 0,
        endRadius: r * 1.04
    )

    ctx.restoreGState()
}

// MARK: - Image Pipelines & Resampling

private func downsample(_ hiRes: CGImage, to size: Int) -> CGImage {
    let out = makeContext(width: size, height: size)
    out.interpolationQuality = .high
    out.setShouldAntialias(true)
    out.draw(hiRes, in: CGRect(x: 0, y: 0, width: size, height: size))
    return out.makeImage()!
}

private func writePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: image.width, height: image.height)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "GenerateIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed PNG encode \(url.path)"])
    }
    try data.write(to: url)
}

/// Renders flattened .icns icon frame at target output pixels (2x supersampled internally).
private func renderFlattenedIcon(targetPixels: Int, dark: Bool, fullBleed: Bool = false) -> CGImage {
    let ssScale = targetPixels <= 64 ? 4 : 2
    let renderPx = targetPixels * ssScale
    let c = CGFloat(renderPx)
    let iconW: CGFloat = {
        if fullBleed { return c }
        if targetPixels <= 16 { return c * (880.0 / 1024.0) }
        return c * (824.0 / 1024.0)
    }()
    let fineDetail = targetPixels >= 128
    let isTiny = targetPixels <= 32
    let m = Metrics(canvas: c, W: iconW, cx: c * 0.5, cy: c * 0.5, fineDetail: fineDetail, isTiny: isTiny)

    let ctx = makeContext(width: renderPx, height: renderPx)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    if !fullBleed {
        // Outer calibrated drop shadow + contact shadow on transparent canvas
        let sq = squircleCGPath(rect: m.squircleRect)
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -12.0 / 1024.0 * c),
            blur: 28.0 / 1024.0 * c,
            color: RGBA(0x000000, a: 0.22).cgColor
        )
        ctx.setFillColor(RGBA(0x000000, a: 1.0).cgColor)
        ctx.addPath(sq)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -3.0 / 1024.0 * c),
            blur: 8.0 / 1024.0 * c,
            color: RGBA(0x000000, a: 0.14).cgColor
        )
        ctx.setFillColor(RGBA(0x000000, a: 1.0).cgColor)
        ctx.addPath(sq)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // Chassis + grain (applied only inside chassis, excluding groove annulus)
    drawChassisSurface(ctx, m: m, dark: dark, fullBleed: fullBleed)
    if targetPixels >= 64 {
        applyBeadBlastGrain(to: ctx, amplitude: dark ? 0.012 : 0.010, excludeAnnulus: m.center, innerR: m.rBoss, outerR: m.rOut)
    }

    // Groove + collar + contact shadows
    drawGrooveAndCollar(ctx, m: m, dark: dark, includeInlayContactShadow: true)
    if fineDetail {
        applyGrooveTracks(to: ctx, center: m.center, rIn: m.rBoss, rOut: m.rOut, pixelPitch: 0.0052 * m.W)
    }

    // Central lathe-turned aluminum boss + concentric micro-rings & anisotropic sheen
    drawCentralBoss(ctx, m: m, dark: dark)
    applyLatheTexture(to: ctx, center: m.center, maxRadius: m.rBoss - 0.004 * m.W, pixelPitch: 0.0045 * m.W, dark: dark, fineDetail: fineDetail)

    // Satin ivory arc + international orange status dot
    drawIvoryArc(ctx, m: m, dark: dark, withShadow: false)
    drawOrangeDot(ctx, m: m, dark: dark, withShadow: false)

    let rawImg = ctx.makeImage()!
    return downsample(rawImg, to: targetPixels)
}

/// Writes subtle translucent dome + bead-blast sheen over transparent background (works over both Light & Dark fills).
private func renderChassisSheenOverlay(renderPx: Int) -> CGImage {
    let c = CGFloat(renderPx)
    let m = Metrics(canvas: c, W: c, cx: c * 0.5, cy: c * 0.5, fineDetail: true, isTiny: false)
    let ctx = makeContext(width: renderPx, height: renderPx)

    // Soft top studio dome specular highlight
    drawRadial(
        ctx,
        stops: [
            (0.0, RGBA(0xFFFFFF, a: 0.11)),
            (0.60, RGBA(0xFFFFFF, a: 0.03)),
            (1.0, RGBA(0xFFFFFF, a: 0.0))
        ],
        center: CGPoint(x: m.cx, y: m.cy + 0.30 * m.W),
        endRadius: 0.62 * m.W
    )

    // Subtle bottom shadow grounding
    drawRadial(
        ctx,
        stops: [
            (0.0, RGBA(0x000000, a: 0.08)),
            (1.0, RGBA(0x000000, a: 0.0))
        ],
        center: CGPoint(x: m.cx, y: m.cy - 0.42 * m.W),
        endRadius: 0.54 * m.W
    )

    // Subtle monochrome bead-blast speckle on transparent canvas (exclude groove)
    if let raw = ctx.data {
        let w = ctx.width
        let h = ctx.height
        let bpr = ctx.bytesPerRow
        let ptr = raw.assumingMemoryBound(to: UInt8.self)
        let rInSq = m.rBoss * m.rBoss
        let rOutSq = m.rOut * m.rOut
        for y in 0..<h {
            let dy = CGFloat(h - 1 - y) - m.cy
            for x in 0..<w {
                let dx = CGFloat(x) - m.cx
                let d2 = dx * dx + dy * dy
                if d2 > rInSq && d2 < rOutSq { continue }
                let n = hash01(x / 2, y / 2) - 0.5
                let offset = y * bpr + x * 4
                let baseR = Double(ptr[offset])
                let baseA = Double(ptr[offset + 3])
                if n > 0 {
                    let ga = n * 2.0 * 0.022 * 255.0
                    let outA = min(255.0, baseA + ga)
                    let outRGB = min(outA, baseR + ga)
                    ptr[offset] = clampByte(outRGB)
                    ptr[offset + 1] = clampByte(outRGB)
                    ptr[offset + 2] = clampByte(outRGB)
                    ptr[offset + 3] = clampByte(outA)
                } else {
                    let ga = (-n) * 2.0 * 0.026 * 255.0
                    ptr[offset + 3] = clampByte(min(255.0, baseA + ga))
                }
            }
        }
    }

    return ctx.makeImage()!
}

/// Writes translucent lathe-turned sheen, concentric CNC micro-rings, and raised edge bevel for the central boss.
private func renderBossSheenOverlay(renderPx: Int) -> CGImage {
    let c = CGFloat(renderPx)
    let m = Metrics(canvas: c, W: c, cx: c * 0.5, cy: c * 0.5, fineDetail: true, isTiny: false)
    let ctx = makeContext(width: renderPx, height: renderPx)
    let bossRect = CGRect(x: m.cx - m.rBoss, y: m.cy - m.rBoss, width: m.rBoss * 2, height: m.rBoss * 2)
    ctx.saveGState()
    ctx.addPath(CGPath(ellipseIn: bossRect, transform: nil))
    ctx.clip()

    // Subtle lift on top half + gentle falloff on lower half
    drawGradient(
        ctx,
        stops: [
            (0.0, RGBA(0xFFFFFF, a: 0.09)),
            (0.45, RGBA(0xFFFFFF, a: 0.0)),
            (1.0, RGBA(0x000000, a: 0.08))
        ],
        start: CGPoint(x: m.cx, y: m.cy + m.rBoss),
        end: CGPoint(x: m.cx, y: m.cy - m.rBoss)
    )

    // Raised island edge lighting: crisp top catchlight + lower bevel shade
    drawDirectionalBevelArc(
        ctx,
        center: m.center,
        radius: m.rBoss - max(1.0, 0.003 * m.W),
        lineWidth: max(1.5, 0.007 * m.W),
        topColor: RGBA(0xFFFFFF, a: 0.34),
        bottomColor: RGBA(0x000000, a: 0.28),
        topAtTop: true
    )

    // Subtle anisotropic conical sheen + concentric CNC lathe rings
    if let raw = ctx.data {
        let w = ctx.width
        let h = ctx.height
        let bpr = ctx.bytesPerRow
        let ptr = raw.assumingMemoryBound(to: UInt8.self)
        let rMaxSq = (m.rBoss - 0.005 * m.W) * (m.rBoss - 0.005 * m.W)
        let pitch = 0.0045 * m.W
        let freq = 2.0 * Double.pi / Double(pitch)

        for y in 0..<h {
            let dy = CGFloat(h - 1 - y) - m.cy
            for x in 0..<w {
                let dx = CGFloat(x) - m.cx
                let d2 = dx * dx + dy * dy
                if d2 > rMaxSq { continue }
                let dist = sqrt(Double(d2))
                let angle = atan2(Double(dy), Double(dx))
                let lobe = cos(2.0 * (angle - 1.92))
                let radialFade = min(1.0, dist / Double(m.rBoss * 0.16))
                let ringJitter = hash01(Int(dist * 0.4), 9) - 0.5
                let rings = sin(dist * freq + ringJitter * 1.4)
                let delta = lobe * 0.026 * radialFade + rings * 0.014 * (0.35 + 0.65 * radialFade)

                let offset = y * bpr + x * 4
                let a = Double(ptr[offset + 3])
                if delta > 0 {
                    let addA = delta * 255.0
                    let outA = min(255.0, a + addA)
                    let rgb = clampByte(min(outA, Double(ptr[offset]) + addA))
                    ptr[offset] = rgb
                    ptr[offset + 1] = rgb
                    ptr[offset + 2] = rgb
                    ptr[offset + 3] = clampByte(outA)
                } else {
                    let addA = (-delta) * 255.0
                    ptr[offset + 3] = clampByte(min(255.0, a + addA))
                }
            }
        }
    }

    ctx.restoreGState()
    return ctx.makeImage()!
}

/// Renders isolated full-bleed 1024x1024 layers for Apple `.icon` bundle so Light & Dark switch seamlessly via `fill-specializations`.
private func exportIconBundle(to iconURL: URL) throws {
    let assetsURL = iconURL.appendingPathComponent("Assets", isDirectory: true)
    try FileManager.default.createDirectory(at: assetsURL, withIntermediateDirectories: true)

    let targetPixels = 1024
    let renderPx = targetPixels * 2
    let c = CGFloat(renderPx)
    let m = Metrics(canvas: c, W: c, cx: c * 0.5, cy: c * 0.5, fineDetail: true, isTiny: false)

    // Layer 1: Translucent aluminum grain & studio dome sheen (background fill shows through)
    let chassisSheen = renderChassisSheenOverlay(renderPx: renderPx)
    try writePNG(downsample(chassisSheen, to: targetPixels), to: assetsURL.appendingPathComponent("chassis-sheen.png"))

    // Layer 2: Collar + recessed charcoal groove + inlay floor contact shadows (transparent outside collar & inside boss)
    do {
        let ctx = makeContext(width: renderPx, height: renderPx)
        drawGrooveAndCollar(ctx, m: m, dark: false, includeInlayContactShadow: true, collarHighlightScale: 0.58)
        applyGrooveTracks(to: ctx, center: m.center, rIn: m.rBoss, rOut: m.rOut, pixelPitch: 0.0052 * m.W)
        try writePNG(downsample(ctx.makeImage()!, to: targetPixels), to: assetsURL.appendingPathComponent("groove.png"))
    }

    // Layer 3: Translucent central lathe-turned boss sheen & CNC rings (background fill shows through)
    let bossSheen = renderBossSheenOverlay(renderPx: renderPx)
    try writePNG(downsample(bossSheen, to: targetPixels), to: assetsURL.appendingPathComponent("boss-sheen.png"))

    // Layer 4: Molded satin ivory arc
    do {
        let ctx = makeContext(width: renderPx, height: renderPx)
        drawIvoryArc(ctx, m: m, dark: false, withShadow: false)
        try writePNG(downsample(ctx.makeImage()!, to: targetPixels), to: assetsURL.appendingPathComponent("arc.png"))
    }

    // Layer 5: International orange spherical enamel dot
    do {
        let ctx = makeContext(width: renderPx, height: renderPx)
        drawOrangeDot(ctx, m: m, dark: false, withShadow: false)
        try writePNG(downsample(ctx.makeImage()!, to: targetPixels), to: assetsURL.appendingPathComponent("dot.png"))
    }

    let json = """
    {
      "fill" : {
        "linear-gradient" : [
          "srgb:0.93725,0.92549,0.90196,1.00000",
          "srgb:0.78824,0.77255,0.73725,1.00000"
        ]
      },
      "fill-specializations" : [
        {
          "appearance" : "dark",
          "value" : {
            "linear-gradient" : [
              "srgb:0.22745,0.22353,0.21569,1.00000",
              "srgb:0.10588,0.10196,0.09804,1.00000"
            ]
          }
        }
      ],
      "groups" : [
        {
          "name" : "Dial",
          "layers" : [
            {
              "name" : "dot",
              "image-name" : "dot.png",
              "glass" : false
            },
            {
              "name" : "arc",
              "image-name" : "arc.png",
              "glass" : false
            }
          ]
        },
        {
          "name" : "Housing",
          "layers" : [
            {
              "name" : "boss-sheen",
              "image-name" : "boss-sheen.png",
              "glass" : false
            },
            {
              "name" : "groove",
              "image-name" : "groove.png",
              "glass" : false
            },
            {
              "name" : "chassis-sheen",
              "image-name" : "chassis-sheen.png",
              "glass" : false
            }
          ]
        }
      ],
      "supported-platforms" : {
        "squares" : "shared"
      }
    }
    """
    try json.write(to: iconURL.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)
}

// MARK: - Preview Contact Sheet

private func drawLabel(_ ctx: CGContext, text: String, at point: CGPoint, darkBg: Bool, size: CGFloat = 13) {
    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.current = nsCtx
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: size, weight: .medium),
        .foregroundColor: NSColor(white: darkBg ? 0.86 : 0.22, alpha: 1.0)
    ]
    NSAttributedString(string: text, attributes: attrs).draw(at: point)
    NSGraphicsContext.restoreGraphicsState()
}

private func exportPreviewSheet(to url: URL) throws {
    let w = 1320
    let h = 1160
    let ctx = makeContext(width: w, height: h)

    // Top-left quadrant: Light icon on neutral light desktop (#EAE8E3)
    ctx.setFillColor(RGBA(0xEAE8E3).cgColor)
    ctx.fill(CGRect(x: 0, y: 600, width: 660, height: 560))

    // Top-right quadrant: Dark icon on dark desktop (#171718)
    ctx.setFillColor(RGBA(0x171718).cgColor)
    ctx.fill(CGRect(x: 660, y: 600, width: 660, height: 560))

    // Bottom-left strip: Light & Dark 256px cross-bg checks
    ctx.setFillColor(RGBA(0x232426).cgColor)
    ctx.fill(CGRect(x: 0, y: 260, width: 660, height: 340))
    ctx.setFillColor(RGBA(0xF5F4F0).cgColor)
    ctx.fill(CGRect(x: 660, y: 260, width: 660, height: 340))

    // Bottom ladder: light & dark swatches for 128, 64, 32, 16
    ctx.setFillColor(RGBA(0xEFECE6).cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: 660, height: 260))
    ctx.setFillColor(RGBA(0x1B1B1D).cgColor)
    ctx.fill(CGRect(x: 660, y: 0, width: 660, height: 260))

    let light512 = renderFlattenedIcon(targetPixels: 512, dark: false)
    let dark512 = renderFlattenedIcon(targetPixels: 512, dark: true)

    ctx.draw(light512, in: CGRect(x: 74, y: 634, width: 512, height: 512))
    drawLabel(ctx, text: "DEFAULT (LIGHT) · 512PX", at: CGPoint(x: 24, y: 612), darkBg: false)

    ctx.draw(dark512, in: CGRect(x: 734, y: 634, width: 512, height: 512))
    drawLabel(ctx, text: "DARK MODE · 512PX", at: CGPoint(x: 684, y: 612), darkBg: true)

    let light256 = renderFlattenedIcon(targetPixels: 256, dark: false)
    let dark256 = renderFlattenedIcon(targetPixels: 256, dark: true)
    ctx.draw(light256, in: CGRect(x: 202, y: 310, width: 256, height: 256))
    drawLabel(ctx, text: "LIGHT ON DARK BG · 256PX", at: CGPoint(x: 24, y: 274), darkBg: true)

    ctx.draw(dark256, in: CGRect(x: 862, y: 310, width: 256, height: 256))
    drawLabel(ctx, text: "DARK ON LIGHT BG · 256PX", at: CGPoint(x: 684, y: 274), darkBg: false)

    let ladder: [(Int, CGImage, CGImage)] = [
        (128, renderFlattenedIcon(targetPixels: 128, dark: false), renderFlattenedIcon(targetPixels: 128, dark: true)),
        (64, renderFlattenedIcon(targetPixels: 64, dark: false), renderFlattenedIcon(targetPixels: 64, dark: true)),
        (32, renderFlattenedIcon(targetPixels: 32, dark: false), renderFlattenedIcon(targetPixels: 32, dark: true)),
        (16, renderFlattenedIcon(targetPixels: 16, dark: false), renderFlattenedIcon(targetPixels: 16, dark: true))
    ]

    var xOffset: CGFloat = 44
    for (sz, imgL, imgD) in ladder {
        let s = CGFloat(sz)
        ctx.draw(imgL, in: CGRect(x: xOffset, y: 92 + (128 - s) * 0.5, width: s, height: s))
        drawLabel(ctx, text: "\(sz)px", at: CGPoint(x: xOffset, y: 52), darkBg: false, size: 12)

        ctx.draw(imgD, in: CGRect(x: 660 + xOffset, y: 92 + (128 - s) * 0.5, width: s, height: s))
        drawLabel(ctx, text: "\(sz)px", at: CGPoint(x: 660 + xOffset, y: 52), darkBg: true, size: 12)
        xOffset += s + 54
    }

    drawLabel(ctx, text: "LIGHT SIZE LADDER (128 · 64 · 32 · 16)", at: CGPoint(x: 24, y: 18), darkBg: false)
    drawLabel(ctx, text: "DARK SIZE LADDER (128 · 64 · 32 · 16)", at: CGPoint(x: 684, y: 18), darkBg: true)

    try writePNG(ctx.makeImage()!, to: url)
}

// MARK: - Main Execution

let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let resourcesDir = cwd.appendingPathComponent("Resources", isDirectory: true)
let buildDir = cwd.appendingPathComponent("build", isDirectory: true)
let iconsetDir = buildDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
let iconBundleDir = resourcesDir.appendingPathComponent("AppIcon.icon", isDirectory: true)

try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: buildDir, withIntermediateDirectories: true)
try? FileManager.default.removeItem(at: iconsetDir)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
try? FileManager.default.removeItem(at: iconBundleDir)

let slots: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in slots {
    let img = renderFlattenedIcon(targetPixels: px, dark: false)
    try writePNG(img, to: iconsetDir.appendingPathComponent(filename))
}

let icnsPath = resourcesDir.appendingPathComponent("AppIcon.icns").path
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["--convert", "icns", iconsetDir.path, "-o", icnsPath]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fatalError("iconutil failed with status \(proc.terminationStatus)")
}

try exportIconBundle(to: iconBundleDir)

let sheetURL = URL(fileURLWithPath: "/Users/xtt/.gemini/antigravity/brain/6483e884-740f-4924-9e62-eadcdccfcdcb/scratch/icon-preview-sheet.png")
try FileManager.default.createDirectory(at: sheetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try exportPreviewSheet(to: sheetURL)

print("Generated:")
print("  ICNS:   \(icnsPath)")
print("  ICON:   \(iconBundleDir.path)")
print("  SHEET:  \(sheetURL.path)")
