// Simulated tape appearance for the Designer's proof view. Previews only: it
// takes a Bitmap by value, returns a separate RGBA image and never touches the
// dots that print.
//
// The colours are approximate sRGB values chosen for visual inspection. They
// were not measured from any roll, and the model does not simulate burn
// density, heat spread or the printer's contrast. Use it to judge layout,
// legibility and tape colour choices, then confirm on a real label.

import Foundation
import SupvanCore

public struct RGB8: Equatable, Codable, Sendable {
    public var r: UInt8, g: UInt8, b: UInt8
    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) { self.r = r; self.g = g; self.b = b }

    /// WCAG relative luminance, 0 (black) to 1 (white).
    var luminance: Double {
        func channel(_ v: UInt8) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }
}

/// A named combination of tape and surface. Names say what is simulated; none claims to match a specific product.
public enum PaperSubstrate: String, CaseIterable, Codable, Sendable, Identifiable {
    case whiteTape, clearOnLight, clearOnDark, yellowTape, pastelPink, pastelBlue

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .whiteTape: return "White tape"
        case .clearOnLight: return "Clear tape on a light surface"
        case .clearOnDark: return "Clear tape on a dark surface"
        case .yellowTape: return "Yellow tape"
        case .pastelPink: return "Pastel pink tape"
        case .pastelBlue: return "Pastel blue tape"
        }
    }

    /// What is drawn, in a sentence.
    public var detail: String {
        switch self {
        case .whiteTape: return "Dark ink on white."
        case .clearOnLight: return "Clear tape shows the pale surface under it."
        case .clearOnDark: return "Clear tape shows the dark surface under it, so dark ink loses contrast."
        case .yellowTape: return "Dark ink on yellow."
        case .pastelPink: return "Dark ink on pale pink."
        case .pastelBlue: return "Dark ink on pale blue."
        }
    }

    /// Colour of the tape, or of the surface seen through clear tape.
    public var paper: RGB8 {
        switch self {
        case .whiteTape: return RGB8(247, 247, 244)
        case .clearOnLight: return RGB8(232, 230, 222)
        case .clearOnDark: return RGB8(54, 56, 62)
        case .yellowTape: return RGB8(250, 224, 86)
        case .pastelPink: return RGB8(244, 196, 210)
        case .pastelBlue: return RGB8(178, 212, 238)
        }
    }

    public var ink: RGB8 {
        switch self {
        case .clearOnLight: return RGB8(46, 46, 50)
        case .clearOnDark: return RGB8(14, 14, 16)
        default: return RGB8(26, 26, 28)
        }
    }

    /// Contrast ratio of the simulated ink on the simulated paper (WCAG formula, 1 to 21).
    /// A property of these screen colours only, not a measurement of tape.
    public var simulatedContrast: Double {
        let a = paper.luminance, b = ink.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Set when the simulated contrast is low enough to deserve a second look on a real label.
    public var lowContrastNote: String? {
        simulatedContrast < 3
            ? "Simulated contrast is low (\(String(format: "%.1f", simulatedContrast)):1). Check this combination on a real label."
            : nil
    }
}

public struct RGBAImage: Equatable, Sendable {
    public let width: Int
    public let height: Int
    /// Row-major, four bytes per pixel, premultiplied alpha irrelevant (always opaque).
    public let pixels: [UInt8]

    public func pixel(_ x: Int, _ y: Int) -> RGB8 {
        let i = (y * width + x) * 4
        return RGB8(pixels[i], pixels[i + 1], pixels[i + 2])
    }
}

public enum PaperLook {
    /// `bitmap` drawn at `scale` pixels per dot in the given colours. With `smooth`, edges
    /// follow the tape-like rounding of `InkPreview`; without it each dot is a hard square.
    /// `scale` is reduced if the image would exceed `InkPreview.pixelBudget`.
    public static func render(_ bitmap: Bitmap, paper: RGB8, ink: RGB8, smooth: Bool, scale: Int) -> RGBAImage {
        let s = InkPreview.scale(for: bitmap, wanted: scale)
        let shaped: Bitmap
        if smooth { shaped = InkPreview.smooth(bitmap, scale: s) }
        else if s > 1 { shaped = ImageTools.repeatDots(bitmap, by: s) }
        else { shaped = bitmap }
        var px = [UInt8](repeating: 255, count: shaped.width * shaped.height * 4)
        for i in 0..<(shaped.width * shaped.height) {
            let c = shaped.data[i] != 0 ? ink : paper
            px[i * 4] = c.r; px[i * 4 + 1] = c.g; px[i * 4 + 2] = c.b
        }
        return RGBAImage(width: shaped.width, height: shaped.height, pixels: px)
    }

    public static func render(_ bitmap: Bitmap, substrate: PaperSubstrate, scale: Int) -> RGBAImage {
        render(bitmap, paper: substrate.paper, ink: substrate.ink, smooth: true, scale: scale)
    }

    /// Black on white with hard dots: what the 1-bit bitmap contains, nothing added.
    public static func rawDots(_ bitmap: Bitmap, scale: Int) -> RGBAImage {
        render(bitmap, paper: RGB8(255, 255, 255), ink: RGB8(0, 0, 0), smooth: false, scale: scale)
    }
}
