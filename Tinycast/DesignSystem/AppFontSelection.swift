import AppKit
import SwiftUI

/// User-configured font families; nil in any slot follows macOS's system face.
struct AppFontSelection: Equatable, Hashable, Sendable {
    static let system = AppFontSelection()

    var primary: String?
    var chinese: String?
    var monospace: String?

    init(primary: String? = nil, chinese: String? = nil, monospace: String? = nil) {
        self.primary = Self.normalized(primary)
        self.chinese = Self.normalized(chinese)
        self.monospace = Self.normalized(monospace)
    }

    var isSystem: Bool {
        primary == nil && chinese == nil && monospace == nil
    }

    static func normalized(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
        else { return nil }
        return trimmed
    }
}

/// Resolves SwiftUI and AppKit fonts with optional primary, Chinese cascade, and monospace faces.
enum AppFontResolver {
    static func nsFont(
        for style: NSFont.TextStyle, scale: CGFloat = 1, weight: NSFont.Weight? = nil,
        monospaced: Bool = false, selection: AppFontSelection
    ) -> NSFont {
        let preferred = NSFont.preferredFont(forTextStyle: style)
        let size = scale == 1 ? preferred.pointSize : (preferred.pointSize * scale).rounded()

        if monospaced {
            return nsFont(
                size: size, weight: weight ?? .regular, monospaced: true, selection: selection)
        }

        if selection.primary == nil, selection.chinese == nil {
            if let weight { return .systemFont(ofSize: size, weight: weight) }
            guard scale != 1 else { return preferred }
            return NSFont(descriptor: preferred.fontDescriptor, size: size) ?? preferred
        }

        let effectiveWeight = weight ?? inferredWeight(of: preferred, style: style)
        let base: NSFont
        if let primary = selection.primary,
            let resolved = resolveFace(family: primary, size: size, weight: effectiveWeight)
        {
            base = resolved
        } else if let weight {
            base = .systemFont(ofSize: size, weight: weight)
        } else if scale == 1 {
            base = preferred
        } else {
            base = NSFont(descriptor: preferred.fontDescriptor, size: size) ?? preferred
        }

        return applyingChineseCascade(
            to: base, size: size, weight: effectiveWeight, italic: false, chinese: selection.chinese)
    }

    static func nsFont(
        size: CGFloat, weight: NSFont.Weight = .regular, monospaced: Bool = false,
        selection: AppFontSelection
    ) -> NSFont {
        let base: NSFont
        if monospaced {
            if let mono = selection.monospace,
                let resolved = resolveFace(family: mono, size: size, weight: weight)
            {
                base = resolved
            } else {
                base = .monospacedSystemFont(ofSize: size, weight: weight)
            }
        } else if let primary = selection.primary,
            let resolved = resolveFace(family: primary, size: size, weight: weight)
        {
            base = resolved
        } else {
            base = .systemFont(ofSize: size, weight: weight)
        }

        return applyingChineseCascade(
            to: base, size: size, weight: weight, italic: false, chinese: selection.chinese)
    }

    static func font(
        for style: NSFont.TextStyle, scale: CGFloat = 1, weight: Font.Weight? = nil,
        monospaced: Bool = false, selection: AppFontSelection
    ) -> Font {
        Font(
            nsFont(
                for: style, scale: scale, weight: weight.map(nsWeight), monospaced: monospaced,
                selection: selection))
    }

    static func font(
        size: CGFloat, weight: Font.Weight = .regular, monospaced: Bool = false,
        selection: AppFontSelection
    ) -> Font {
        Font(nsFont(size: size, weight: nsWeight(weight), monospaced: monospaced, selection: selection))
    }

    /// Re-attaches the Chinese cascade because AppKit's trait conversion strips descriptor cascades.
    @MainActor
    static func adding(
        _ traits: NSFontDescriptor.SymbolicTraits, to font: NSFont, selection: AppFontSelection
    ) -> NSFont {
        let combined = font.fontDescriptor.symbolicTraits.union(traits)
        let descriptor = font.fontDescriptor.withSymbolicTraits(combined)
        var result = NSFont(descriptor: descriptor, size: font.pointSize) ?? font
        if traits.contains(.bold), !result.fontDescriptor.symbolicTraits.contains(.bold) {
            result = NSFontManager.shared.convert(result, toHaveTrait: .boldFontMask)
        }
        if traits.contains(.italic), !result.fontDescriptor.symbolicTraits.contains(.italic) {
            result = NSFontManager.shared.convert(result, toHaveTrait: .italicFontMask)
        }
        guard let chinese = selection.chinese else { return result }
        let weight: NSFont.Weight = combined.contains(.bold) ? .bold : inferredWeight(of: result, style: nil)
        return applyingChineseCascade(
            to: result, size: result.pointSize, weight: weight, italic: combined.contains(.italic),
            chinese: chinese)
    }

    static func nsWeight(_ weight: Font.Weight) -> NSFont.Weight {
        switch weight {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .regular
        }
    }

    private static func applyingChineseCascade(
        to base: NSFont, size: CGFloat, weight: NSFont.Weight, italic: Bool, chinese: String?
    ) -> NSFont {
        guard let chinese,
            let cjk = resolveFace(family: chinese, size: size, weight: weight, italic: italic)
        else { return base }
        let cascaded = base.fontDescriptor.addingAttributes([.cascadeList: [cjk.fontDescriptor]])
        return NSFont(descriptor: cascaded, size: size) ?? base
    }

    private static func resolveFace(
        family: String, size: CGFloat, weight: NSFont.Weight, italic: Bool = false
    ) -> NSFont? {
        var traits: [NSFontDescriptor.TraitKey: Any] = [.weight: weight.rawValue]
        if italic { traits[.symbolic] = NSFontDescriptor.SymbolicTraits.italic.rawValue }
        let descriptor = NSFontDescriptor(fontAttributes: [.family: family, .traits: traits])
        if let font = NSFont(descriptor: descriptor, size: size) { return font }
        guard italic else { return nil }
        let upright = NSFontDescriptor(fontAttributes: [
            .family: family,
            .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue]
        ])
        return NSFont(descriptor: upright, size: size)
    }

    private static func inferredWeight(of font: NSFont, style: NSFont.TextStyle?) -> NSFont.Weight {
        if let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any],
            let raw = traits[.weight] as? CGFloat
        {
            return NSFont.Weight(rawValue: raw)
        }
        switch style {
        case .headline: return .bold
        case .caption2: return .medium
        default: return .regular
        }
    }
}
