import Foundation

/// Runs a command-line tool and streams its output line by line.
final class ProcessRunner: @unchecked Sendable {
    let process = Process()
    private let lock = NSLock()
    private var terminated = false

    init(executable: URL, arguments: [String], environment: [String: String]? = nil) {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment ?? ToolEnvironment.make()
        process.standardInput = FileHandle.nullDevice
    }

    /// Runs synchronously (call from a background thread). `onLine` is called serially for
    /// every line printed on stdout (isError = false) or stderr (isError = true).
    func run(onLine: @escaping (_ line: String, _ isError: Bool) -> Void) throws -> Int32 {
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let serial = DispatchQueue(label: "ProcessRunner.lines")
        let group = DispatchGroup()

        lock.lock()
        if terminated { lock.unlock(); return -1 }
        do { try process.run() } catch { lock.unlock(); throw error }
        lock.unlock()

        for (pipe, isError) in [(outPipe, false), (errPipe, true)] {
            group.enter()
            let handle = pipe.fileHandleForReading
            let thread = Thread {
                var buffer = Data()
                var scanFrom = 0
                func emit(_ data: Data) {
                    guard !data.isEmpty else { return }
                    let line = String(decoding: data, as: UTF8.self)
                    serial.sync { onLine(line, isError) }
                }
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    var lineStart = 0
                    var i = scanFrom
                    let count = buffer.count
                    buffer.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                        while i < count {
                            let b = raw[i]
                            if b == 0x0A || b == 0x0D {
                                if i > lineStart {
                                    let d = Data(raw[lineStart..<i])
                                    emit(d)
                                }
                                lineStart = i + 1
                            }
                            i += 1
                        }
                    }
                    if lineStart > 0 { buffer.removeSubrange(0..<lineStart) }
                    buffer = Data(buffer) // re-base indices to 0
                    scanFrom = buffer.count
                }
                emit(buffer)
                group.leave()
            }
            thread.qualityOfService = .userInitiated
            thread.start()
        }

        group.wait()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Stops the tool and everything it started (it runs in its own process group).
    func terminate() {
        lock.lock()
        terminated = true
        let running = process.isRunning
        let pid = process.processIdentifier
        lock.unlock()
        guard running, pid > 0 else { return }
        let ownGroup = getpgid(pid) == pid
        if ownGroup { killpg(pid, SIGTERM) } else { kill(pid, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [process] in
            if process.isRunning {
                if ownGroup { killpg(pid, SIGKILL) } else { kill(pid, SIGKILL) }
            }
        }
    }

    /// Convenience: run and collect everything.
    static func capture(_ executable: URL, _ arguments: [String], environment: [String: String]? = nil) -> (code: Int32, out: String, err: String) {
        let runner = ProcessRunner(executable: executable, arguments: arguments, environment: environment)
        var out: [String] = []
        var err: [String] = []
        do {
            let code = try runner.run { line, isError in
                if isError { err.append(line) } else { out.append(line) }
            }
            return (code, out.joined(separator: "\n"), err.joined(separator: "\n"))
        } catch {
            return (-1, "", error.localizedDescription)
        }
    }
}
