import Foundation

enum ShellError: LocalizedError {
    case failed(status: Int32, output: String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "Administrator authorization was cancelled."
        case .failed(let status, let output):
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Command failed with status \(status)." : trimmed
        }
    }
}

enum Shell {
    /// Runs a command as the current user and returns combined stdout+stderr.
    @discardableResult
    static func run(_ launchPath: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()

        // Read before waiting: a command that fills the 64 KB pipe buffer would
        // otherwise block forever waiting for someone to drain it.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let output = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw ShellError.failed(status: process.terminationStatus, output: output)
        }
        return output
    }

    /// Runs a command as root behind the standard macOS authorization prompt.
    ///
    /// `SMJobBless` would avoid re-prompting, but it requires a Developer ID
    /// signature. This works with an ad-hoc signed build at the cost of one
    /// password prompt per privileged action — see the README for the optional
    /// sudoers rule that removes the prompt.
    @discardableResult
    static func runPrivileged(_ command: String, prompt: String) throws -> String {
        let script = """
        do shell script \(appleScriptString(command)) \
        with prompt \(appleScriptString(prompt)) \
        with administrator privileges
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let output = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            // -128 is the AppleScript "user cancelled" code; report it as a cancel
            // rather than as a mount failure.
            if output.contains("-128") { throw ShellError.cancelled }
            throw ShellError.failed(status: process.terminationStatus, output: output)
        }
        return output
    }

    /// Quotes a Swift string as an AppleScript string literal.
    private static func appleScriptString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// Quotes a string for safe use as a single POSIX shell word.
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
