import AppKit

/// The editor's `NSFont`s: the system text styles one step up, since a note is for reading.
@MainActor
enum NoteMarkdownTypography {
    private struct Cache {
        let fonts: AppFontSelection
        let body: NSFont
        let heading1: NSFont
        let heading2: NSFont
        let heading3: NSFont
        let inlineCode: NSFont
        let codeBlock: NSFont

        init(fonts: AppFontSelection) {
            self.fonts = fonts
            let bodySize = NSFont.preferredFont(forTextStyle: .title3).pointSize
            body = AppFontResolver.nsFont(size: bodySize, weight: .regular, selection: fonts)
            heading1 = AppFontResolver.nsFont(
                size: NSFont.preferredFont(forTextStyle: .largeTitle).pointSize, weight: .bold,
                selection: fonts)
            heading2 = AppFontResolver.nsFont(
                size: NSFont.preferredFont(forTextStyle: .title1).pointSize, weight: .bold,
                selection: fonts)
            heading3 = AppFontResolver.nsFont(
                size: NSFont.preferredFont(forTextStyle: .title2).pointSize, weight: .semibold,
                selection: fonts)
            inlineCode = AppFontResolver.nsFont(
                size: bodySize, weight: .regular, monospaced: true, selection: fonts)
            codeBlock = AppFontResolver.nsFont(
                size: bodySize - 1, weight: .regular, monospaced: true, selection: fonts)
        }
    }

    private static var cache = Cache(fonts: .system)

    static var fonts: AppFontSelection {
        get { cache.fonts }
        set {
            guard newValue != cache.fonts else { return }
            cache = Cache(fonts: newValue)
        }
    }

    static var body: NSFont { cache.body }
    static var heading1: NSFont { cache.heading1 }
    static var heading2: NSFont { cache.heading2 }
    static var heading3: NSFont { cache.heading3 }
    static var inlineCode: NSFont { cache.inlineCode }
    static var codeBlock: NSFont { cache.codeBlock }
    /// Small enough that a hidden marker leaves no visible gap, while staying a real glyph run.
    static let hidden = NSFont.systemFont(ofSize: 0.01)

    /// Levels 4 to 6 share the third heading's style.
    static func heading(_ level: Int) -> NSFont {
        switch level {
        case 1: heading1
        case 2: heading2
        default: heading3
        }
    }

    static func adding(_ traits: NSFontDescriptor.SymbolicTraits, to font: NSFont) -> NSFont {
        AppFontResolver.adding(traits, to: font, selection: fonts)
    }

    static func inlineCode(matching font: NSFont) -> NSFont {
        font.pointSize == body.pointSize
            ? inlineCode
            : AppFontResolver.nsFont(
                size: font.pointSize, weight: .regular, monospaced: true, selection: fonts)
    }
}
