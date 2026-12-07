import Foundation

/// A file (and maybe lines in it) mentioned in Claude's answer: `app/a.rb`, `a.rb:12-20`,
/// `app/a.rb#L5`. Made into a link in the chat, which shows it: in the diff when the file is
/// changed, else beside it.
public struct FileMention: Equatable, Hashable, Sendable {
    /// Relative to the repository root.
    public var path: String
    /// New-version line numbers; both nil for the whole file.
    public var startLine: Int?
    public var endLine: Int?

    public init(path: String, startLine: Int? = nil, endLine: Int? = nil) {
        self.path = path
        self.startLine = startLine
        self.endLine = startLine == nil ? nil : (endLine ?? startLine)
    }

    static let scheme = "diffreview-file"

    /// The link put on the mention in the chat.
    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "open"
        var items = [URLQueryItem(name: "path", value: path)]
        if let startLine { items.append(URLQueryItem(name: "start", value: String(startLine))) }
        if let endLine { items.append(URLQueryItem(name: "end", value: String(endLine))) }
        components.queryItems = items
        return components.url!
    }

    /// The mention a chat link is for; nil for any other link.
    public init?(url: URL) {
        guard url.scheme == Self.scheme,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let path = items.first(where: { $0.name == "path" })?.value else { return nil }
        let number = { (name: String) in items.first(where: { $0.name == name })?.value.flatMap(Int.init) }
        self.init(path: path, startLine: number("start"), endLine: number("end"))
    }
}

/// Finds the files an answer mentions, among the changed files and the repository's. Only
/// mentions of files that exist count, so words that merely look like file names stay text.
public struct FileMentionFinder: Sendable {
    private let changed: Set<String>
    /// Every known path, changed ones first.
    private let paths: [String]
    private let known: Set<String>

    public init(changed: [String], all: [String]) {
        self.changed = Set(changed)
        var seen: Set<String> = []
        paths = (changed + all).filter { seen.insert($0).inserted }
        known = seen
    }

    public static let empty = FileMentionFinder(changed: [], all: [])

    /// Path-like runs of text, with lines after them ("a.rb:12", "a.rb:3–4", "a.rb#L5-L9").
    private static let candidate = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_./~-])[A-Za-z0-9_./~-]+(?:(?::|#L)\d+(?:[-–]L?\d+)?)?"#)
    /// A candidate split into its path and lines.
    private static let parts = try! NSRegularExpression(
        pattern: #"^(.+?)(?:(?::|#L)(\d+)(?:[-–]L?(\d+))?)?$"#)

    /// The mentions in `text`, in order, with where each is.
    public func mentions(in text: String) -> [(range: Range<String.Index>, mention: FileMention)] {
        guard !paths.isEmpty else { return [] }
        let whole = NSRange(text.startIndex..., in: text)
        return Self.candidate.matches(in: text, range: whole).compactMap { match in
            guard var range = Range(match.range, in: text) else { return nil }
            // A sentence's full stop (or a stray dash) after a bare path isn't part of it.
            while let last = text[range].last, last == "." || last == "-" {
                range = range.lowerBound..<text.index(before: range.upperBound)
            }
            guard !range.isEmpty, let mention = resolve(String(text[range])) else { return nil }
            return (range, mention)
        }
    }

    /// The file a piece of text names ("app/a.rb#L3", "a.rb:2-4"), if it's a known one.
    public func resolve(_ token: String) -> FileMention? {
        let whole = NSRange(token.startIndex..., in: token)
        guard !token.contains("://"),
              let match = Self.parts.firstMatch(in: token, range: whole),
              let pathRange = Range(match.range(at: 1), in: token) else { return nil }
        let number = { (index: Int) in Range(match.range(at: index), in: token).flatMap { Int(token[$0]) } }
        guard let path = file(named: String(token[pathRange])) else { return nil }
        return FileMention(path: path, startLine: number(2), endLine: number(3))
    }

    /// A known path, from a path written in full, from the root ("/Users/…/repo/a.rb"), with
    /// "./", or only its end ("a.rb", "models/a.rb") when one file ends that way (a changed
    /// file wins over unchanged ones).
    private func file(named name: String) -> String? {
        var name = name
        while name.hasPrefix("./") { name.removeFirst(2) }
        // A file has an extension: a dot followed by a letter, in its last component.
        let last = name.split(separator: "/").last.map(String.init) ?? name
        guard let dot = last.lastIndex(of: "."), dot != last.startIndex,
              last[last.index(after: dot)...].first?.isLetter == true else { return nil }

        if known.contains(name) { return name }
        // An absolute (or longer) path: the longest known path it ends with.
        if let longest = paths.filter({ name.hasSuffix("/" + $0) }).max(by: { $0.count < $1.count }) {
            return longest
        }
        let ending = paths.filter { $0.hasSuffix("/" + name) }
        let changedEnding = ending.filter { changed.contains($0) }
        if changedEnding.count == 1 { return changedEnding[0] }
        return ending.count == 1 ? ending[0] : nil
    }
}
