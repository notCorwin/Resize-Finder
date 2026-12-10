import Foundation

final class Logger: @unchecked Sendable {
    let verbose: Bool
    private let lock = NSLock()
    private let dateFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init(verbose: Bool) { self.verbose = verbose }

    func info(_ message: String) { write("INFO", message, toStdErr: false) }
    func warn(_ message: String) { write("WARN", message, toStdErr: true) }
    func error(_ message: String) { write("ERROR", message, toStdErr: true) }
    func debug(_ message: String) { if verbose { write("DEBUG", message, toStdErr: false) } }

    private func write(_ level: String, _ message: String, toStdErr: Bool) {
        lock.lock()
        defer { lock.unlock() }
        let line = "[\(dateFormatter.string(from: Date()))] [\(level)] \(message)\n"
        (toStdErr ? FileHandle.standardError : FileHandle.standardOutput).write(Data(line.utf8))
    }
}
