import Foundation

final class Logger: @unchecked Sendable {
    let verbose: Bool
    private let lock = NSLock()
    private let dateFormatter: ISO8601DateFormatter

    init(verbose: Bool) {
        self.verbose = verbose
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.dateFormatter = formatter
    }

    func info(_ message: String) {
        write(level: "INFO", message: message, toStdErr: false)
    }

    func warn(_ message: String) {
        write(level: "WARN", message: message, toStdErr: true)
    }

    func error(_ message: String) {
        write(level: "ERROR", message: message, toStdErr: true)
    }

    func debug(_ message: String) {
        guard verbose else { return }
        write(level: "DEBUG", message: message, toStdErr: false)
    }

    private func write(level: String, message: String, toStdErr: Bool) {
        lock.lock()
        defer { lock.unlock() }
        let timestamp = dateFormatter.string(from: Date())
        let line = "[\(timestamp)] [\(level)] \(message)\n"
        let handle = toStdErr ? FileHandle.standardError : FileHandle.standardOutput
        if let data = line.data(using: .utf8) {
            handle.write(data)
        }
    }
}
