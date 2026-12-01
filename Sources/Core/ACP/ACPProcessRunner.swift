import Darwin
import Foundation
import os

// MARK: - Process Runner Utilities & Managed Process (Guardrail D)

enum ACPProcessRunner: Sendable {
    /// Maximum allowed byte length of a single NDJSON line read from stdout (256 KiB).
    static let maxNDJSONLineBytes: Int = 256 * 1024
    /// Maximum bytes retained from child stderr (16 KiB).
    static let maxStderrBytes: Int = 16 * 1024
    /// Wait duration after closing stdin before escalating to SIGTERM (Guardrail D: 400ms).
    static let gracefulShutdownWait: Duration = .milliseconds(400)
    /// Wait duration after SIGTERM before escalating to SIGKILL (Guardrail D).
    static let sigtermGraceWait: Duration = .milliseconds(200)

    /// Canonical native CLI directories prepended ahead of `$PATH` to avoid nvm/pnpm shadowing.
    static func nativeSearchDirectories(homeDirectory: String = NSHomeDirectory()) -> [String] {
        let home = homeDirectory.hasSuffix("/") && homeDirectory.count > 1
            ? String(homeDirectory.dropLast())
            : homeDirectory
        return [
            "\(home)/.local/bin",
            "\(home)/.opencode/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.bun/bin",
            "\(home)/.cargo/bin",
            "\(home)/Library/pnpm",
        ]
    }

    /// Creates a brand-new, empty, read-only (`0o500`) directory under `temporaryDirectory`.
    /// Never points to `$HOME` or any user workspace directory.
    static func makeIsolatedReadOnlyCWD() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("moepeekplus-acp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o500]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        return dir
    }

    /// Restores write permission temporarily and removes an isolated temp `cwd`.
    static func removeIsolatedCWD(_ url: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        _ = try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        _ = try? fm.removeItem(at: url)
    }

    /// Builds child environment with native CLI dirs prepended to `PATH` and loopback `NO_PROXY`/`no_proxy`.
    static func buildChildEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment,
        extra: [String: String] = [:],
        homeDirectory: String = NSHomeDirectory()
    ) -> [String: String] {
        var env = base

        // Prepend native directories ahead of inherited PATH (deduplicated).
        let nativeDirs = nativeSearchDirectories(homeDirectory: homeDirectory)
        let existingPathEntries = (env["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }
        var seenDirs = Set<String>()
        var combinedPath: [String] = []
        for dir in nativeDirs + existingPathEntries {
            if seenDirs.insert(dir).inserted {
                combinedPath.append(dir)
            }
        }
        env["PATH"] = combinedPath.joined(separator: ":")

        // Ensure loopback hosts bypass any system/user HTTP proxy.
        let loopbackHosts = ["127.0.0.1", "localhost", "::1"]
        for key in ["NO_PROXY", "no_proxy"] {
            let existing = (env[key] ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            var merged = existing
            var seenLower = Set(existing.map { $0.lowercased() })
            for host in loopbackHosts where !seenLower.contains(host) {
                merged.append(host)
                seenLower.insert(host)
            }
            env[key] = merged.joined(separator: ",")
        }

        for (k, v) in extra {
            env[k] = v
        }
        return env
    }

    /// Launches a child process in its own POSIX process group (`pgid == pid`) with bounded stdio pipes.
    static func spawn(
        executablePath: String,
        arguments: [String],
        cwd: URL,
        ownsCWD: Bool = false,
        environment: [String: String]? = nil,
        maxLineBytes: Int = maxNDJSONLineBytes,
        maxStderrBytes: Int = maxStderrBytes
    ) throws -> ACPManagedProcess {
        let resolvedEnv = environment ?? buildChildEnvironment()
        return try ACPManagedProcess(
            executablePath: executablePath,
            arguments: arguments,
            cwd: cwd,
            ownsCWD: ownsCWD,
            environment: resolvedEnv,
            maxLineBytes: maxLineBytes,
            maxStderrBytes: maxStderrBytes
        )
    }

    /// Runs a short-lived read-only command (e.g. `<cli> --version`) with bounded output and Guardrail D cleanup.
    static func runQuickOutput(
        executablePath: String,
        arguments: [String],
        timeout: Duration = .seconds(4),
        maxBytes: Int = 8_192
    ) async -> String? {
        guard let cwd = try? makeIsolatedReadOnlyCWD() else { return nil }
        guard let process = try? spawn(
            executablePath: executablePath,
            arguments: arguments,
            cwd: cwd,
            ownsCWD: true,
            maxLineBytes: maxBytes,
            maxStderrBytes: maxBytes
        ) else {
            removeIsolatedCWD(cwd)
            return nil
        }
        process.closeStdin()

        let didTimeout = OSAllocatedUnfairLock(initialState: false)
        let timeoutTask = Task {
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            didTimeout.withLock { $0 = true }
            await process.terminateGracefully(
                gracefulWait: .milliseconds(50),
                sigtermWait: .milliseconds(100)
            )
        }
        defer { timeoutTask.cancel() }

        let captured: String? = await withTaskCancellationHandler {
            var lines: [String] = []
            var totalBytes = 0
            do {
                for try await lineData in process.stdoutLines {
                    if Task.isCancelled || didTimeout.withLock({ $0 }) { break }
                    totalBytes += lineData.count
                    if let line = String(data: lineData, encoding: .utf8) {
                        lines.append(line)
                    }
                    if totalBytes >= maxBytes { break }
                }
            } catch {
                // Best-effort version probe; fall through to partial/stderr output.
            }
            if didTimeout.withLock({ $0 }) || Task.isCancelled {
                return nil
            }
            _ = await process.waitForExit(timeout: .milliseconds(250))
            if didTimeout.withLock({ $0 }) || Task.isCancelled {
                return nil
            }
            let combined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !combined.isEmpty {
                return combined
            }
            let stderrText = process.capturedStderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return stderrText.isEmpty ? nil : stderrText
        } onCancel: {
            timeoutTask.cancel()
            Task {
                await process.terminateGracefully(
                    gracefulWait: .milliseconds(50),
                    sigtermWait: .milliseconds(100)
                )
            }
        }

        timeoutTask.cancel()
        await process.terminateGracefully(
            gracefulWait: .milliseconds(50),
            sigtermWait: .milliseconds(100)
        )
        return didTimeout.withLock({ $0 }) ? nil : captured
    }
}

// MARK: - Managed Subprocess with Process-Group Teardown & Bounded Pipes

final class ACPManagedProcess: @unchecked Sendable {
    struct ExitStatus: Equatable, Sendable {
        let code: Int32
        let signal: Int32?
    }

    private struct MutableState {
        var stdinFD: Int32
        var exitStatus: ExitStatus?
        var exitWaiters: [UUID: CheckedContinuation<ExitStatus?, Never>] = [:]
        var cancelledWaiters: Set<UUID> = []
        var stderrBuffer = Data()
        var stderrTruncated = false
        var didCleanCWD = false
        var isTerminating = false
    }

    let pid: pid_t
    let cwd: URL
    private let ownsCWD: Bool
    private let maxLineBytes: Int
    private let maxStderrBytes: Int
    private let state: OSAllocatedUnfairLock<MutableState>
    private let ioQueue: DispatchQueue
    private let stderrQueue: DispatchQueue
    private let reaperQueue: DispatchQueue

    let stdoutLines: AsyncThrowingStream<Data, Error>

    init(
        executablePath: String,
        arguments: [String],
        cwd: URL,
        ownsCWD: Bool,
        environment: [String: String],
        maxLineBytes: Int,
        maxStderrBytes: Int
    ) throws {
        self.cwd = cwd
        self.ownsCWD = ownsCWD
        self.maxLineBytes = max(64, maxLineBytes)
        self.maxStderrBytes = max(64, maxStderrBytes)
        self.ioQueue = DispatchQueue(label: "com.zac.MoePeekPlus.acp.stdout.\(UUID().uuidString)")
        self.stderrQueue = DispatchQueue(label: "com.zac.MoePeekPlus.acp.stderr.\(UUID().uuidString)")
        self.reaperQueue = DispatchQueue(label: "com.zac.MoePeekPlus.acp.reaper.\(UUID().uuidString)")

        var stdinPipe: [Int32] = [-1, -1]
        var stdoutPipe: [Int32] = [-1, -1]
        var stderrPipe: [Int32] = [-1, -1]

        func closePipes() {
            for fd in stdinPipe + stdoutPipe + stderrPipe where fd >= 0 {
                Darwin.close(fd)
            }
        }

        guard Darwin.pipe(&stdinPipe) == 0,
              Darwin.pipe(&stdoutPipe) == 0,
              Darwin.pipe(&stderrPipe) == 0
        else {
            closePipes()
            throw ACPError.handshakeFailed(message: "Failed to create stdio pipes (errno=\(errno)).")
        }

        // Prevent parent pipe ends from leaking into child processes.
        for parentFD in [stdinPipe[1], stdoutPipe[0], stderrPipe[0]] {
            _ = Darwin.fcntl(parentFD, F_SETFD, FD_CLOEXEC)
        }

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_adddup2(&fileActions, stdinPipe[0], STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stdoutPipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stderrPipe[1], STDERR_FILENO)

        posix_spawn_file_actions_addclose(&fileActions, stdinPipe[0])
        posix_spawn_file_actions_addclose(&fileActions, stdinPipe[1])
        posix_spawn_file_actions_addclose(&fileActions, stdoutPipe[0])
        posix_spawn_file_actions_addclose(&fileActions, stdoutPipe[1])
        posix_spawn_file_actions_addclose(&fileActions, stderrPipe[0])
        posix_spawn_file_actions_addclose(&fileActions, stderrPipe[1])

        // Isolate child working directory to the read-only temp directory.
        cwd.path.withCString { cPath in
            _ = posix_spawn_file_actions_addchdir_np(&fileActions, cPath)
        }

        // Put child into its own POSIX process group (pgid == pid) so Guardrail D can cleanly
        // terminate the entire process tree via `kill(-pid, SIGTERM/SIGKILL)`.
        // Also clear inherited signal masks and reset signal dispositions: Swift Concurrency
        // actors run on libdispatch worker threads that block SIGTERM/SIGCHLD by default, and
        // `posix_spawn` inherits the calling thread's `pthread_sigmask` unless explicitly reset.
        var spawnAttr: posix_spawnattr_t?
        let initAttrResult = posix_spawnattr_init(&spawnAttr)
        guard initAttrResult == 0 else {
            closePipes()
            throw ACPError.handshakeFailed(
                message: "posix_spawnattr_init failed (errno=\(initAttrResult))."
            )
        }
        defer { posix_spawnattr_destroy(&spawnAttr) }

        var emptyMask = sigset_t()
        let emptyMaskResult = sigemptyset(&emptyMask)
        guard emptyMaskResult == 0 else {
            closePipes()
            throw ACPError.handshakeFailed(
                message: "sigemptyset failed (errno=\(errno))."
            )
        }

        let setSigMaskResult = posix_spawnattr_setsigmask(&spawnAttr, &emptyMask)
        guard setSigMaskResult == 0 else {
            closePipes()
            throw ACPError.handshakeFailed(
                message: "posix_spawnattr_setsigmask failed (errno=\(setSigMaskResult))."
            )
        }

        var defaultSignals = sigset_t()
        let fillSignalsResult = sigfillset(&defaultSignals)
        guard fillSignalsResult == 0 else {
            closePipes()
            throw ACPError.handshakeFailed(
                message: "sigfillset failed (errno=\(errno))."
            )
        }

        let setSigDefResult = posix_spawnattr_setsigdefault(&spawnAttr, &defaultSignals)
        guard setSigDefResult == 0 else {
            closePipes()
            throw ACPError.handshakeFailed(
                message: "posix_spawnattr_setsigdefault failed (errno=\(setSigDefResult))."
            )
        }

        var flags: Int16 = Int16(POSIX_SPAWN_SETPGROUP)
        flags |= Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)
        flags |= Int16(POSIX_SPAWN_SETSIGMASK)
        flags |= Int16(POSIX_SPAWN_SETSIGDEF)

        let setFlagsResult = posix_spawnattr_setflags(&spawnAttr, flags)
        guard setFlagsResult == 0 else {
            closePipes()
            throw ACPError.handshakeFailed(
                message: "posix_spawnattr_setflags failed (errno=\(setFlagsResult))."
            )
        }

        let setPgroupResult = posix_spawnattr_setpgroup(&spawnAttr, 0)
        guard setPgroupResult == 0 else {
            closePipes()
            throw ACPError.handshakeFailed(
                message: "posix_spawnattr_setpgroup failed (errno=\(setPgroupResult))."
            )
        }

        let argvStrings = [executablePath] + arguments
        let envStrings = environment.map { "\($0.key)=\($0.value)" }

        let cArgv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) } + [nil]
        let cEnvp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) } + [nil]
        defer {
            for ptr in cArgv { free(ptr) }
            for ptr in cEnvp { free(ptr) }
        }

        var childPID: pid_t = 0
        let spawnResult = executablePath.withCString { cExec in
            posix_spawn(&childPID, cExec, &fileActions, &spawnAttr, cArgv, cEnvp)
        }

        // Always close child ends in parent process.
        Darwin.close(stdinPipe[0])
        Darwin.close(stdoutPipe[1])
        Darwin.close(stderrPipe[1])

        guard spawnResult == 0, childPID > 0 else {
            Darwin.close(stdinPipe[1])
            Darwin.close(stdoutPipe[0])
            Darwin.close(stderrPipe[0])
            throw ACPError.handshakeFailed(
                message: "posix_spawn failed for \(ACPErrorSanitizer.redactHomePath(executablePath)) (errno=\(spawnResult))."
            )
        }

        let spawnedPID = childPID
        self.pid = spawnedPID
        self.state = OSAllocatedUnfairLock(initialState: MutableState(stdinFD: stdinPipe[1]))

        let stdoutReadFD = stdoutPipe[0]
        let stderrReadFD = stderrPipe[0]
        let lineLimit = self.maxLineBytes
        let stderrLimit = self.maxStderrBytes
        let stateLock = self.state
        let ioQueueRef = self.ioQueue
        let stderrQueueRef = self.stderrQueue
        let reaperQueueRef = self.reaperQueue

        // Bounded NDJSON stdout line stream.
        var streamContinuation: AsyncThrowingStream<Data, Error>.Continuation?
        self.stdoutLines = AsyncThrowingStream<Data, Error> { continuation in
            streamContinuation = continuation
        }
        let continuation = streamContinuation!

        // Start stdout reader on dedicated queue (never blocks Swift cooperative pool).
        ioQueueRef.async {
            defer { Darwin.close(stdoutReadFD) }
            var lineBuffer = Data()
            lineBuffer.reserveCapacity(min(lineLimit, 4096))
            var readChunk = [UInt8](repeating: 0, count: 4096)
            var exceeded = false

            while true {
                let bytesRead = Darwin.read(stdoutReadFD, &readChunk, readChunk.count)
                if bytesRead < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if bytesRead == 0 {
                    // EOF
                    break
                }

                var sliceStart = 0
                for idx in 0..<bytesRead {
                    if readChunk[idx] == 0x0A { // '\n'
                        let segmentLength = idx - sliceStart
                        if lineBuffer.count + segmentLength > lineLimit {
                            exceeded = true
                            continuation.finish(
                                throwing: ACPError.bufferLimitExceeded(stream: "stdout", limitBytes: lineLimit)
                            )
                            break
                        }
                        if segmentLength > 0 {
                            lineBuffer.append(contentsOf: readChunk[sliceStart..<idx])
                        }
                        // Strip trailing '\r' if present.
                        if lineBuffer.last == 0x0D {
                            lineBuffer.removeLast()
                        }
                        if !lineBuffer.isEmpty {
                            continuation.yield(lineBuffer)
                            lineBuffer.removeAll(keepingCapacity: true)
                        }
                        sliceStart = idx + 1
                    }
                }
                if exceeded { break }

                if sliceStart < bytesRead {
                    let remainderLength = bytesRead - sliceStart
                    if lineBuffer.count + remainderLength > lineLimit {
                        exceeded = true
                        continuation.finish(
                            throwing: ACPError.bufferLimitExceeded(stream: "stdout", limitBytes: lineLimit)
                        )
                        break
                    }
                    lineBuffer.append(contentsOf: readChunk[sliceStart..<bytesRead])
                }
            }

            if !exceeded {
                if lineBuffer.last == 0x0D {
                    lineBuffer.removeLast()
                }
                if !lineBuffer.isEmpty {
                    continuation.yield(lineBuffer)
                }
                continuation.finish()
            }
        }

        // Start bounded stderr drainer (always drains pipe so child cannot deadlock on full pipe).
        stderrQueueRef.async {
            defer { Darwin.close(stderrReadFD) }
            var readChunk = [UInt8](repeating: 0, count: 2048)
            while true {
                let bytesRead = Darwin.read(stderrReadFD, &readChunk, readChunk.count)
                if bytesRead < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if bytesRead == 0 { break }

                let chunk = Array(readChunk[0..<bytesRead])
                stateLock.withLock { s in
                    let remaining = stderrLimit - s.stderrBuffer.count
                    if remaining > 0 {
                        let copyCount = min(remaining, chunk.count)
                        s.stderrBuffer.append(contentsOf: chunk[0..<copyCount])
                        if copyCount < chunk.count {
                            s.stderrTruncated = true
                        }
                    } else {
                        s.stderrTruncated = true
                    }
                }
            }
        }

        // Background waitpid reaper guaranteeing zero zombie processes.
        reaperQueueRef.async {
            var rawStatus: Int32 = 0
            while true {
                let result = Darwin.waitpid(spawnedPID, &rawStatus, 0)
                if result == -1, errno == EINTR {
                    continue
                }
                break
            }

            let status: ExitStatus
            if (rawStatus & 0x7F) == 0 {
                // Normal exit (WIFEXITED)
                let exitCode = (rawStatus >> 8) & 0xFF
                status = ExitStatus(code: exitCode, signal: nil)
            } else {
                // Signaled (WIFSIGNALED)
                let sig = rawStatus & 0x7F
                status = ExitStatus(code: 128 + sig, signal: sig)
            }

            let waiters: [CheckedContinuation<ExitStatus?, Never>] = stateLock.withLock { s in
                s.exitStatus = status
                let pending = Array(s.exitWaiters.values)
                s.exitWaiters.removeAll()
                return pending
            }
            for waiter in waiters {
                waiter.resume(returning: status)
            }
        }
    }

    deinit {
        closeStdin()
        cleanupOwnedCWDIfNeeded()
    }

    var capturedStderr: String {
        state.withLock { s in
            String(decoding: s.stderrBuffer, as: UTF8.self)
        }
    }

    var isStderrTruncated: Bool {
        state.withLock { $0.stderrTruncated }
    }

    var currentExitStatus: ExitStatus? {
        state.withLock { $0.exitStatus }
    }

    var isRunning: Bool {
        currentExitStatus == nil
    }

    /// Writes a single UTF-8 line (appending `\n` if needed) to the child's stdin pipe.
    @discardableResult
    func writeLine(_ text: String) -> Bool {
        let payload = text.hasSuffix("\n") ? text : (text + "\n")
        guard let data = payload.data(using: .utf8) else { return false }
        return writeData(data)
    }

    /// Writes raw bytes to child stdin safely (ignoring SIGPIPE via `F_SETNOSIGPIPE`).
    @discardableResult
    func writeData(_ data: Data) -> Bool {
        let fd = state.withLock { $0.stdinFD }
        guard fd >= 0 else { return false }
        _ = Darwin.fcntl(fd, F_SETNOSIGPIPE, 1)
        return data.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return true }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if written == 0 { return false }
                totalWritten += written
            }
            return true
        }
    }

    /// Closes stdin (sends EOF to child). Idempotent.
    func closeStdin() {
        let fdToClose: Int32 = state.withLock { s in
            let current = s.stdinFD
            s.stdinFD = -1
            return current
        }
        if fdToClose >= 0 {
            Darwin.close(fdToClose)
        }
    }

    /// Awaits child termination (immediately returns if already reaped).
    func waitForExit() async -> ExitStatus {
        let waiterID = UUID()
        let result: ExitStatus? = await withCheckedContinuation { continuation in
            let immediate: ExitStatus? = state.withLock { s in
                if let status = s.exitStatus {
                    return status
                }
                s.exitWaiters[waiterID] = continuation
                return nil
            }
            if let immediate {
                continuation.resume(returning: immediate)
            }
        }
        return result ?? currentExitStatus ?? ExitStatus(code: -1, signal: nil)
    }

    /// Awaits child exit up to `timeout`; returns `nil` immediately when `timeout` expires
    /// or when the calling `Task` is cancelled, without blocking on child termination.
    func waitForExit(timeout: Duration) async -> ExitStatus? {
        await waitForExitInternal(timeout: timeout, honorTaskCancellation: true)
    }

    /// Non-cancellable timed exit wait used during Guardrail D teardown so cancelled caller
    /// tasks cannot collapse graceful shutdown windows into immediate `SIGKILL`.
    private func waitForExitUncancellable(timeout: Duration) async -> ExitStatus? {
        await waitForExitInternal(timeout: timeout, honorTaskCancellation: false)
    }

    private enum WaitRegistration {
        case alreadyExited(ExitStatus)
        case cancelledBeforeRegister
        case registered
    }

    private final class SendableWorkItem: @unchecked Sendable {
        private let workItem: DispatchWorkItem

        init(_ block: @escaping @Sendable () -> Void) {
            self.workItem = DispatchWorkItem(block: block)
        }

        func schedule(on queue: DispatchQueue, after interval: DispatchTimeInterval) {
            queue.asyncAfter(deadline: .now() + interval, execute: workItem)
        }

        func cancel() {
            workItem.cancel()
        }
    }

    private func waitForExitInternal(
        timeout: Duration,
        honorTaskCancellation: Bool
    ) async -> ExitStatus? {
        if let status = currentExitStatus { return status }
        if honorTaskCancellation, Task.isCancelled { return currentExitStatus }

        let waiterID = UUID()
        let stateLock = self.state
        let interval = Self.dispatchTimeInterval(from: timeout)
        let timerQueue = DispatchQueue.global(qos: .utility)

        let timer = SendableWorkItem {
            let cont: CheckedContinuation<ExitStatus?, Never>? = stateLock.withLock { s in
                s.exitWaiters.removeValue(forKey: waiterID)
            }
            cont?.resume(returning: nil)
        }

        let performWait: @Sendable () async -> ExitStatus? = {
            await withCheckedContinuation { continuation in
                let outcome: WaitRegistration = stateLock.withLock { s in
                    if let status = s.exitStatus {
                        s.cancelledWaiters.remove(waiterID)
                        return .alreadyExited(status)
                    }
                    if honorTaskCancellation && (Task.isCancelled || s.cancelledWaiters.remove(waiterID) != nil) {
                        return .cancelledBeforeRegister
                    }
                    s.exitWaiters[waiterID] = continuation
                    return .registered
                }

                switch outcome {
                case let .alreadyExited(status):
                    timer.cancel()
                    continuation.resume(returning: status)
                case .cancelledBeforeRegister:
                    timer.cancel()
                    continuation.resume(returning: nil)
                case .registered:
                    timer.schedule(on: timerQueue, after: interval)
                }
            }
        }

        let result: ExitStatus?
        if honorTaskCancellation {
            result = await withTaskCancellationHandler {
                await performWait()
            } onCancel: {
                timer.cancel()
                let cont: CheckedContinuation<ExitStatus?, Never>? = stateLock.withLock { s in
                    if let pending = s.exitWaiters.removeValue(forKey: waiterID) {
                        return pending
                    }
                    s.cancelledWaiters.insert(waiterID)
                    return nil
                }
                cont?.resume(returning: nil)
            }
        } else {
            result = await performWait()
        }

        timer.cancel()
        _ = stateLock.withLock { $0.cancelledWaiters.remove(waiterID) }
        return result
    }

    private static func dispatchTimeInterval(from duration: Duration) -> DispatchTimeInterval {
        let (seconds, attoseconds) = duration.components
        if seconds <= 0 && attoseconds <= 0 {
            return .nanoseconds(0)
        }
        let secNanos = seconds.multipliedReportingOverflow(by: 1_000_000_000)
        let fracNanos = attoseconds / 1_000_000_000
        if secNanos.overflow {
            return .nanoseconds(Int.max)
        }
        let total = secNanos.partialValue.addingReportingOverflow(fracNanos)
        if total.overflow || total.partialValue > Int64(Int.max) {
            return .nanoseconds(Int.max)
        }
        return .nanoseconds(max(0, Int(total.partialValue)))
    }

    private static func sleepUncancellable(for duration: Duration) async {
        let interval = dispatchTimeInterval(from: duration)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + interval) {
                continuation.resume()
            }
        }
    }

    /// Guardrail D deterministic process-tree teardown:
    /// optional `session/cancel` -> close stdin -> wait 400ms -> process-group `SIGTERM` ->
    /// grace wait -> process-group `SIGKILL` -> reap child (0 zombies) -> clean isolated cwd.
    /// All shutdown waits are decoupled from parent `Task` cancellation.
    func terminateGracefully(
        cancelLine: String? = nil,
        gracefulWait: Duration = ACPProcessRunner.gracefulShutdownWait,
        sigtermWait: Duration = ACPProcessRunner.sigtermGraceWait
    ) async {
        let shouldRun: Bool = state.withLock { s in
            if s.isTerminating { return false }
            s.isTerminating = true
            return true
        }
        if !shouldRun {
            _ = await waitForExitUncancellable(timeout: .seconds(1))
            cleanupOwnedCWDIfNeeded()
            return
        }

        if let cancelLine, !cancelLine.isEmpty, isRunning {
            _ = writeLine(cancelLine)
        }
        closeStdin()

        if await waitForExitUncancellable(timeout: gracefulWait) == nil {
            signalProcessGroup(SIGTERM)
            if await waitForExitUncancellable(timeout: sigtermWait) == nil {
                signalProcessGroup(SIGKILL)
                _ = await waitForExitUncancellable(timeout: .seconds(1))
            }
        }

        // Even if the direct child exited cleanly on stdin EOF, terminate any surviving
        // descendants still belonging to the child's isolated process group (`-pid`).
        if pid > 0, Darwin.kill(-pid, 0) == 0 {
            _ = Darwin.kill(-pid, SIGTERM)
            for _ in 0..<4 {
                if Darwin.kill(-pid, 0) != 0 { break }
                await Self.sleepUncancellable(for: .milliseconds(50))
            }
            if Darwin.kill(-pid, 0) == 0 {
                _ = Darwin.kill(-pid, SIGKILL)
            }
        }

        cleanupOwnedCWDIfNeeded()
    }

    private func signalProcessGroup(_ sig: Int32) {
        guard pid > 0 else { return }
        // Child is guaranteed to be its own process group leader (`POSIX_SPAWN_SETPGROUP`, pgid == pid).
        let pgResult = Darwin.kill(-pid, sig)
        if pgResult != 0, isRunning {
            _ = Darwin.kill(pid, sig)
        }
    }

    private func cleanupOwnedCWDIfNeeded() {
        guard ownsCWD else { return }
        let shouldClean: Bool = state.withLock { s in
            if s.didCleanCWD { return false }
            s.didCleanCWD = true
            return true
        }
        if shouldClean {
            ACPProcessRunner.removeIsolatedCWD(cwd)
        }
    }
}
