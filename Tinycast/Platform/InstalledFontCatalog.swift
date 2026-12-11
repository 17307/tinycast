import CoreText
import Foundation

/// Installed font families grouped for the General › Appearance pickers; pure CoreText, safe off-main.
enum InstalledFontCatalog {
    struct Option: Identifiable, Hashable, Sendable {
        let family: String
        let title: String
        var isMissing = false

        var id: String { family }
    }

    struct Snapshot: Equatable, Sendable {
        static let empty = Snapshot(primary: [], chinese: [], monospace: [])

        let primary: [Option]
        let chinese: [Option]
        let monospace: [Option]
    }

    nonisolated static func load() -> Snapshot {
        let families = (CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []
        var primary: [Option] = []
        var chinese: [Option] = []
        var monospace: [Option] = []

        for family in families where !family.hasPrefix(".") {
            let descriptor = CTFontDescriptorCreateWithAttributes(
                [kCTFontFamilyNameAttribute: family] as CFDictionary)
            let font = CTFontCreateWithFontDescriptor(descriptor, 13, nil)
            let title = (CTFontCopyLocalizedName(font, kCTFontFamilyNameKey, nil) as String?) ?? family
            let option = Option(family: family, title: title)

            if coversASCII(font) {
                primary.append(option)
                if isMonospaced(font) { monospace.append(option) }
            }
            if coversChinese(font) {
                chinese.append(option)
            }
        }

        let byTitle: (Option, Option) -> Bool = {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.family < $1.family : order == .orderedAscending
        }
        return Snapshot(
            primary: primary.sorted(by: byTitle),
            chinese: chinese.sorted(by: byTitle),
            monospace: monospace.sorted(by: byTitle))
    }

    /// Keeps an uninstalled saved family selectable so a Picker never drops or rewrites it.
    static func options(from list: [Option], selecting current: String?) -> [Option] {
        guard let current = AppFontSelection.normalized(current),
            !list.contains(where: { $0.family == current })
        else { return list }
        let option = Option(family: current, title: localizedTitle(for: current), isMissing: !isInstalled(current))
        return [option] + list
    }

    private static func localizedTitle(for family: String) -> String {
        guard isInstalled(family) else { return family }
        let descriptor = CTFontDescriptorCreateWithAttributes(
            [kCTFontFamilyNameAttribute: family] as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, 13, nil)
        return (CTFontCopyLocalizedName(font, kCTFontFamilyNameKey, nil) as String?) ?? family
    }

    private static func isInstalled(_ family: String) -> Bool {
        let descriptor = CTFontDescriptorCreateWithAttributes(
            [kCTFontFamilyNameAttribute: family] as CFDictionary)
        let matches = CTFontDescriptorCreateMatchingFontDescriptors(
            descriptor, NSSet(object: kCTFontFamilyNameAttribute) as CFSet) as? [CTFontDescriptor]
        return !(matches ?? []).isEmpty
    }

    private nonisolated static func coversASCII(_ font: CTFont) -> Bool {
        var chars: [UniChar] = [0x41, 0x61, 0x30]
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        return CTFontGetGlyphsForCharacters(font, &chars, &glyphs, chars.count)
    }

    private nonisolated static func coversChinese(_ font: CTFont) -> Bool {
        var chars: [UniChar] = [0x4E2D, 0x6587, 0x7684]
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        return CTFontGetGlyphsForCharacters(font, &chars, &glyphs, chars.count)
    }

    /// Checks Latin glyph widths too so CJK faces with the monospace bit set stay out of code fonts.
    private nonisolated static func isMonospaced(_ font: CTFont) -> Bool {
        guard CTFontGetSymbolicTraits(font).contains(.traitMonoSpace) else { return false }
        var chars: [UniChar] = [0x69, 0x57]
        var glyphs = [CGGlyph](repeating: 0, count: 2)
        guard CTFontGetGlyphsForCharacters(font, &chars, &glyphs, 2) else { return false }
        var advances = [CGSize](repeating: .zero, count: 2)
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &advances, 2)
        return advances[0].width > 0 && abs(advances[0].width - advances[1].width) < 0.01
    }
}
