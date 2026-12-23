import SwiftUI
import UIKit

public extension UIColor {
    /// Initializes a `UIColor` from a hexadecimal string (`#RGB`, `#RRGGBB`, or `#RRGGBBAA`).
    convenience init(hex: String, alpha overrideAlpha: CGFloat? = nil) {
        let cleaned = hex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")

        var value: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&value) else {
            self.init(red: 0.18, green: 0.44, blue: 0.88, alpha: overrideAlpha ?? 1.0)
            return
        }

        let r: CGFloat
        let g: CGFloat
        let b: CGFloat
        let a: CGFloat

        switch cleaned.count {
        case 3:
            r = CGFloat((value >> 8) & 0xF) / 15.0
            g = CGFloat((value >> 4) & 0xF) / 15.0
            b = CGFloat(value & 0xF) / 15.0
            a = 1.0
        case 6:
            r = CGFloat((value >> 16) & 0xFF) / 255.0
            g = CGFloat((value >> 8) & 0xFF) / 255.0
            b = CGFloat(value & 0xFF) / 255.0
            a = 1.0
        case 8:
            r = CGFloat((value >> 24) & 0xFF) / 255.0
            g = CGFloat((value >> 16) & 0xFF) / 255.0
            b = CGFloat((value >> 8) & 0xFF) / 255.0
            a = CGFloat(value & 0xFF) / 255.0
        default:
            r = 0.18
            g = 0.44
            b = 0.88
            a = 1.0
        }

        self.init(red: r, green: g, blue: b, alpha: overrideAlpha ?? a)
    }

    /// Exports the color into an uppercase `#RRGGBB` or `#RRGGBBAA` hexadecimal string.
    func toHexString(includeAlpha: Bool = false) -> String {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 1

        if !getRed(&r, green: &g, blue: &b, alpha: &a) {
            var white: CGFloat = 0
            if getWhite(&white, alpha: &a) {
                r = white
                g = white
                b = white
            } else if let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB),
                      let converted = cgColor.converted(to: srgbSpace, intent: .defaultIntent, options: nil),
                      let components = converted.components,
                      components.count >= 3 {
                r = components[0]
                g = components[1]
                b = components[2]
                a = components.count >= 4 ? components[3] : 1.0
            }
        }

        let ri = Int(round(max(0, min(1, r)) * 255))
        let gi = Int(round(max(0, min(1, g)) * 255))
        let bi = Int(round(max(0, min(1, b)) * 255))
        let ai = Int(round(max(0, min(1, a)) * 255))

        if includeAlpha {
            return String(format: "#%02X%02X%02X%02X", ri, gi, bi, ai)
        } else {
            return String(format: "#%02X%02X%02X", ri, gi, bi)
        }
    }
}

public extension Color {
    /// Initializes a SwiftUI `Color` from a hexadecimal string (`#RGB`, `#RRGGBB`, or `#RRGGBBAA`).
    init(hex: String, opacity: Double? = nil) {
        let uiColor = UIColor(hex: hex, alpha: opacity.map { CGFloat($0) })
        self.init(uiColor: uiColor)
    }

    /// Exports the SwiftUI `Color` to a hexadecimal string.
    func toHexString(includeAlpha: Bool = false) -> String {
        UIColor(self).toHexString(includeAlpha: includeAlpha)
    }
}
