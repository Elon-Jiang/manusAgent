import AppKit
import SwiftUI

struct MailboxView: NSViewRepresentable {
    let text: String
    let fontSize: CGFloat
    let fontName: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let view = NSTextView()
        view.isEditable = false
        view.isSelectable = true
        view.usesFindBar = true
        view.backgroundColor = NSColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 1)
        view.textColor = NSColor(red: 0.85, green: 0.85, blue: 0.88, alpha: 1)
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        view.string = text
        view.font = NSFont(name: fontName, size: fontSize)
            ?? NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }
}
