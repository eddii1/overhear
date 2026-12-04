import Foundation

/// Runs user-configured shell commands (custom transcription engines, the
/// after-transcript hook) the way they would run in Terminal.
enum Shell {
    struct Result {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    struct TimedOut: Error {}

    /// The PATH of the user's login shell, so tools installed with Homebrew, pipx
    /// or uv are found even though apps started from Finder get a minimal PATH.
    /// Resolved once: a login shell can take a second to start.
    static let loginPath: String = {
        let fallback = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let marker = "__OVERHEAR_PATH__"
        guard let result = try? execute(shell, ["-lc", "printf '\(marker)%s' \"$PATH\""], environment: [:], timeout: 10),
              let range = result.stdout.range(of: marker)
        else { return fallback }
        let path = String(result.stdout[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? fallback : path
    }()

    /// Runs `command` with /bin/zsh, the login PATH and extra environment variables.
    static func run(_ command: String, environment: [String: String] = [:], timeout: TimeInterval) throws -> Result {
        var env = environment
        env["PATH"] = loginPath
        return try execute("/bin/zsh", ["-c", command], environment: env, timeout: timeout)
    }

    /// Single-quotes a value for the shell.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func execute(_ executable: String, _ arguments: [String], environment: [String: String],
                                timeout: TimeInterval) throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        // Read both pipes while the process runs, or a chatty command fills a pipe and blocks.
        let group = DispatchGroup()
        var stdout = Data(), stderr = Data()
        group.enter()
        DispatchQueue.global().async { stdout = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        DispatchQueue.global().async { stderr = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }

        try process.run()
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 2)
            throw TimedOut()
        }
        group.wait()
        return Result(status: process.terminationStatus,
                      stdout: String(decoding: stdout, as: UTF8.self),
                      stderr: String(decoding: stderr, as: UTF8.self))
    }
}
