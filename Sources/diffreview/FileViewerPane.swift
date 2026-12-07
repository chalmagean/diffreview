import AppKit
import DiffReviewCore
import SwiftUI

/// The file opened beside the diff, with its own scrolling.
struct FileViewerPane: View {
    let viewer: FileViewer
    let file: OpenFile

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(file.path)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .lineLimit(1).truncationMode(.head)
                    .textSelection(.enabled)
                    .help(file.path)
                Spacer(minLength: 0)
                Button { viewer.close() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Close this file (⌘W)")
                    .accessibilityLabel("Close file")
                    // Takes ⌘W from the window, which would close the whole review.
                    .keyboardShortcut("w", modifiers: .command)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(.bar)
            Divider()
            switch file.content {
            case .code(let code):
                FileTextView(code: code, line: file.line, font: CodeFontSettings.shared.nsFont)
                    // A fresh view per file, so scrolling and selection don't carry over.
                    .id(file.id)
            case .notice(let text):
                Notice(text: text)
                Spacer(minLength: 0)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .background(EvenSplit())
    }
}

/// Gives the pane it's in half the room it shares with the pane to its left, when it opens.
/// A split view otherwise opens a new pane at about its minimum width. Dragged after that, the
/// divider stays where it's put.
private struct EvenSplit: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { SplitterView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class SplitterView: NSView {
        private var isDone = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Once the split view has laid out its new pane.
            DispatchQueue.main.async { [weak self] in self?.split() }
        }

        private func split() {
            guard !isDone, window != nil else { return }
            var pane: NSView = self
            while let parent = pane.superview, !(parent is NSSplitView) { pane = parent }
            guard let splitView = pane.superview as? NSSplitView else { return }
            splitView.layoutSubtreeIfNeeded()
            let panes = splitView.arrangedSubviews
            guard let index = panes.firstIndex(where: { isDescendant(of: $0) }), index > 0 else { return }
            isDone = true
            let left = panes[index - 1].frame.minX
            splitView.setPosition((left + panes[index].frame.maxX - splitView.dividerThickness) / 2,
                                  ofDividerAt: index - 1)
        }
    }
}

/// A whole file's code: read-only, selectable, with line numbers.
private struct FileTextView: NSViewRepresentable {
    let code: OpenFile.Code
    let line: Int?
    let font: NSFont

    func makeCoordinator() -> NSTextStorage { NSTextStorage() }

    func makeNSView(context: Context) -> NSScrollView {
        // Built by hand for TextKit 1, which can say where each line is. The storage owns the
        // rest, so it's kept by the coordinator.
        let layoutManager = NSLayoutManager()
        // Only what's scrolled to is laid out, so big files open at once.
        layoutManager.allowsNonContiguousLayout = true
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        layoutManager.addTextContainer(container)
        context.coordinator.addLayoutManager(layoutManager)

        let textView = NumberedTextView(frame: .zero, textContainer: container)
        textView.isEditable = false
        textView.isRichText = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = .width
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.lineStarts = code.lineStarts
        textView.startLine = line

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NumberedTextView, textView.codeFont != font else { return }
        context.coordinator.setAttributedString(CodeLineNSView.attributed(code.text, tokens: code.tokens, font: font))
        textView.codeFont = font
    }
}

/// A text view that draws line numbers to the left of its text.
private final class NumberedTextView: NSTextView {
    var lineStarts: [Int] = []
    /// The line to show, selected, once the view has its size.
    var startLine: Int?
    var codeFont: NSFont? {
        didSet {
            fitContainer()
            needsDisplay = true
        }
    }

    private static let padding: CGFloat = 12
    private var gutterWidth: CGFloat {
        let digit = ("0" as NSString).size(withAttributes: [.font: codeFont ?? .systemFont(ofSize: 12)]).width
        return Self.padding + ceil(CGFloat(max(3, String(lineStarts.count).count)) * digit) + Self.padding
    }

    override var textContainerOrigin: NSPoint { NSPoint(x: gutterWidth, y: 0) }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitContainer()
    }

    private func fitContainer() {
        guard let textContainer, codeFont != nil else { return }
        let width = max(50, bounds.width - gutterWidth)
        if textContainer.size.width != width {
            textContainer.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // Once it's laid out at its real width, where lines have their real positions.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
            self.showStartLine()
        }
    }

    private func showStartLine() {
        guard let line = startLine, let layoutManager, let textContainer, !lineStarts.isEmpty else { return }
        startLine = nil
        let index = min(max(line, 1), lineStarts.count) - 1
        let end = index + 1 < lineStarts.count ? lineStarts[index + 1] : (string as NSString).length
        let range = NSRange(location: lineStarts[index], length: end - lineStarts[index])
        setSelectedRange(range)
        // Everything above has to be laid out to know how far down the line is.
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: end))
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        sizeToFit()
        scrollToVisible(NSRect(x: 0, y: rect.midY - visibleRect.height / 2, width: 1, height: visibleRect.height))
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager, let textContainer, let codeFont else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: codeFont, .foregroundColor: NSColor.secondaryLabelColor]
        let right = gutterWidth - Self.padding
        let length = (string as NSString).length
        let visible = layoutManager.glyphRange(forBoundingRect: NSRect(x: 0, y: rect.minY, width: textContainer.size.width, height: rect.height),
                                               in: textContainer)
        let characters = layoutManager.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
        var line = firstLine(startingAtOrAfter: characters.location)
        while line < lineStarts.count, lineStarts[line] <= NSMaxRange(characters) {
            let start = lineStarts[line]
            // An empty last line has no glyphs, only the room after the final newline.
            let fragment = start < length
                ? layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: start), effectiveRange: nil)
                : layoutManager.extraLineFragmentRect
            let number = "\(line + 1)" as NSString
            number.draw(at: NSPoint(x: right - number.size(withAttributes: attributes).width, y: fragment.minY),
                        withAttributes: attributes)
            line += 1
        }
    }

    /// Binary search: files can be long and this runs on every redraw.
    private func firstLine(startingAtOrAfter location: Int) -> Int {
        var (low, high) = (0, lineStarts.count)
        while low < high {
            let middle = (low + high) / 2
            if lineStarts[middle] < location { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
