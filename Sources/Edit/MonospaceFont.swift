import AppKit
import CoreText

enum MonospaceFont: String, CaseIterable {
    case regular = "Regular"
    case medium = "Medium"
    case semibold = "SemiBold"
    case bold = "Bold"
    case italic = "Italic"
    case boldItalic = "BoldItalic"

    @MainActor
    struct EditorFaces {
        let regular: NSFont
        let bold: NSFont
        let columnWidth: CGFloat
        let fallbackCharacters: CharacterSet

        init(size: CGFloat) {
            let normal = MonospaceFont.regular.at(size)
            let heavy = MonospaceFont.bold.at(size)
            let normalWidth = normal.advancement(forGlyph: normal.glyph(withName: "space")).width
            let heavyWidth = heavy.advancement(forGlyph: heavy.glyph(withName: "space")).width
            let width = max(normalWidth, heavyWidth)
            func matchingColumn(_ font: NSFont, advance: CGFloat) -> NSFont {
                guard advance > 0, advance < width else { return font }
                // Scale the font's metrics without forcing ligatures or marks into one cell.
                let matrix = AffineTransform(scaleByX: width / advance, byY: 1)
                return NSFont(descriptor: font.fontDescriptor.withMatrix(matrix), size: size) ?? font
            }
            regular = matchingColumn(normal, advance: normalWidth)
            bold = matchingColumn(heavy, advance: heavyWidth)
            columnWidth = width
            fallbackCharacters = regular.coveredCharacterSet.intersection(bold.coveredCharacterSet).inverted
        }
    }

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
