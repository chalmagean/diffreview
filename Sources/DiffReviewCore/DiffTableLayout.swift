import Foundation

/// One row of the diff table.
public enum DiffTableRow: Hashable, Sendable {
    /// The file's header, pinned to the top while its rows scroll by.
    case fileHeader(file: Int)
    /// File comments, the file composer and notices; shown even when the file is collapsed.
    case fileTop(file: Int)
    /// One of the file's display rows (a hunk header or a diff line).
    case row(file: Int, index: Int)

    public var file: Int {
        switch self {
        case .fileHeader(let file), .fileTop(let file), .row(let file, _): return file
        }
    }

    /// Where the row comes in the table: by file, then header, top row, and rows in order.
    fileprivate var order: (Int, Int) {
        switch self {
        case .fileHeader(let file): return (file, 0)
        case .fileTop(let file): return (file, 1)
        case .row(let file, let index): return (file, 2 + index)
        }
    }
}

/// The diff as one flat list of table rows: every file's header and top row, then its rows
/// unless it's collapsed, less those folded away. Files are identified by their index.
public struct DiffTableLayout: Sendable {
    public let rows: [DiffTableRow]
    /// Table row of each file's header.
    private let starts: [Int]
    private let shownCounts: [Int]
    /// For files with folded rows: the table row of each of their rows still shown.
    private let foldedPositions: [Int: [Int: Int]]

    /// - Parameter hidden: each file's rows folded away.
    public init(rowCounts: [Int], collapsed: Set<Int>, hidden: [Int: Set<Int>] = [:]) {
        var rows: [DiffTableRow] = []
        var starts: [Int] = []
        var shownCounts: [Int] = []
        var foldedPositions: [Int: [Int: Int]] = [:]
        rows.reserveCapacity(rowCounts.reduce(2 * rowCounts.count, +))
        for (file, count) in rowCounts.enumerated() {
            starts.append(rows.count)
            rows.append(.fileHeader(file: file))
            rows.append(.fileTop(file: file))
            let shown = collapsed.contains(file) ? 0 : count
            shownCounts.append(shown)
            if let hidden = hidden[file], !hidden.isEmpty, shown > 0 {
                var positions: [Int: Int] = [:]
                for index in 0..<shown where !hidden.contains(index) {
                    positions[index] = rows.count
                    rows.append(.row(file: file, index: index))
                }
                foldedPositions[file] = positions
            } else {
                for index in 0..<shown { rows.append(.row(file: file, index: index)) }
            }
        }
        self.rows = rows
        self.starts = starts
        self.shownCounts = shownCounts
        self.foldedPositions = foldedPositions
    }

    /// The table rows that go and come to turn `old` into this layout: `removed` as indices
    /// into `old`, `inserted` as indices into this one. Rows in both stay, so the table keeps
    /// their cells rather than building every visible one again. Both layouts must be of the
    /// same files: they differ only in what's collapsed or folded.
    public func changes(from old: DiffTableLayout) -> (removed: IndexSet, inserted: IndexSet) {
        var removed = IndexSet()
        var inserted = IndexSet()
        // Both lists are in table order: walk them together, like merging sorted lists.
        var i = 0, j = 0
        while i < old.rows.count || j < rows.count {
            if j == rows.count || (i < old.rows.count && old.rows[i].order < rows[j].order) {
                removed.insert(i)
                i += 1
            } else if i == old.rows.count || rows[j].order < old.rows[i].order {
                inserted.insert(j)
                j += 1
            } else {
                i += 1
                j += 1
            }
        }
        return (removed, inserted)
    }

    public func headerRow(ofFile file: Int) -> Int? {
        starts.indices.contains(file) ? starts[file] : nil
    }

    /// The file being read in the table rows on screen (from just under the pinned header to
    /// the bottom of the viewport): the first with code showing, so collapsed files whose
    /// headers stack above it are passed over. With no code on screen, the top row's file.
    public func fileBeingRead(inRows visible: Range<Int>) -> Int? {
        let visible = visible.clamped(to: rows.indices)
        guard let top = visible.first else { return nil }
        for index in visible {
            if case .row(let file, _) = rows[index] { return file }
        }
        return rows[top].file
    }

    /// The table row showing `row`, or nil when it isn't shown.
    public func index(of row: DiffTableRow) -> Int? {
        guard let start = headerRow(ofFile: row.file) else { return nil }
        switch row {
        case .fileHeader: return start
        case .fileTop: return start + 1
        case .row(let file, let index):
            if let positions = foldedPositions[file] { return positions[index] }
            return (0..<shownCounts[file]).contains(index) ? start + 2 + index : nil
        }
    }
}

/// How wide a line of code is in a monospaced font, in character cells, so most lines'
/// heights can be known without laying their text out.
public enum CodeColumns {
    /// - Returns: the columns the text spans, with tabs advancing to the next multiple of
    ///   `tabWidth`; nil when that depends on the font (anything but printable ASCII and tabs).
    public static func width(of text: String, tabWidth: Int = 4) -> Int? {
        var columns = 0
        for byte in text.utf8 {
            switch byte {
            case 0x09: columns += tabWidth - columns % tabWidth
            case 0x20...0x7E: columns += 1
            default: return nil
            }
        }
        return columns
    }
}
