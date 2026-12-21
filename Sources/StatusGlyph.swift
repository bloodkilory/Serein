import AppKit

/// 数据图形的颜色与档位共用一套规则，适配两种系统外观。
enum MeterTone: Equatable {
    case storage, normal, warning, critical, unknown

    static func disk(_ used: Double?) -> MeterTone {
        guard let used else { return .unknown }
        if used >= 0.92 { return .critical }
        if used >= 0.85 { return .warning }
        return .storage
    }

    static func pressure(_ pressure: MemoryPressure?) -> MeterTone {
        switch pressure {
        case .normal: .normal
        case .warning: .warning
        case .critical: .critical
        case nil: .unknown
        }
    }

    func color(dark: Bool) -> NSColor {
        let rgb: (Double, Double, Double)
        switch (self, dark) {
        case (.storage, false): rgb = (0.09, 0.34, 0.72)
        case (.storage, true): rgb = (0.45, 0.69, 1)
        case (.normal, false): rgb = (0.04, 0.42, 0.29)
        case (.normal, true): rgb = (0.35, 0.9, 0.68)
        case (.warning, false): rgb = (0.57, 0.27, 0.02)
        case (.warning, true): rgb = (1, 0.72, 0.33)
        case (.critical, false): rgb = (0.66, 0.12, 0.25)
        case (.critical, true): rgb = (1, 0.56, 0.65)
        case (.unknown, false): rgb = (0.32, 0.36, 0.42)
        case (.unknown, true): rgb = (0.63, 0.67, 0.75)
        }
        return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
    }

    func buttonFill(dark: Bool) -> NSColor {
        let rgb: (Double, Double, Double)
        switch (self, dark) {
        case (.storage, false): rgb = (0.09, 0.34, 0.72)
        case (.storage, true): rgb = (0.14, 0.42, 0.82)
        case (.normal, false): rgb = (0.04, 0.42, 0.29)
        case (.normal, true): rgb = (0.06, 0.48, 0.34)
        case (.warning, false): rgb = (0.57, 0.27, 0.02)
        case (.warning, true): rgb = (0.62, 0.30, 0.03)
        case (.critical, false): rgb = (0.66, 0.12, 0.25)
        case (.critical, true): rgb = (0.74, 0.16, 0.30)
        case (.unknown, false): rgb = (0.32, 0.36, 0.42)
        case (.unknown, true): rgb = (0.36, 0.40, 0.46)
        }
        return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
    }
}

/// 菜单栏容量环与十格内存占用指示器。
struct StatusGlyph: Equatable {
    static let size = NSSize(width: 45, height: 18)
    static let itemWidth: CGFloat = 49
    static let memoryBars = 10

    let used: Double?
    let memory: Double?

    static func barFill(_ index: Int, memory: Double?) -> Double {
        max(0, min(1, (memory ?? 0) * Double(memoryBars) - Double(index)))
    }

    static func memoryColors(dark: Bool) -> (NSColor, NSColor) {
        if dark {
            return (NSColor(srgbRed: 1, green: 0.80, blue: 0.42, alpha: 1),
                    NSColor(srgbRed: 1, green: 0.45, blue: 0.18, alpha: 1))
        }
        return (NSColor(srgbRed: 0.78, green: 0.40, blue: 0.04, alpha: 1),
                NSColor(srgbRed: 0.64, green: 0.28, blue: 0.02, alpha: 1))
    }

    func hasSameReading(as other: StatusGlyph) -> Bool {
        used.map(Self.percent) == other.used.map(Self.percent)
            && memory.map(Self.percent) == other.memory.map(Self.percent)
            && MeterTone.disk(used) == MeterTone.disk(other.used)
    }

    /// 读数明显变化时才插值，保持日常采样安静。
    func needsTransition(to next: StatusGlyph) -> Bool {
        abs((used ?? 0) - (next.used ?? 0)) >= 0.01
            || abs((memory ?? 0) - (next.memory ?? 0)) >= 0.01
    }

    func interpolated(to next: StatusGlyph, fraction: Double) -> StatusGlyph {
        if fraction <= 0 { return self }
        if fraction >= 1 { return next }
        let progress = 1 - pow(1 - fraction, 3)
        func mix(_ start: Double?, _ end: Double?) -> Double? {
            if let start, let end { return start + (end - start) * progress }
            return end
        }
        return StatusGlyph(used: mix(used, next.used), memory: mix(memory, next.memory))
    }

    func image(dark: Bool, highContrast: Bool = false, busyPhase: Double? = nil) -> NSImage {
        NSImage(size: Self.size, flipped: false) { _ in
            draw(dark: dark, highContrast: highContrast, busyPhase: busyPhase)
            return true
        }
    }

    func draw(dark: Bool, highContrast: Bool = false, busyPhase: Double? = nil) {
        let numeralInk = NSColor(white: dark ? 0.98 : 0.08, alpha: 1)
        let center = NSPoint(x: 8.6, y: 9)
        let radius: CGFloat = 6.72
        let ring = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let track = NSBezierPath(ovalIn: ring)
        track.lineWidth = 1.64
        let diskInk = MeterTone.disk(used).color(dark: dark)
        diskInk.withAlphaComponent(highContrast ? 0.58 : 0.32).setStroke()
        track.stroke()
        if let used, used > 0 {
            diskInk.setStroke()
            if used >= 0.997 {
                track.stroke()
            } else {
                let arc = NSBezierPath()
                arc.lineWidth = track.lineWidth
                arc.lineCapStyle = .round
                arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * used,
                              clockwise: true)
                arc.stroke()
            }
        }
        let normalizedBusy = busyPhase.map { $0 - floor($0) }
        if let phase = normalizedBusy {
            let headAngle = 90 - 360 * phase
            let glowArc = NSBezierPath()
            glowArc.lineWidth = 2.6
            glowArc.lineCapStyle = .round
            glowArc.appendArc(withCenter: center, radius: radius, startAngle: headAngle + 95,
                              endAngle: headAngle, clockwise: true)
            diskInk.withAlphaComponent(dark ? 0.55 : 0.65).setStroke()
            glowArc.stroke()

            let sweepArc = NSBezierPath()
            sweepArc.lineWidth = 1.95
            sweepArc.lineCapStyle = .round
            sweepArc.appendArc(withCenter: center, radius: radius, startAngle: headAngle + 76,
                               endAngle: headAngle, clockwise: true)
            NSColor.white.withAlphaComponent(dark ? 0.92 : 0.88).setStroke()
            sweepArc.stroke()
        }

        let diskValue = used.map { String(Self.percent($0)) } ?? "–"
        let isThreeDigit = diskValue.count >= 3
        let diskHeight: CGFloat = isThreeDigit ? 4.65 : 5.85
        let diskStroke: CGFloat = isThreeDigit ? 0.88 : 1.04
        let diskSpacing: CGFloat = isThreeDigit ? 1.05 : 1.20
        drawDigits(diskValue, centeredAt: center, height: diskHeight,
                   stroke: diskStroke, spacing: diskSpacing, ink: numeralInk, maxWidth: 9.8)

        let firstX = 19.1
        let width = 1.62
        let pitch = 2.57
        let height = 14.2
        let y = center.y - height / 2
        let gaugeWidth = Double(Self.memoryBars - 1) * pitch + width
        let gradientBounds = NSRect(x: firstX, y: y, width: gaugeWidth, height: height)
        let (from, to) = Self.memoryColors(dark: dark)
        let gradient = NSGradient(starting: from, ending: to)
        let idle = MeterTone.unknown.color(dark: dark).withAlphaComponent(highContrast ? 0.82 : 0.59)
        let value = memory.map { String(Self.percent($0)) } ?? "–"
        let labelCenter = CGPoint(x: gradientBounds.midX, y: gradientBounds.midY)
        let context = NSGraphicsContext.current?.cgContext
        context?.saveGState()
        context?.beginTransparencyLayer(auxiliaryInfo: nil)
        for index in 0..<Self.memoryBars {
            let rect = NSRect(x: firstX + Double(index) * pitch, y: y, width: width, height: height)
            let bar = NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2)
            idle.setFill()
            bar.fill()
            let fill = Self.barFill(index, memory: memory)
            if fill > 0 {
                NSGraphicsContext.saveGraphicsState()
                bar.addClip()
                NSBezierPath(rect: NSRect(x: rect.minX, y: rect.minY, width: width * fill, height: height)).addClip()
                gradient?.draw(in: gradientBounds, angle: 0)
                NSGraphicsContext.restoreGraphicsState()
            }
            if let phase = normalizedBusy {
                let barPos = Double(index) / Double(max(1, Self.memoryBars - 1))
                let sweepCenter = phase * 1.32 - 0.16
                let dist = abs(barPos - sweepCenter)
                if dist < 0.26 {
                    let intensity = pow(1 - dist / 0.26, 1.5)
                    NSGraphicsContext.saveGraphicsState()
                    bar.addClip()
                    NSColor.white.withAlphaComponent((dark ? 0.56 : 0.64) * intensity).setFill()
                    NSBezierPath(rect: rect).fill()
                    NSGraphicsContext.restoreGraphicsState()
                }
            }
        }
        if let context {
            cutoutDigits(value, centeredAt: labelCenter, height: 7.5, stroke: 1.22,
                         spacing: 1.45, padding: 1.35, in: context)
        }
        context?.endTransparencyLayer()
        context?.restoreGState()

        drawDigits(value, centeredAt: labelCenter, height: 7.5, stroke: 1.22, spacing: 1.45, ink: numeralInk)
    }

    private static func percent(_ ratio: Double) -> Int {
        Int((min(1, max(0, ratio)) * 100).rounded())
    }

    private func cutoutDigits(_ value: String, centeredAt center: CGPoint, height: CGFloat,
                              stroke: CGFloat, spacing: CGFloat, padding: CGFloat, in context: CGContext) {
        let path = MeterNumerals.path(for: value, height: height, spacing: spacing)
        let bounds = path.boundingBoxOfPath
        context.saveGState()
        context.translateBy(x: center.x - bounds.midX, y: center.y - bounds.midY)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setBlendMode(.clear)
        context.setStrokeColor(NSColor.black.cgColor)
        context.setLineWidth(stroke + padding)
        context.addPath(path)
        context.strokePath()
        context.restoreGState()
    }

    /// 以实际笔画居中。内存数字通过透明图层裁出间隙，避免彩色菜单栏上出现实色光环。
    private func drawDigits(_ value: String, centeredAt center: CGPoint, height: CGFloat,
                            stroke: CGFloat, spacing: CGFloat = 1.45, ink: NSColor, maxWidth: CGFloat? = nil) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        var path = MeterNumerals.path(for: value, height: height, spacing: spacing)
        let width = path.boundingBoxOfPath.width
        if let maxWidth, width + stroke > maxWidth {
            var squeeze = CGAffineTransform(scaleX: (maxWidth - stroke) / width, y: 1)
            path = path.copy(using: &squeeze) ?? path
        }
        let bounds = path.boundingBoxOfPath
        context.saveGState()
        context.translateBy(x: center.x - bounds.midX, y: center.y - bounds.midY)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(ink.cgColor)
        context.setLineWidth(stroke)
        context.addPath(path)
        context.strokePath()
        context.restoreGState()
    }
}
