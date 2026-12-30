import AppKit
import SwiftUI

/// Font preferences, stored in UserDefaults. An empty family means "system default".
enum FontPrefs {
    static let listFamily = "listFontFamily"
    static let listSize = "listFontSize"
    static let diffFamily = "diffFontFamily"
    static let diffSize = "diffFontSize"

    /// The text of rendered Markdown files (code in them is set in the diff font).
    static let markdownFamily = "markdownFontFamily"
    static let markdownSize = "markdownFontSize"
    static let markdownLineHeight = "markdownLineHeight"
    static let markdownWidthFactor = "markdownWidthFactor"
    static let defaultMarkdownSize = 13.0
    static let defaultMarkdownWidthFactor = 40.0
    static let markdownWidthRange = 30.0...60.0
    // At 13 pt the system font already occupies about 16 pt. Add ~3 pt between lines.
    static let defaultMarkdownLineHeight = 1.2
    /// Code in rendered Markdown, relative to the text around it: a monospaced font looks
    /// larger than a text font of the same size.
    static let markdownCodeScale = 0.92

    /// The reading column scales with the body font, independently of line spacing.
    static func readingWidth(size: Double, factor: Double) -> CGFloat {
        size * min(max(factor, markdownWidthRange.lowerBound), markdownWidthRange.upperBound)
    }

    static let lineHeight = "diffLineHeight"
    static let defaultLineHeight = 1.0

    static let tabWidth = "tabWidth"
    static let defaultTabWidth = 4

    /// A vertical hairline in the diff after this many characters; 0 turns it off.
    static let columnGuide = "columnGuide"
    static let defaultColumnGuide = 80

    static var currentTabWidth: Int {
        let w = UserDefaults.standard.integer(forKey: tabWidth)
        return w > 0 ? w : defaultTabWidth
    }

    static let defaultListSize = 13.0
    static let defaultDiffSize = 12.0

    static func listFont(family: String, size: Double) -> NSFont {
        resolve(family: family, size: size) ?? .systemFont(ofSize: size)
    }

    static func diffFont(family: String, size: Double) -> NSFont {
        resolve(family: family, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// The font of rendered Markdown text; headings ask for a heavier weight.
    static func markdownFont(family: String, size: Double, weight: NSFont.Weight = .regular) -> NSFont {
        guard !family.isEmpty else { return .systemFont(ofSize: size, weight: weight) }
        // Asked for by weight and normal width. NSFontManager's own weights pick a face of
        // another width in a family that has several (SF Pro's semibold came out expanded).
        let traits: [NSFontDescriptor.TraitKey: Any] = [.weight: weight.rawValue, .width: 0.0]
        let descriptor = NSFontDescriptor(fontAttributes: [.family: family, .traits: traits])
        guard let font = NSFont(descriptor: descriptor, size: size), font.familyName == family else {
            return resolve(family: family, size: size) ?? .systemFont(ofSize: size, weight: weight)
        }
        // A family without a semibold answers with its regular face (Futura): bold then, so
        // that a heading stands out from the text.
        if weight == .semibold, font.fontName == markdownFont(family: family, size: size).fontName {
            return markdownFont(family: family, size: size, weight: .bold)
        }
        return font
    }

    /// Code in rendered Markdown text of a size: the diff font, a little smaller.
    static func markdownCodeFont(family: String, textSize: Double) -> NSFont {
        diffFont(family: family, size: (textSize * markdownCodeScale * 2).rounded() / 2)
    }

    private static func resolve(family: String, size: Double) -> NSFont? {
        guard !family.isEmpty else { return nil }
        return NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)
    }

    /// Width of a digit, used to size the line-number gutter.
    static func digitWidth(_ font: NSFont) -> CGFloat {
        ("0" as NSString).size(withAttributes: [.font: font]).width
    }

    static let allFamilies: [String] = NSFontManager.shared.availableFontFamilies.sorted()

    static let monospacedFamilies: [String] = allFamilies.filter {
        NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: 12)?.isFixedPitch ?? false
    }
}
