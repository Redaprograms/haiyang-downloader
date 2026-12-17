import Foundation

struct JSRuntime: Equatable {
    let name: String   // "deno" or "node"
    let url: URL
}

/// The external command-line tools the app relies on.
struct ToolSet: Equatable {
    var ytdlp: URL?
    var ffmpeg: URL?
    var ffprobe: URL?
    var js: JSRuntime?

    var missing: [String] {
        var m: [String] = []
        if ytdlp == nil { m.append("yt-dlp") }
        if ffmpeg == nil { m.append("ffmpeg") }
        if ffprobe == nil { m.append("ffprobe") }
        if js == nil { m.append("deno") }
        return m
    }

    var isComplete: Bool { missing.isEmpty }

    /// True when yt-dlp is the app's own copy (which can update itself).
    var ytdlpIsManaged: Bool {
        guard let y = ytdlp else { return false }
        return y.deletingLastPathComponent().standardizedFileURL.path == AppPaths.bin.standardizedFileURL.path
    }
}

enum ToolLocator {
    static var searchDirs: [URL] {
        [AppPaths.bin, URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin")]
    }

    static func find(_ name: String, extraDirs: [URL] = []) -> URL? {
        for dir in searchDirs + extraDirs {
            let u = dir.appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: u.path) { return u }
        }
        return nil
    }

    static func locate() -> ToolSet {
        var t = ToolSet()
        t.ytdlp = find("yt-dlp")
        t.ffmpeg = find("ffmpeg")
        t.ffprobe = find("ffprobe")
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let deno = find("deno", extraDirs: [home.appendingPathComponent(".deno/bin")]) {
            t.js = JSRuntime(name: "deno", url: deno)
        } else {
            for node in nodeCandidates(home: home) where nodeMajorVersion(node) >= 22 {
                t.js = JSRuntime(name: "node", url: node)
                break
            }
        }
        return t
    }

    private static func nodeCandidates(home: URL) -> [URL] {
        var list: [URL] = ["/opt/homebrew/bin/node", "/usr/local/bin/node"].map { URL(fileURLWithPath: $0) }
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm.path) {
            for v in versions.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) {
                list.append(nvm.appendingPathComponent(v).appendingPathComponent("bin/node"))
            }
        }
        return list.filter { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func nodeMajorVersion(_ node: URL) -> Int {
        let r = ProcessRunner.capture(node, ["--version"])
        guard r.code == 0 else { return 0 }
        let v = r.out.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "v"))
        return Int(v.split(separator: ".").first ?? "") ?? 0
    }
}

// MARK: - Installing components

/// Downloads a URL to a temporary file, reporting progress. Blocking; call from a background thread.
final class BlockingDownloader: NSObject, URLSessionDownloadDelegate {
    private let progress: (Int64, Int64) -> Void
    private let done = DispatchSemaphore(value: 0)
    private var result: Result<URL, Error> = .failure(URLError(.unknown))
    private var finished = false
    private let lock = NSLock()

    init(progress: @escaping (Int64, Int64) -> Void) { self.progress = progress }

    func download(_ url: URL) throws -> URL {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 30
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session.downloadTask(with: url).resume()
        done.wait()
        session.finishTasksAndInvalidate()
        return try result.get()
    }

    private func finish(_ r: Result<URL, Error>) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        result = r
        done.signal()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(NSError(domain: "Download", code: http.statusCode,
                                    userInfo: [NSLocalizedDescriptionKey: "The server answered with error \(http.statusCode)."])))
            return
        }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("ytd-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            finish(.success(dest))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }
}

enum ToolInstaller {
    struct Item {
        let title: String
        let url: URL
        let zipMember: String?   // file to take out of a zip, nil = the download is the binary
        let destName: String
        let versionArg: String
    }

    static func items(for tools: ToolSet, reinstallAll: Bool) -> [Item] {
        #if arch(arm64)
        let ff = "arm64", deno = "aarch64"
        #else
        let ff = "amd64", deno = "x86_64"
        #endif
        var list: [Item] = []
        if reinstallAll || tools.ytdlp == nil {
            list.append(Item(title: "yt-dlp", url: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!,
                             zipMember: nil, destName: "yt-dlp", versionArg: "--version"))
        }
        if reinstallAll || tools.ffmpeg == nil {
            list.append(Item(title: "FFmpeg", url: URL(string: "https://ffmpeg.martin-riedl.de/redirect/latest/macos/\(ff)/release/ffmpeg.zip")!,
                             zipMember: "ffmpeg", destName: "ffmpeg", versionArg: "-version"))
        }
        if reinstallAll || tools.ffprobe == nil {
            list.append(Item(title: "FFprobe", url: URL(string: "https://ffmpeg.martin-riedl.de/redirect/latest/macos/\(ff)/release/ffprobe.zip")!,
                             zipMember: "ffprobe", destName: "ffprobe", versionArg: "-version"))
        }
        if tools.js == nil || (reinstallAll && tools.js?.name == "deno" && tools.js?.url.deletingLastPathComponent().path == AppPaths.bin.path) {
            list.append(Item(title: "Deno", url: URL(string: "https://github.com/denoland/deno/releases/latest/download/deno-\(deno)-apple-darwin.zip")!,
                             zipMember: "deno", destName: "deno", versionArg: "--version"))
        }
        return list
    }

    /// Installs the items into the app's bin folder. Blocking.
    static func install(_ items: [Item], status: @escaping (String, Double?) -> Void) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: AppPaths.bin, withIntermediateDirectories: true)
        for (index, item) in items.enumerated() {
            let prefix = items.count > 1 ? "(\(index + 1) of \(items.count)) " : ""
            status("\(prefix)Downloading \(item.title)…", 0)
            var lastReport = Date.distantPast
            let downloader = BlockingDownloader { written, total in
                guard Date().timeIntervalSince(lastReport) > 0.15 || written == total else { return }
                lastReport = Date()
                let frac: Double? = total > 0 ? Double(written) / Double(total) : nil
                let sizeText = total > 0 ? " \(Fmt.bytes(Double(written))) of \(Fmt.bytes(Double(total)))" : ""
                status("\(prefix)Downloading \(item.title)…\(sizeText)", frac)
            }
            let downloaded: URL
            do { downloaded = try downloader.download(item.url) } catch {
                throw NSError(domain: "Install", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "Couldn't download \(item.title): \(error.localizedDescription)"])
            }
            defer { try? fm.removeItem(at: downloaded) }
            status("\(prefix)Installing \(item.title)…", nil)

            var binary = downloaded
            var unzipDir: URL?
            if let member = item.zipMember {
                let dir = fm.temporaryDirectory.appendingPathComponent("ytd-unzip-\(UUID().uuidString)")
                unzipDir = dir
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let r = ProcessRunner.capture(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", downloaded.path, dir.path])
                guard r.code == 0 else {
                    throw NSError(domain: "Install", code: 2, userInfo: [NSLocalizedDescriptionKey: "Couldn't unpack \(item.title): \(r.err)"])
                }
                guard let found = findFile(named: member, in: dir) else {
                    throw NSError(domain: "Install", code: 3, userInfo: [NSLocalizedDescriptionKey: "\(item.title) download didn't contain \(member)."])
                }
                binary = found
            }
            defer { if let unzipDir { try? fm.removeItem(at: unzipDir) } }

            let staging = AppPaths.bin.appendingPathComponent(".\(item.destName).new")
            try? fm.removeItem(at: staging)
            try fm.copyItem(at: binary, to: staging)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staging.path)
            _ = ProcessRunner.capture(URL(fileURLWithPath: "/usr/bin/xattr"), ["-d", "com.apple.quarantine", staging.path])

            // Make sure it actually runs before replacing anything.
            let check = ProcessRunner.capture(staging, [item.versionArg])
            guard check.code == 0 else {
                try? fm.removeItem(at: staging)
                throw NSError(domain: "Install", code: 4, userInfo: [NSLocalizedDescriptionKey:
                    "\(item.title) was downloaded but doesn't run on this Mac (\(check.err.isEmpty ? "exit \(check.code)" : check.err))."])
            }
            let final = AppPaths.bin.appendingPathComponent(item.destName)
            if fm.fileExists(atPath: final.path) {
                _ = try fm.replaceItemAt(final, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: final)
            }
        }
        status("Done", 1)
    }

    private static func findFile(named name: String, in dir: URL) -> URL? {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return nil }
        for case let u as URL in e where u.lastPathComponent == name {
            if (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { return u }
        }
        return nil
    }
}
