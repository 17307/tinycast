import AppKit
import SwiftUI

/// Text QuickLook would show as an icon, set the way its own text preview sets a `.swift`.
struct PlainTextSurface: NSViewRepresentable {
    let text: String
    @Environment(\.metrics) private var metrics

    private static let fontSize: CGFloat = 11
    private static let inset = NSSize(width: 3, height: 3)

    /// The text last set, so a re-render compares Swift strings rather than bridging the view's.
    final class Coordinator {
        var shown: String?
        var fonts: AppFontSelection?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        // Unselectable, as QuickLook's is: a selectable view would take the search field's caret.
        textView.isEditable = false
        textView.isSelectable = false
        textView.textContainerInset = Self.inset
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard context.coordinator.shown != text || context.coordinator.fonts != metrics.fonts,
            let textView = scrollView.documentView as? NSTextView
        else { return }
        context.coordinator.shown = text
        context.coordinator.fonts = metrics.fonts
        let font =
            metrics.fonts.monospace == nil && metrics.fonts.chinese == nil
            ? (NSFont.userFixedPitchFont(ofSize: Self.fontSize)
                ?? .monospacedSystemFont(ofSize: Self.fontSize, weight: .regular))
            : AppFontResolver.nsFont(
                size: Self.fontSize, weight: .regular, monospaced: true, selection: metrics.fonts)
        textView.textStorage?.setAttributedString(
            NSAttributedString(
                string: text,
                attributes: [.font: font, .foregroundColor: NSColor.textColor]))
        textView.scroll(.zero)
    }
}
