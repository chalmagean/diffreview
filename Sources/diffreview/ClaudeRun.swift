import DiffReviewCore
import Foundation

/// One `claude -p` run: the prompt goes to stdin, stdout comes back line by line, and when the
/// process ends the run is logged. Shared by chats and the guide.
@MainActor
final class ClaudeRun {
    struct Ending {
        let status: Int32
        /// Ended by a signal: stopped.
        let stopped: Bool
        let stderr: String
    }

    private let process = Process()

    /// Starts `claude` and writes `prompt` to it. `onLines` gets stdout's lines as they come,
    /// `onEnd` how the process ended, both on the main thread. Each run is appended to `log`.
    init(executable: String, arguments: [String], directory: URL, prompt: String, log: ClaudeLog,
         onLines: @escaping @MainActor ([String]) -> Void,
         onEnd: @escaping @MainActor (Ending) -> Void) throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ClaudeCommand.environment(ProcessInfo.processInfo.environment)
        process.currentDirectoryURL = directory

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        let reader = LineReader()
        let notable = ErrorCollector()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            let lines = data.isEmpty ? reader.finish() : reader.append(data)
            if data.isEmpty { handle.readabilityHandler = nil }
            guard !lines.isEmpty else { return }
            // Streamed text and whole assistant messages are the answer, shown in the app;
            // everything else (init, results, plain-text errors) goes to the log.
            for line in lines where !line.hasPrefix(#"{"type":"stream_event""#) && !line.hasPrefix(#"{"type":"assistant""#) {
                notable.append(Data((String(line.prefix(4000)) + "\n").utf8))
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { onLines(lines) }
            }
        }
        let errors = ErrorCollector()
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { errors.append(data) }
        }
        process.terminationHandler = { finished in
            let status = finished.terminationStatus
            let stopped = finished.terminationReason == .uncaughtSignal
            // Let the last output lines arrive before deciding how the run ended.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                MainActor.assumeIsolated {
                    log.append("""
                        claude \(arguments.joined(separator: " "))
                        exit status: \(status)\(stopped ? " (signal)" : "")
                        stderr:
                        \(errors.text)
                        output:
                        \(notable.text)
                        """)
                    onEnd(Ending(status: status, stopped: stopped, stderr: errors.text))
                }
            }
        }

        try process.run()
        stdin.fileHandleForWriting.write(Data(prompt.utf8))
        try? stdin.fileHandleForWriting.close()
    }

    func stop() {
        process.terminate()
    }
}

/// Where `claude` runs are recorded (arguments, exit status, stderr, and the output lines that
/// aren't streamed text), so a failure can be looked into after the fact.
struct ClaudeLog: Sendable {
    let url: URL

    /// Appends an entry; failing to write it never gets in the way.
    func append(_ entry: String) {
        let text = "=== \(Date().formatted(.iso8601))\n\(entry)\n"
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Kept small: past 1 MB it starts over.
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size < 1_000_000, let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }
}

/// Cuts stdout into lines; called from the pipe's reading thread only.
private final class LineReader: @unchecked Sendable {
    private var buffer = Data()

    func append(_ data: Data) -> [String] {
        buffer.append(data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            lines.append(String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        return lines
    }

    func finish() -> [String] {
        defer { buffer = Data() }
        return buffer.isEmpty ? [] : [String(decoding: buffer, as: UTF8.self)]
    }
}

/// Output collected on a pipe's thread and read once the process has ended.
private final class ErrorCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}
