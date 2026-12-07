import AppKit
import DiffReviewCore
import SwiftUI

/// The file finder, over the top of the window like VS Code's: type to search, ↑↓ to pick,
/// Return to open. Esc or a click elsewhere closes it.
struct FileFinderOverlay: View {
    let viewer: FileViewer

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.08)
                .contentShape(Rectangle())
                .onTapGesture { viewer.isFinding = false }
            FileFinderPanel(viewer: viewer)
                .frame(maxWidth: 600)
                .padding(.horizontal, 20)
                .padding(.top, 8)
        }
    }
}

private struct FileFinderPanel: View {
    let viewer: FileViewer
    @State private var typed = ""
    @State private var matches: [FileMatch] = []
    @State private var selected = 0

    private static let rowHeight: CGFloat = 26
    private static let visibleRows = 14

    var body: some View {
        VStack(spacing: 0) {
            FinderField(text: $typed, placeholder: "Search files by name (add :42 to go to a line)",
                        onMove: move, onSubmit: { open(selected) }, onCancel: { viewer.isFinding = false })
                .padding(.horizontal, 10).padding(.vertical, 9)
            Divider()
            if let error = viewer.listError {
                Notice(text: "Couldn't list the files: \(error)")
            } else if matches.isEmpty {
                if !typed.isEmpty { Notice(text: "No matching files") }
            } else {
                results
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.35)))
        .shadow(color: .black.opacity(0.3), radius: 14, y: 5)
        .onAppear(perform: search)
        .onChange(of: typed) { search() }
        // The files were listed (again) while the finder was open.
        .onChange(of: viewer.listings) { relist() }
    }

    private var results: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(matches.enumerated()), id: \.offset) { index, match in
                        FileMatchRow(match: match, isSelected: index == selected)
                            .frame(height: Self.rowHeight)
                            .contentShape(Rectangle())
                            .onTapGesture { open(index) }
                    }
                }
            }
            .frame(height: CGFloat(min(matches.count, Self.visibleRows)) * Self.rowHeight)
            .padding(.vertical, 4)
            .onChange(of: selected) { scroll.scrollTo(selected) }
        }
    }

    private func search() {
        matches = viewer.matches(FileQuery(typed).text)
        selected = 0
    }

    /// Searches again, staying on the file that was picked.
    private func relist() {
        let picked = matches.indices.contains(selected) && selected > 0 ? matches[selected].path : nil
        search()
        if let picked { selected = matches.firstIndex { $0.path == picked } ?? 0 }
    }

    /// Past either end, the selection wraps around.
    private func move(by step: Int) {
        guard !matches.isEmpty else { return }
        selected = (selected + step + matches.count) % matches.count
    }

    private func open(_ index: Int) {
        guard matches.indices.contains(index) else { return }
        viewer.open(matches[index].path, line: FileQuery(typed).line)
    }
}

/// A file's name, then its folder, with the letters that matched picked out.
private struct FileMatchRow: View {
    let match: FileMatch
    let isSelected: Bool

    var body: some View {
        let path = match.path as NSString
        let folder = path.deletingLastPathComponent
        let nameStart = path.length - (path.lastPathComponent as NSString).length
        HStack(spacing: 8) {
            Text(marked(path.lastPathComponent, from: nameStart))
                .layoutPriority(1)
            Text(marked(folder, from: 0))
                .font(.callout)
                .foregroundStyle(isSelected ? Color.white.opacity(0.8) : .secondary)
                .truncationMode(.head)
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .foregroundStyle(isSelected ? Color.white : .primary)
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 5).fill(isSelected ? Color(nsColor: .selectedContentBackgroundColor) : .clear))
        .padding(.horizontal, 5)
        .help(match.path)
    }

    /// `text`, which starts at offset `start` of the path.
    private func marked(_ text: String, from start: Int) -> AttributedString {
        let positions = Set(match.positions)
        var result = AttributedString()
        var offset = start
        for character in text {
            var piece = AttributedString(String(character))
            if positions.contains(offset) {
                piece.inlinePresentationIntent = .stronglyEmphasized
                if !isSelected { piece.foregroundColor = .accentColor }
            }
            result += piece
            offset += character.utf16.count
        }
        return result
    }
}

/// The finder's text field. An AppKit one, whose delegate is handed the moves and Return after
/// any input method has had them (and gets ⌃N and ⌃P as moves too).
private struct FinderField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onMove: (Int) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = placeholder
        field.font = .systemFont(ofSize: 14)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        DispatchQueue.main.async { [coordinator = context.coordinator] in
            guard let window = field.window else { return }
            // What had focus gets it back: perhaps a comment being written.
            let current = window.firstResponder as? NSView
            if let editor = current as? NSTextView, editor.isFieldEditor {
                coordinator.previousFocus = editor.delegate as? NSView
            } else {
                coordinator.previousFocus = current
            }
            window.makeFirstResponder(field)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        guard let previous = coordinator.previousFocus, let window = previous.window else { return }
        window.makeFirstResponder(previous)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FinderField
        weak var previousFocus: NSView?

        init(_ parent: FinderField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            default: return false
            }
            return true
        }
    }
}
