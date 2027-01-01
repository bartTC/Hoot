import AppKit
import CoreText
import SwiftUI

/// A measured text block. Positions are top-down in points. Core Text indices
/// are UTF-16 offsets, whereas Find reports Swift Character offsets.
@MainActor
final class CanvasText {
    struct Line {
        let text: CTLine
        let baseline: CGFloat
        let range: NSRange
    }

    private struct Decoration {
        let range: NSRange
        let background: NSColor?
        let strike: Bool
        let underline: Bool
    }

    let wrap: CGFloat?
    let source: AttributedString
    let font: NSFont
    let color: NSColor
    private var decorations: [Decoration] = []
    private(set) var lines: [Line] = []
    private(set) var height: CGFloat
    private(set) var width: CGFloat = 0

    /// A fixed-pitch source line that fits needs no shaping until first drawn.
    init(_ source: AttributedString, font: NSFont, color: NSColor, wrap: CGFloat? = nil,
         spacing: CGFloat = 0, inlineCode: NSFont? = nil) {
        self.wrap = wrap
        self.source = source
        self.font = font
        self.color = color
        height = ceil(font.ascender - font.descender + font.leading)
        if let wrap { typeset(wrap: wrap, spacing: spacing, inlineCode: inlineCode) }
    }

    private func attributed(inlineCode: NSFont?) -> NSAttributedString {
        let text = NSMutableAttributedString(string: String(source.characters))
        var offset = 0
        for run in source.runs {
            let count = source[run.range].utf16.count
            let range = NSRange(location: offset, length: count)
            offset += count
            let intent = run.inlinePresentationIntent ?? []
            var face = intent.contains(.code) ? inlineCode ?? font : font
            if intent.contains(.stronglyEmphasized) {
                face = NSFontManager.shared.convert(face, toHaveTrait: .boldFontMask)
            }
            if intent.contains(.emphasized) {
                face = NSFontManager.shared.convert(face, toHaveTrait: .italicFontMask)
            }
            let ink = run.swiftUI.foregroundColor.map { NSColor($0) } ?? color
            text.setAttributes([.font: face, .foregroundColor: ink], range: range)
            let background = run.swiftUI.backgroundColor.map { NSColor($0) }
            let strike = intent.contains(.strikethrough)
            let underline = run.swiftUI.underlineStyle != nil
            if background != nil || strike || underline {
                decorations.append(Decoration(range: range, background: background,
                                              strike: strike, underline: underline))
            }
        }
        return text
    }

    private func typeset(wrap: CGFloat, spacing: CGFloat, inlineCode: NSFont?) {
        let string = attributed(inlineCode: inlineCode)
        guard string.length > 0 else { return }
        let setter = CTTypesetterCreateWithAttributedString(string)
        var start = 0
        var y: CGFloat = 0
        while start < string.length {
            var count = CTTypesetterSuggestLineBreak(setter, start, max(1, wrap))
            if count == 0 {
                count = (string.string as NSString).rangeOfComposedCharacterSequence(at: start).length
            }
            let line = CTTypesetterCreateLine(setter, CFRange(location: start, length: count))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            width = max(width, CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading)))
            lines.append(Line(text: line, baseline: y + ceil(ascent),
                              range: NSRange(location: start, length: count)))
            y += max(height, ceil(ascent + descent + leading)) + spacing
            start += count
        }
        height = ceil(y - spacing)
    }

    func draw(at origin: CGPoint, in context: CGContext, matches: [Range<Int>] = [],
              current: Range<Int>? = nil, truncate: CGFloat? = nil) {
        if lines.isEmpty, !source.characters.isEmpty {
            let text = attributed(inlineCode: nil)
            lines = [Line(text: CTLineCreateWithAttributedString(text), baseline: ceil(font.ascender),
                          range: NSRange(location: 0, length: text.length))]
        }
        let hits: [(NSRange, Bool)] = matches.isEmpty ? [] : matchRanges(matches, current: current)
        let clip = context.boundingBoxOfClipPath
        for line in lines {
            let baseline = origin.y + line.baseline
            if baseline + font.pointSize < clip.minY || baseline - font.pointSize * 2 > clip.maxY { continue }
            func span(_ range: NSRange) -> CGRect? {
                let part = NSIntersectionRange(range, line.range)
                guard part.length > 0 else { return nil }
                let a = CTLineGetOffsetForStringIndex(line.text, part.location, nil)
                let b = CTLineGetOffsetForStringIndex(line.text, NSMaxRange(part), nil)
                return CGRect(x: origin.x + min(a, b), y: baseline - font.ascender,
                              width: abs(b - a), height: font.ascender - font.descender)
            }
            for item in decorations {
                guard let rect = span(item.range) else { continue }
                if let background = item.background { background.setFill(); rect.fill() }
                color.withAlphaComponent(0.65).setFill()
                if item.strike { CGRect(x: rect.minX, y: baseline - font.xHeight / 2, width: rect.width, height: 1).fill() }
                if item.underline { CGRect(x: rect.minX, y: baseline + 1, width: rect.width, height: 1).fill() }
            }
            for (hit, active) in hits {
                guard let rect = span(hit) else { continue }
                (active ? NSColor.systemOrange : NSColor.systemYellow).withAlphaComponent(active ? 0.75 : 0.4).setFill()
                rect.fill()
            }
            context.saveGState()
            context.translateBy(x: origin.x, y: baseline)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.textPosition = .zero
            if let truncate, CTLineGetTypographicBounds(line.text, nil, nil, nil) > truncate {
                let token = NSAttributedString(string: "…", attributes: [.font: font, .foregroundColor: color])
                let ellipsis = CTLineCreateWithAttributedString(token)
                CTLineDraw(CTLineCreateTruncatedLine(line.text, truncate, .end, ellipsis) ?? ellipsis, context)
            } else {
                CTLineDraw(line.text, context)
            }
            context.restoreGState()
        }
    }

    private func matchRanges(_ matches: [Range<Int>], current: Range<Int>?) -> [(NSRange, Bool)] {
        let text = String(source.characters)
        return matches.compactMap { range in
            guard let start = text.index(text.startIndex, offsetBy: range.lowerBound, limitedBy: text.endIndex),
                  let end = text.index(start, offsetBy: range.count, limitedBy: text.endIndex) else { return nil }
            return (NSRange(start..<end, in: text), current == range)
        }
    }
}

/// Row positions cover the entire document. Locating the first visible row,
/// hit testing, and preserving the top row after rewrapping share this index.
struct CanvasIndex {
    private(set) var edges: [CGFloat] = [0]
    private(set) var positions: [PageRowID: Int] = [:]
    var height: CGFloat { edges.last! }
    var count: Int { edges.count - 1 }

    mutating func append(_ height: CGFloat, id: PageRowID? = nil) {
        if let id { positions[id] = count }
        edges.append(self.height + max(1, ceil(height)))
    }

    mutating func resize(_ row: Int, to height: CGFloat) {
        let delta = max(1, ceil(height)) - (edges[row + 1] - edges[row])
        for i in (row + 1)..<edges.count { edges[i] += delta }
    }

    func first(at y: CGFloat) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if edges[mid + 1] <= y { low = mid + 1 } else { high = mid }
        }
        return low
    }

    func rows(in rect: CGRect) -> Range<Int> {
        let start = first(at: rect.minY)
        guard rect.height > 0, rect.maxY > 0 else { return start..<start }
        return start..<min(count, first(at: rect.maxY.nextDown) + 1)
    }
}
