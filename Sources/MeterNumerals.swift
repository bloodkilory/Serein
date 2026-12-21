import CoreGraphics

/// 为状态栏的小尺寸读数绘制圆角数字。
enum MeterNumerals {
    static func path(for text: String, height: CGFloat, spacing: CGFloat = 1.45) -> CGPath {
        let combined = CGMutablePath()
        var x: CGFloat = 0
        for character in text {
            let glyph = outline(character)
            let bounds = glyph.boundingBoxOfPath
            let shift = CGAffineTransform(translationX: x - bounds.minX, y: 0)
            combined.addPath(glyph, transform: shift)
            x += bounds.width + spacing
        }
        var scale = CGAffineTransform(scaleX: height / 6, y: height / 6)
        return combined.copy(using: &scale) ?? combined
    }

    private static func outline(_ character: Character) -> CGPath {
        let path = CGMutablePath()
        func move(_ x: CGFloat, _ y: CGFloat) {
            path.move(to: CGPoint(x: x, y: y))
        }
        func line(_ x: CGFloat, _ y: CGFloat) {
            path.addLine(to: CGPoint(x: x, y: y))
        }
        func curve(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            path.addCurve(to: CGPoint(x: x, y: y),
                          control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
        }

        switch character {
        case "0":
            move(1.83, 6)
            curve(3.1, 6, 3.6, 4.9, 3.6, 3)
            curve(3.6, 1.13, 3.1, 0, 1.83, 0)
            curve(0.54, 0, 0.06, 1.13, 0.06, 3)
            curve(0.06, 4.9, 0.54, 6, 1.83, 6)
            path.closeSubpath()
        case "1":
            move(0.12, 4.89)
            line(1.56, 6)
            line(1.56, 0)
        case "2":
            move(0.23, 4.86)
            curve(0.62, 6.45, 3.54, 6.4, 3.54, 4.65)
            curve(3.54, 3.07, 1.33, 1.9, 0.18, 0.12)
            line(3.56, 0.12)
        case "3":
            move(0.33, 5.34)
            curve(1.39, 6.58, 3.62, 6.04, 3.48, 4.71)
            curve(3.41, 3.81, 2.73, 3.37, 1.60, 3.22)
            curve(2.82, 3.22, 3.61, 2.61, 3.61, 1.69)
            curve(3.61, -0.12, 1.03, -0.52, 0.23, 0.72)
        case "4":
            move(3.06, 0)
            line(3.06, 5.94)
            line(0.05, 1.99)
            line(3.90, 1.99)
        case "5":
            move(3.32, 5.93)
            line(0.62, 5.93)
            line(0.34, 3.42)
            curve(1.8, 4.11, 3.55, 3.56, 3.55, 1.88)
            curve(3.55, 0.14, 1.09, -0.58, 0.26, 0.77)
        case "6":
            move(3.22, 5.65)
            curve(1.17, 6.93, 0.06, 4.81, 0.06, 2.49)
            curve(0.06, 0.99, 0.77, 0.01, 1.9, 0.01)
            curve(3.14, 0.01, 3.61, 0.89, 3.61, 1.98)
            curve(3.61, 3.49, 1.89, 4.23, 0.19, 2.88)
        case "7":
            move(0.10, 5.93)
            line(3.61, 5.93)
            curve(2.51, 4.61, 1.74, 2.36, 1.42, 0.1)
        case "8":
            move(1.81, 3.15)
            curve(0.55, 3.52, 0.17, 4.08, 0.25, 4.8)
            curve(0.42, 6.35, 3.19, 6.35, 3.38, 4.8)
            curve(3.46, 4.08, 3.07, 3.52, 1.81, 3.15)
            curve(0.56, 2.81, 0.04, 2.27, 0.06, 1.51)
            curve(0.13, -0.5, 3.51, -0.5, 3.57, 1.51)
            curve(3.61, 2.27, 3.08, 2.81, 1.81, 3.15)
        case "9":
            move(0.38, 0.43)
            curve(2.49, -0.81, 3.6, 1.26, 3.6, 3.56)
            curve(3.6, 5.06, 2.9, 6, 1.76, 6)
            curve(0.52, 6, 0.05, 5.15, 0.05, 4.05)
            curve(0.05, 2.59, 1.75, 1.84, 3.46, 3.11)
        default:
            move(0, 3)
            line(2.4, 3)
        }
        return path
    }
}
