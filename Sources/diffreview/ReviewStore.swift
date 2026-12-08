import AppKit
import DiffReviewCore
import Observation

/// One row in a file's diff view.
struct DisplayRow: Identifiable {
    enum Kind {
        case hunkHeader(String)
        /// Index into `DisplayFile.lines`.
        case line(Int)
    }
    let id: Int
    let kind: Kind
}

/// A FileDiff prepared for display: flattened lines and rows computed once. Either the diff,
/// or (`isFullFile`) the whole new version of the file, which keeps the diff's `id` and `diff`.
struct DisplayFile: Identifiable {
    let id: Int
    let diff: FileDiff
    let isFullFile: Bool
    let lines: [DiffLine]
    let rows: [DisplayRow]
    /// Syntax highlighting of each line.
    let tokens: [[SyntaxToken]]
    let language: String
    let gutterDigits: Int
    let anchors: Set<LineAnchor>
    /// Word-level changes per line index: what differs from the paired deleted/added line.
    let emphasis: [Int: [NSRange]]
    /// Index into `rows` of each line.
    let rowOfLine: [Int]
    /// Each line's width in columns, or -1 when it isn't plain ASCII (see `CodeColumns`).
    /// Counted here, off the main thread, so the diff can tell which lines fit without it.
    let columns: [Int32]
    /// Index into `lines` of the line each anchor names.
    let lineOfAnchor: [LineAnchor: Int]
    /// Where the code folds, as indices into `lines`.
    let foldRegions: [FoldRegion]
    /// Index into `foldRegions` of the region each line starts.
    let foldRegionStarting: [Int: Int]

    var path: String { diff.path }

    /// The diff of a file.
    init(id: Int, diff: FileDiff) {
        var lines: [DiffLine] = []
        var rows: [DisplayRow] = []
        var emphasis: [Int: [NSRange]] = [:]
        for hunk in diff.hunks {
            rows.append(DisplayRow(id: rows.count, kind: .hunkHeader(hunk.header)))
            for (index, ranges) in InlineDiff.emphasis(for: hunk.lines) {
                emphasis[lines.count + index] = ranges
            }
            for line in hunk.lines {
                rows.append(DisplayRow(id: rows.count, kind: .line(lines.count)))
                lines.append(line)
            }
        }
        let language = Language.fenceName(forPath: diff.path)
        let maxLine = diff.hunks.map { max($0.oldStart + $0.oldCount, $0.newStart + $0.newCount) }.max() ?? 1
        self.init(id: id, diff: diff, isFullFile: false, lines: lines, rows: rows, emphasis: emphasis,
                  tokens: Syntax.tokenize(hunks: diff.hunks, language: language),
                  language: language, maxLine: maxLine)
    }

    /// The whole new version of a file (`text`), in place of its diff.
    init(id: Int, diff: FileDiff, fullText text: String) {
        let lines = FullFile.lines(of: text, diff: diff)
        let rows = lines.indices.map { DisplayRow(id: $0, kind: .line($0)) }
        let language = Language.fenceName(forPath: diff.path)
        let maxLine = max(lines.count, lines.compactMap(\.oldNumber).max() ?? 1)
        self.init(id: id, diff: diff, isFullFile: true, lines: lines, rows: rows, emphasis: [:],
                  tokens: Syntax.tokenize(lines: lines.map(\.text), language: language),
                  language: language, maxLine: maxLine)
    }

    private init(id: Int, diff: FileDiff, isFullFile: Bool, lines: [DiffLine], rows: [DisplayRow],
                 emphasis: [Int: [NSRange]], tokens: [[SyntaxToken]], language: String, maxLine: Int) {
        self.id = id
        self.diff = diff
        self.isFullFile = isFullFile
        self.lines = lines
        self.rows = rows
        self.emphasis = emphasis
        self.tokens = tokens
        self.language = language
        gutterDigits = max(3, String(maxLine).count)
        anchors = Set(lines.compactMap(\.anchor))
        rowOfLine = rows.compactMap { if case .line = $0.kind { $0.id } else { nil } }
        columns = lines.map { CodeColumns.width(of: codeText($0.text)).map(Int32.init) ?? -1 }
        lineOfAnchor = Dictionary(lines.enumerated().compactMap { i, line in line.anchor.map { ($0, i) } },
                                  uniquingKeysWith: { first, _ in first })
        foldRegions = Self.foldRegions(lines: lines, rows: rows)
        foldRegionStarting = Dictionary(foldRegions.enumerated().map { ($1.start, $0) },
                                        uniquingKeysWith: { first, _ in first })
    }

    /// Where the code folds. In a diff, within each hunk: lines either side of a gap between
    /// hunks aren't one block.
    private static func foldRegions(lines: [DiffLine], rows: [DisplayRow]) -> [FoldRegion] {
        var regions: [FoldRegion] = []
        var hunk: [Int] = []
        func addHunk() {
            guard let first = hunk.first else { return }
            for region in Folding.regions(lines: hunk.map { lines[$0].text }) {
                regions.append(FoldRegion(start: first + region.start, end: first + region.end,
                                          isDefinition: region.isDefinition))
            }
            hunk = []
        }
        for row in rows {
            switch row.kind {
            case .hunkHeader: addHunk()
            case .line(let index): hunk.append(index)
            }
        }
        addHunk()
        return regions
    }
}

/// A contiguous range of selected lines in one file (indices into `DisplayFile.lines`).
/// With offsets set it's a character selection: from `anchorOffset` in line `anchor` to
/// `headOffset` in line `head` (UTF-16 offsets into the line text, without a trailing CR).
struct LineSelection: Equatable {
    var fileID: Int
    var anchor: Int
    var head: Int
    var anchorOffset: Int?
    var headOffset: Int?

    var range: ClosedRange<Int> { min(anchor, head)...max(anchor, head) }
    var isCharacterSelection: Bool { anchorOffset != nil && headOffset != nil }

    /// Start and end positions in document order (character selections only).
    var ordered: (start: (line: Int, offset: Int), end: (line: Int, offset: Int))? {
        guard let a = anchorOffset, let h = headOffset else { return nil }
        let first = (line: anchor, offset: a), second = (line: head, offset: h)
        return (first.line, first.offset) <= (second.line, second.offset) ? (first, second) : (second, first)
    }
}

/// The part of one line covered by a character selection.
struct LineHighlight: Equatable {
    var range: NSRange
    /// The selection continues onto the next line.
    var continues: Bool
}

@MainActor
@Observable
final class ReviewStore {
    let files: [DisplayFile]
    let title: String
    let repoName: String
    /// What's being reviewed (for committed work), printed at the top of the review.
    let context: String?

    var draft: ReviewDraft {
        didSet {
            rebuildIndex()
            scheduleSave()
        }
    }

    var collapsed: Set<Int>
    /// Files shown whole instead of as their diff.
    private(set) var showingFullFile: Set<Int> = []
    /// The whole-file views loaded so far, by file id.
    private(set) var fullFiles: [Int: DisplayFile] = [:]
    /// Why a file's whole version couldn't be shown, by file id.
    private(set) var fullFileErrors: [Int: String] = [:]
    /// The folded code: the lines starting each folded region, by file and view (a line
    /// index names other lines in a file's diff and in its whole version).
    private(set) var folded: [FoldKey: Set<Int>] = [:]
    var selection: LineSelection?
    /// The lines a file mention in a chat pointed at, highlighted until a line is clicked.
    private(set) var mentionSelection: LineSelection?
    /// A text selection is being dragged out; the composer waits until it's done.
    var isDraggingSelection = false
    var composerText = ""
    var fileComposerID: Int?
    var fileComposerText = ""
    var editingID: UUID?
    var editText = ""
    var scrollRequest: ScrollRequest?
    /// The file the diff is scrolled to, highlighted in the sidebar. The guide follows it.
    private(set) var visibleFileID: Int? {
        didSet {
            if let id = visibleFileID, id != oldValue, files.indices.contains(id) { guide.fileShown(files[id].path) }
        }
    }

    struct ScrollRequest: Equatable {
        let fileID: Int
        /// A line to bring into view (an index into the file's lines); nil for the file's top.
        var lineIndex: Int? = nil
        let token = UUID()
    }

    /// path → anchor → comments displayed under that row.
    private(set) var lineComments: [String: [LineAnchor: [ReviewComment]]] = [:]
    /// path → file-level comments, plus line comments whose rows no longer exist in the diff.
    private(set) var fileComments: [String: [ReviewComment]] = [:]
    private(set) var commentCounts: [String: Int] = [:]

    @ObservationIgnored let draftStore: DraftStore
    /// "Ask Claude" chats, shown in the sidebar on the right.
    @ObservationIgnored let chats: ChatStore
    /// The repository's files, which open in VS Code.
    @ObservationIgnored let repository: RepositoryFiles
    /// Claude explaining the branch, and each file the reviewer asks about, in the chats.
    @ObservationIgnored let guide: GuideStore
    /// The Claude account chats run as, in the status bar.
    @ObservationIgnored let account: AccountStore
    /// Reads a file's new version, for showing it whole; nil when that isn't possible.
    @ObservationIgnored private let loadNewContent: ((FileDiff) throws -> String)?
    @ObservationIgnored var onSubmit: ((String) -> Void)?
    @ObservationIgnored private var saveWork: DispatchWorkItem?
    @ObservationIgnored private let filesByPath: [String: DisplayFile]

    /// Prepares every file for display, several at a time: on a big diff this is a good part
    /// of startup. Safe off the main thread.
    nonisolated static func prepare(_ files: [FileDiff]) -> [DisplayFile] {
        let results = PreparedFiles(count: files.count)
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            results.set(i, DisplayFile(id: i, diff: files[i]))
        }
        return results.values.map { $0! }
    }

    private final class PreparedFiles: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var values: [DisplayFile?]
        init(count: Int) { values = Array(repeating: nil, count: count) }
        func set(_ i: Int, _ file: DisplayFile) {
            lock.lock()
            values[i] = file
            lock.unlock()
        }
    }

    init(files display: [DisplayFile], title: String, repoName: String, context: String?,
         draftStore: DraftStore, chats: ChatStore, repository: RepositoryFiles, guide: GuideStore,
         account: AccountStore, loadNewContent: ((FileDiff) throws -> String)? = nil) {
        self.files = display
        self.title = title
        self.repoName = repoName
        self.context = context
        self.draftStore = draftStore
        self.chats = chats
        self.repository = repository
        self.guide = guide
        self.account = account
        self.loadNewContent = loadNewContent
        self.draft = draftStore.load() ?? ReviewDraft()
        self.filesByPath = Dictionary(display.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        self.collapsed = Set(display.filter(\.diff.startsCollapsed).map(\.id))
        rebuildIndex()
        // The diff opens at its first file.
        if let first = display.first { guide.fileShown(first.path) }
    }

    // MARK: - Derived

    var totalAdditions: Int { files.reduce(0) { $0 + $1.diff.additions } }
    var totalDeletions: Int { files.reduce(0) { $0 + $1.diff.deletions } }

    /// Comments on files that aren't part of the current diff (restored from an older draft).
    var staleComments: [ReviewComment] {
        draft.comments.filter { filesByPath[$0.path] == nil }
    }

    /// A line comment whose line is in neither the diff nor the file's whole version (as far
    /// as it's loaded): restored from a draft of an older diff.
    func isOutdated(_ comment: ReviewComment) -> Bool {
        guard let anchor = comment.endAnchor, let file = filesByPath[comment.path] else {
            return comment.endAnchor != nil
        }
        return !file.anchors.contains(anchor) && fullFiles[file.id]?.anchors.contains(anchor) != true
    }

    // MARK: - Diff or whole file

    /// What the diff shows for a file: its diff, or its whole new version.
    func shown(_ id: Int) -> DisplayFile {
        showingFullFile.contains(id) ? fullFiles[id] ?? files[id] : files[id]
    }

    /// Whether a file can be shown whole: it has a new version, and it's text.
    func canShowFullFile(_ id: Int) -> Bool {
        let diff = files[id].diff
        return loadNewContent != nil && diff.newPath != nil && !diff.isBinary
    }

    /// Shows a file whole or as its diff. Its whole version is read the first time.
    func setShowsFullFile(_ id: Int, _ value: Bool) {
        guard value != showingFullFile.contains(id) else { return }
        if value {
            guard canShowFullFile(id), let load = loadNewContent else { return }
            if fullFiles[id] == nil {
                do {
                    fullFiles[id] = DisplayFile(id: id, diff: files[id].diff, fullText: try load(files[id].diff))
                    fullFileErrors[id] = nil
                } catch {
                    fullFileErrors[id] = "\(error)"
                    return
                }
            }
        }
        // Line indices mean other lines in the other view.
        if selection?.fileID == id { cancelComposer() }
        if mentionSelection?.fileID == id { mentionSelection = nil }
        if value { showingFullFile.insert(id) } else { showingFullFile.remove(id) }
        collapsed.remove(id)
        rebuildIndex()
    }

    private func rebuildIndex() {
        var lines: [String: [LineAnchor: [ReviewComment]]] = [:]
        var fileLevel: [String: [ReviewComment]] = [:]
        var counts: [String: Int] = [:]
        for c in draft.comments {
            counts[c.path, default: 0] += 1
            // Under its line when that line is on screen; otherwise with the file comments.
            if let anchor = c.endAnchor, let file = filesByPath[c.path], shown(file.id).anchors.contains(anchor) {
                lines[c.path, default: [:]][anchor, default: []].append(c)
            } else {
                fileLevel[c.path, default: []].append(c)
            }
        }
        lineComments = lines
        fileComments = fileLevel
        commentCounts = counts
    }

    // MARK: - Line selection & composer

    func click(fileID: Int, lineIndex: Int, extend: Bool) {
        editingID = nil
        mentionSelection = nil
        if extend, var sel = selection, sel.fileID == fileID {
            sel.head = lineIndex
            selection = sel
        } else {
            selection = LineSelection(fileID: fileID, anchor: lineIndex, head: lineIndex)
        }
    }

    /// Whole-line selection highlight (character selections highlight text instead), for the
    /// selection being made and for the code the open chat is about.
    func isSelected(fileID: Int, lineIndex: Int) -> Bool {
        [selection, chatSelection, mentionSelection].contains { sel in
            guard let sel, sel.fileID == fileID, !sel.isCharacterSelection else { return false }
            return sel.range.contains(lineIndex)
        }
    }

    func highlight(fileID: Int, lineIndex: Int) -> LineHighlight? {
        highlight(of: selection, fileID: fileID, lineIndex: lineIndex)
            ?? highlight(of: chatSelection, fileID: fileID, lineIndex: lineIndex)
            ?? highlight(of: mentionSelection, fileID: fileID, lineIndex: lineIndex)
    }

    /// The code the active chat is about, as a selection, while the chats are showing: it
    /// stays highlighted as it was when the question was asked.
    private var chatSelection: LineSelection? {
        guard chats.isOpen, let context = chats.active?.focus,
              let start = context.startAnchor, let end = context.endAnchor,
              let id = filesByPath[context.path]?.id,
              let first = shown(id).lineOfAnchor[start], let last = shown(id).lineOfAnchor[end] else { return nil }
        return LineSelection(fileID: id, anchor: first, head: last,
                             anchorOffset: context.startOffset, headOffset: context.endOffset)
    }

    /// The view on screen of the file with this id.
    private func shownFile(_ id: Int) -> DisplayFile? {
        files.indices.contains(id) ? shown(id) : nil
    }

    private func highlight(of selection: LineSelection?, fileID: Int, lineIndex: Int) -> LineHighlight? {
        guard let sel = selection, sel.fileID == fileID, sel.range.contains(lineIndex),
              let ordered = sel.ordered,
              let file = shownFile(fileID) else { return nil }
        let length = (codeText(file.lines[lineIndex].text) as NSString).length
        let (start, end) = ordered
        let from = lineIndex == start.line ? min(start.offset, length) : 0
        let to = lineIndex == end.line ? min(end.offset, length) : length
        return LineHighlight(range: NSRange(location: from, length: max(0, to - from)),
                             continues: lineIndex != end.line)
    }

    func composerLine(fileID: Int) -> Int? {
        guard !isDraggingSelection, let sel = selection, sel.fileID == fileID else { return nil }
        return sel.range.upperBound
    }

    func beginTextSelection(fileID: Int, lineIndex: Int, offset: Int) {
        editingID = nil
        isDraggingSelection = true
        selection = LineSelection(fileID: fileID, anchor: lineIndex, head: lineIndex,
                                  anchorOffset: offset, headOffset: offset)
    }

    func extendTextSelection(fileID: Int, lineIndex: Int, offset: Int) {
        guard var sel = selection, sel.fileID == fileID, sel.isCharacterSelection else { return }
        guard sel.head != lineIndex || sel.headOffset != offset else { return }
        sel.head = lineIndex
        sel.headOffset = offset
        selection = sel
    }

    /// An empty selection is dropped; one that covers whole lines becomes a line selection.
    func endTextSelection() {
        isDraggingSelection = false
        guard var sel = selection, sel.isCharacterSelection else { return }
        if partialText(sel) == nil {
            if sel.anchor == sel.head { selection = nil; return }
            sel.anchorOffset = nil
            sel.headOffset = nil
            selection = sel
        }
    }

    func partialText(_ sel: LineSelection) -> String? {
        guard let ordered = sel.ordered,
              let file = shownFile(sel.fileID) else { return nil }
        return SelectedText.extract(lines: file.lines[sel.range].map(\.text),
                                    startOffset: ordered.start.offset, endOffset: ordered.end.offset)
    }

    func cancelComposer() {
        selection = nil
        isDraggingSelection = false
        composerText = ""
    }

    func addLineComment() {
        guard let sel = selection, let file = shownFile(sel.fileID) else { return }
        let body = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let lines = Array(file.lines[sel.range])
        draft.comments.append(ReviewComment.line(path: file.path, lines: lines, body: body,
                                                 selectedText: partialText(sel)))
        cancelComposer()
    }

    /// Asks Claude what's typed in the composer, about the selected code, in a new chat.
    func askAboutSelection() {
        guard let sel = selection, let file = shownFile(sel.fileID) else { return }
        let question = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        chats.ask(question, about: .lines(path: file.path, lines: Array(file.lines[sel.range]),
                                          selectedText: partialText(sel),
                                          startOffset: sel.ordered?.start.offset, endOffset: sel.ordered?.end.offset))
        cancelComposer()
    }

    /// Asks Claude about the diff as a whole, in a new chat.
    func askAboutReview(_ question: String) {
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        chats.ask(question, about: .review(files: files.map(\.diff)))
    }

    /// Asks Claude what's typed in the file composer, about the whole file, in a new chat.
    func askAboutFile() {
        guard let id = fileComposerID, let file = shownFile(id) else { return }
        let question = fileComposerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        chats.ask(question, about: .file(path: file.path))
        cancelFileComposer()
    }

    func openFileComposer(fileID: Int) {
        fileComposerID = fileID
        collapsed.remove(fileID)
    }

    func cancelFileComposer() {
        fileComposerID = nil
        fileComposerText = ""
    }

    func addFileComment() {
        guard let id = fileComposerID, let file = shownFile(id) else { return }
        let body = fileComposerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        draft.comments.append(ReviewComment.file(path: file.path, body: body))
        cancelFileComposer()
    }

    func beginEdit(_ comment: ReviewComment) {
        editText = comment.body
        editingID = comment.id
    }

    func cancelEdit() {
        editingID = nil
        editText = ""
    }

    func commitEdit() {
        guard let id = editingID else { return }
        update(id, body: editText)
        editText = ""
    }

    func update(_ id: UUID, body: String) {
        guard let i = draft.comments.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            draft.comments.remove(at: i)
        } else {
            draft.comments[i].body = trimmed
        }
        editingID = nil
    }

    func delete(_ id: UUID) {
        draft.comments.removeAll { $0.id == id }
        if editingID == id { editingID = nil }
    }

    func discardStaleComments() {
        let stale = Set(staleComments.map(\.id))
        draft.comments.removeAll { stale.contains($0.id) }
    }

    // MARK: - Folding

    struct FoldKey: Hashable {
        var file: Int
        var fullFile: Bool
    }

    private func foldKey(_ id: Int) -> FoldKey {
        FoldKey(file: id, fullFile: showingFullFile.contains(id))
    }

    /// Whether the code under `line` is folded.
    func isFolded(fileID: Int, line: Int) -> Bool {
        folded[foldKey(fileID)]?.contains(line) == true
    }

    /// Whether `line` starts code that can fold.
    func canFold(fileID: Int, line: Int) -> Bool {
        shown(fileID).foldRegionStarting[line] != nil
    }

    func toggleFold(fileID: Int, line: Int) {
        guard canFold(fileID: fileID, line: line) else { return }
        let key = foldKey(fileID)
        if folded[key]?.contains(line) == true {
            folded[key]?.remove(line)
        } else {
            folded[key, default: []].insert(line)
        }
    }

    /// Whether a file has methods to fold.
    func hasMethods(_ id: Int) -> Bool {
        shown(id).foldRegions.contains(where: \.isDefinition)
    }

    /// Whether any of a file's code is folded.
    func hasFoldedCode(_ id: Int) -> Bool {
        folded[foldKey(id)]?.isEmpty == false
    }

    /// Folds every method of a file, or unfolds everything in it.
    func setMethodsFolded(_ id: Int, _ value: Bool) {
        let starts = value ? Set(shown(id).foldRegions.filter(\.isDefinition).map(\.start)) : []
        folded[foldKey(id)] = starts.isEmpty ? nil : starts
    }

    /// Folds every method of every file, or unfolds all code.
    func setAllMethodsFolded(_ value: Bool) {
        var all: [FoldKey: Set<Int>] = [:]
        if value {
            for file in files {
                let starts = Set(shown(file.id).foldRegions.filter(\.isDefinition).map(\.start))
                if !starts.isEmpty { all[foldKey(file.id)] = starts }
            }
        }
        folded = all
    }

    /// Whether any code is folded, in any file.
    var hasAnyFoldedCode: Bool {
        files.contains { hasFoldedCode($0.id) }
    }

    /// Each file's rows folded away, as shown now.
    func hiddenRows() -> [Int: Set<Int>] {
        var hidden: [Int: Set<Int>] = [:]
        for (key, starts) in folded where !starts.isEmpty && key.fullFile == showingFullFile.contains(key.file) {
            let file = shown(key.file)
            var rows = Set<Int>()
            for start in starts {
                guard let region = file.foldRegionStarting[start] else { continue }
                for line in file.foldRegions[region].hidden { rows.insert(file.rowOfLine[line]) }
            }
            hidden[key.file] = rows
        }
        return hidden
    }

    /// Unfolds the code hiding some lines, to show them.
    private func unfold(fileID: Int, lines: ClosedRange<Int>) {
        let key = foldKey(fileID)
        guard let starts = folded[key] else { return }
        let file = shown(fileID)
        folded[key] = starts.filter { start in
            guard let region = file.foldRegionStarting[start] else { return false }
            return !file.foldRegions[region].hidden.overlaps(lines)
        }
    }

    // MARK: - Files

    func toggleCollapsed(_ id: Int) {
        if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
    }

    func setAllCollapsed(_ value: Bool) {
        collapsed = value ? Set(files.map(\.id)) : []
    }

    func reveal(fileID: Int) {
        // Picked to be read: a file that started folded (a big one) opens. Before the scroll
        // request, so the diff has unfolded it by the time it scrolls.
        collapsed.remove(fileID)
        visibleFileID = fileID
        scrollRequest = ScrollRequest(fileID: fileID)
    }

    /// Shows a file an answer mentions: a changed file in the diff, at the lines mentioned
    /// (highlighted; in the file's whole view when the diff doesn't show them), any other file
    /// opened in VS Code. The chat stays as it is.
    func open(_ mention: FileMention) {
        guard let file = filesByPath[mention.path] else {
            repository.openInEditor(mention.path, line: mention.startLine)
            return
        }
        mentionSelection = nil
        collapsed.remove(file.id)
        visibleFileID = file.id
        guard let start = mention.startLine else {
            scrollRequest = ScrollRequest(fileID: file.id)
            return
        }
        let lines = start...max(start, mention.endLine ?? start)
        var rows = shownRows(file.id, lines)
        if rows == nil, canShowFullFile(file.id) {
            setShowsFullFile(file.id, true)
            rows = shownRows(file.id, lines)
        }
        guard let rows else {
            scrollRequest = ScrollRequest(fileID: file.id)
            return
        }
        mentionSelection = LineSelection(fileID: file.id, anchor: rows.lowerBound, head: rows.upperBound)
        unfold(fileID: file.id, lines: rows)
        scrollRequest = ScrollRequest(fileID: file.id, lineIndex: rows.lowerBound)
    }

    /// The rows on screen for some of a file's new-version lines; nil when none are shown.
    private func shownRows(_ id: Int, _ lines: ClosedRange<Int>) -> ClosedRange<Int>? {
        let rows = lines.compactMap { shown(id).lineOfAnchor[LineAnchor(side: .new, line: $0)] }
        guard let first = rows.min(), let last = rows.max() else { return nil }
        return first...last
    }

    /// Scrolls the diff to the code a chat is about (the lines of its latest question about some).
    func reveal(_ chat: Chat) {
        reveal(chat.focus)
    }

    /// Scrolls the diff to some code: a file, or lines in it.
    func reveal(_ context: ChatContext) {
        guard let file = filesByPath[context.path] else { return }
        collapsed.remove(file.id)
        visibleFileID = file.id
        let line = context.startAnchor.flatMap { shown(file.id).lineOfAnchor[$0] }
        if let line {
            let end = context.endAnchor.flatMap { shown(file.id).lineOfAnchor[$0] } ?? line
            unfold(fileID: file.id, lines: line...max(line, end))
        }
        scrollRequest = ScrollRequest(fileID: file.id, lineIndex: line)
    }

    /// The user scrolled the diff to a file.
    func diffScrolled(toFile fileID: Int) {
        if fileID != visibleFileID { visibleFileID = fileID }
    }

    // MARK: - Persistence & submit

    /// Text typed into an open composer but not yet added is folded in so it is never lost.
    private func commitPendingComposers() {
        if selection != nil, !composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addLineComment()
        }
        if fileComposerID != nil, !fileComposerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addFileComment()
        }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.persist() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Called when the window closes without submitting.
    func saveNow() {
        commitPendingComposers()
        persist()
    }

    private func persist() {
        saveWork?.cancel()
        saveWork = nil
        if draft.isEmpty {
            draftStore.clear()
        } else {
            do {
                try draftStore.save(draft)
            } catch {
                FileHandle.standardError.write(Data("diffreview: could not save draft: \(error)\n".utf8))
            }
        }
    }

    func submit() {
        commitPendingComposers()
        saveWork?.cancel()
        let markdown = MarkdownRenderer.render(draft: draft, files: files.map(\.diff), context: context)
        draftStore.clear()
        onSubmit?(markdown)
    }
}

/// A diff line's text as laid out in the code view (selection offsets index into this).
func codeText(_ text: String) -> String {
    text.hasSuffix("\r") ? String(text.dropLast()) : text
}
