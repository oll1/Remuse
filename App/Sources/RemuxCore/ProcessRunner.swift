import Foundation

public struct RemuxError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum Tools {
    /// Apps do not get the PATH of the terminal, so the Homebrew folders are checked directly.
    public static func locate(_ name: String) throws -> URL {
        let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        for folder in ["/opt/homebrew/bin", "/usr/local/bin"] + path {
            let file = URL(fileURLWithPath: folder).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: file.path) { return file }
        }
        throw RemuxError("\(name) was not found. Install it in Terminal with: brew install ffmpeg")
    }

    /// The text recognition helper sits next to the app's own executable.
    public static func subtitleReader() throws -> URL {
        let folder = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()
        let file = folder.appendingPathComponent("PgsToSrt")
        guard FileManager.default.isExecutableFile(atPath: file.path) else {
            throw RemuxError("The text recognition helper is missing. Please rebuild the app.")
        }
        return file
    }
}

/// Runs a command line tool. Cancelling the task ends the tool.
enum ProcessRunner {
    private final class Handle: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false, silent = false
        private var lastSign = DispatchTime.now()

        func start(_ p: Process) throws {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { throw CancellationError() }
            try p.run()
            process = p
            lastSign = .now()
        }

        func showedSign() { lock.withLock { lastSign = .now() } }
        var wasSilent: Bool { lock.withLock { silent } }

        /// The clock stands still while the Mac sleeps
        func stopIfSilent(for seconds: Double) {
            lock.lock()
            defer { lock.unlock() }
            guard !silent, Double(DispatchTime.now().uptimeNanoseconds - lastSign.uptimeNanoseconds) / 1e9 > seconds else { return }
            silent = true
            end()
        }

        private func end() {
            guard let process, process.isRunning else { return }
            process.terminate()
            // A tool that hangs may not react to that
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        }

        func cancel() {
            lock.lock()
            defer { lock.unlock() }
            cancelled = true
            end()
        }
    }

    private final class ErrorText: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ d: Data) { lock.lock(); data += d; if data.count > 20_000 { data = data.suffix(10_000) }; lock.unlock() }
        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// `patience`: seconds without output after which the tool is stopped
    static func run(_ tool: URL, _ arguments: [String], patience: Double? = nil, onLine: @escaping @Sendable (String) -> Void) async throws {
        let handle = Handle()
        let result: Result<Void, Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    done.resume(returning: Result { try runBlocking(tool, arguments, handle, patience, onLine) })
                }
            }
        } onCancel: { handle.cancel() }
        try Task.checkCancellation()  // a stopped tool also reports an error, cancelling is the real reason
        try result.get()
    }

    /// Apps do not get the language settings of the terminal. Without UTF-8, MKVToolNix cuts off names, paths and its own output at the first "é" or "–".
    private static var environment: [String: String] {
        var all = ProcessInfo.processInfo.environment
        all["LC_ALL"] = nil  // would win over the next one
        all["LC_CTYPE"] = "UTF-8"
        return all
    }

    private static func runBlocking(
        _ tool: URL, _ arguments: [String], _ handle: Handle, _ patience: Double?, _ onLine: @Sendable (String) -> Void
    ) throws {
        let process = Process(), output = Pipe(), errors = Pipe(), errorText = ErrorText()
        process.executableURL = tool
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        try handle.start(process)
        let watch = DispatchSource.makeTimerSource(queue: .global())
        if let patience {
            watch.schedule(deadline: .now() + 1, repeating: 1)
            watch.setEventHandler { handle.stopIfSilent(for: patience) }
        }
        watch.activate()
        defer { watch.cancel() }

        let errorsRead = DispatchGroup()
        DispatchQueue.global().async(group: errorsRead) {
            while case let d = errors.fileHandleForReading.availableData, !d.isEmpty { errorText.append(d) }
        }
        var buffer = Data()
        while case let chunk = output.fileHandleForReading.availableData, !chunk.isEmpty {
            handle.showedSign()
            buffer += chunk
            while let end = buffer.firstIndex(of: 10) {
                onLine(String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self))
                buffer = Data(buffer[(end + 1)...])
            }
        }
        if !buffer.isEmpty { onLine(String(decoding: buffer, as: UTF8.self)) }
        process.waitUntilExit()
        errorsRead.wait()
        if handle.wasSilent { throw RemuxError("\(tool.lastPathComponent) did not respond any more and was stopped.") }
        guard process.terminationStatus == 0 else {
            let detail = errorText.text.split(separator: "\n").suffix(4).joined(separator: "\n")
            throw RemuxError("\(tool.lastPathComponent) failed (code \(process.terminationStatus))" + (detail.isEmpty ? "" : ":\n\(detail)"))
        }
    }

    static func output(_ tool: URL, _ arguments: [String], patience: Double? = nil) async throws -> String {
        final class Lines: @unchecked Sendable { var all: [String] = [] }
        let lines = Lines()
        try await run(tool, arguments, patience: patience) { lines.all.append($0) }
        return lines.all.joined(separator: "\n")
    }
}
