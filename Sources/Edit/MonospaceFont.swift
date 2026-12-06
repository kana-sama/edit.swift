import AppKit
import CoreText

enum MonospaceFont: String, CaseIterable {
    case regular = "Regular"
    case medium = "Medium"
    case semibold = "SemiBold"
    case bold = "Bold"
    case italic = "Italic"
    case boldItalic = "BoldItalic"

    private var postScriptName: String { "MonaspaceNeon-\(rawValue)" }

    var fileURL: URL? {
        Bundle.main.url(forResource: postScriptName, withExtension: "otf", subdirectory: "fonts")
    }

    private static let registered: Void = {
        // SwiftTerm and AppKit resolve bold and italic variants through the font family.
        for face in allCases {
            if let url = face.fileURL {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }()

    func at(_ pointSize: CGFloat) -> NSFont {
        _ = Self.registered
        if let font = NSFont(name: postScriptName, size: pointSize) { return font }
        let weight: NSFont.Weight = switch self {
        case .regular, .italic: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold, .boldItalic: .bold
        }
        let fallback = NSFont.monospacedSystemFont(ofSize: pointSize, weight: weight)
        return self == .italic || self == .boldItalic
            ? NSFontManager.shared.convert(fallback, toHaveTrait: .italicFontMask)
            : fallback
    }
}
