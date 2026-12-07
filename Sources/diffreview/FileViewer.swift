import AppKit
import DiffReviewCore
import Observation

/// A file opened beside the diff.
struct OpenFile: Identifiable, Sendable {
    /// New each time a file is opened, also when it's the same one again.
    let id = UUID()
    let path: String
    /// The line to start at.
    let line: Int?
    let content: Content

    enum Content: Sendable {
        case code(Code)
        /// Why there's no code to show.
        case notice(String)
    }

    /// A whole file as one text, ready to show.
    struct Code: Sendable {
        let text: String
        /// Syntax highlighting of `text`.
        let tokens: [SyntaxToken]
        /// Where each line starts in `text` (UTF-16).
        let lineStarts: [Int]

        init(_ source: String, path: String) {
            let lines = DiffParser.splitLines(source).map(codeText)
            var tokens: [SyntaxToken] = []
            var lineStarts: [Int] = []
            var start = 0
            for (line, found) in zip(lines, Syntax.tokenize(lines: lines, language: Language.fenceName(forPath: path))) {
                lineStarts.append(start)
                tokens += found.map { SyntaxToken(location: start + $0.location, length: $0.length, kind: $0.kind) }
                start += line.utf16.count + 1
            }
            text = lines.joined(separator: "\n")
            self.tokens = tokens
            self.lineStarts = lineStarts
        }
    }

    init(path: String, line: Int?, load: (String) throws -> String) {
        self.path = path
        self.line = line
        do {
            let text = try load(path)
            if text.isEmpty {
                content = .notice("Empty file")
            } else if text.utf8.prefix(8000).contains(0) {
                content = .notice("Binary file not shown")
            } else {
                content = .code(Code(text, path: path))
            }
        } catch {
            content = .notice("Couldn't open this file: \(error)")
        }
    }
}

/// The file open beside the diff, and the finder that opens it. Any file of the repository,
/// in the version under review.
@MainActor
@Observable
final class FileViewer {
    private(set) var file: OpenFile? {
        didSet { if oldValue == nil, file != nil { openings += 1 } }
    }
    /// How many times a file has opened with none open before, i.e. the pane appeared.
    private(set) var openings = 0
    var isFinding = false
    private(set) var finder = FileFinder(paths: [])
    /// How many times the files have been listed.
    private(set) var listings = 0
    /// Why the repository's files couldn't be listed.
    private(set) var listError: String?
    /// Finds the files Claude's answers mention, to make them links: the changed files at
    /// first, every file of the repository once they're listed (at startup, in the background).
    private(set) var mentions: FileMentionFinder

    /// Opened files, latest first.
    @ObservationIgnored private var recent: [String] = []
    @ObservationIgnored private let changed: [String]
    @ObservationIgnored private let list: @Sendable () throws -> [String]
    @ObservationIgnored private let load: @Sendable (String) throws -> String
    /// Counts openings and closings, so a slow read doesn't replace what was opened after it.
    @ObservationIgnored private var generation = 0

    init(changed: [String], list: @escaping @Sendable () throws -> [String],
         load: @escaping @Sendable (String) throws -> String) {
        self.changed = changed
        self.list = list
        self.load = load
        mentions = FileMentionFinder(changed: changed, all: [])
        listFiles()
    }

    /// Shows the finder, with the files as last listed until they're listed again.
    func find() {
        isFinding = true
        listFiles()
    }

    /// Lists the repository's files, for the finder and for links to files in answers.
    private func listFiles() {
        Task {
            let result = await Task.detached { [list] in Result { try list() } }.value
            switch result {
            case .success(let paths):
                (finder, listError) = (FileFinder(paths: paths), nil)
                mentions = FileMentionFinder(changed: changed, all: paths)
            case .failure(let error):
                listError = "\(error)"
            }
            listings += 1
        }
    }

    func matches(_ query: String) -> [FileMatch] {
        query.allSatisfy(\.isWhitespace)
            ? finder.suggestions(recent: recent, changed: changed, current: file?.path)
            : finder.search(query)
    }

    func open(_ path: String, line: Int?) {
        isFinding = false
        recent.removeAll { $0 == path }
        recent.insert(path, at: 0)
        generation += 1
        let opening = generation
        Task {
            let opened = await Task.detached { [load] in OpenFile(path: path, line: line, load: load) }.value
            if opening == generation { file = opened }
        }
    }

    func close() {
        generation += 1
        file = nil
    }
}
