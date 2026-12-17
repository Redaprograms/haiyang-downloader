import Foundation
import CoreMedia
import VideoToolbox

// MARK: - Shared yt-dlp options

enum YtDlp {
    static func baseArguments(_ tools: ToolSet, signIn: String? = nil) -> [String] {
        // --socket-timeout: a connection that stalls (VPN hiccup, Mac waking from sleep) fails after
        // 30 s and is retried, instead of leaving the app waiting forever.
        var a = ["--ignore-config", "--color", "never", "--no-playlist", "--socket-timeout", "30"]
        // The user's own sign-in from their browser; used only after the website asked for it.
        if let signIn { a += ["--cookies-from-browser", signIn] }
        if let js = tools.js { a += ["--js-runtimes", "\(js.name):\(js.url.path)"] }
        if let ff = tools.ffmpeg { a += ["--ffmpeg-location", ff.deletingLastPathComponent().path] }
        return a
    }

    /// Format choice for MP4: the chosen resolution (or best), highest frame rate, SDR,
    /// preferring H.264 when it exists at that size (no conversion needed), then the
    /// best-quality AAC audio (yt-dlp's default ordering prefers the original language).
    /// Note: "lang" must not come first here, or the 360p combined file (the only video
    /// format with a language tag) would win over the real high-resolution streams.
    static func videoFormatArguments(height: Int?) -> [String] {
        let res = height.map { "res:\($0)" } ?? "res"
        return [
            "-f", "bv*+ba[acodec^=mp4a]/bv*+ba/b",
            "-S", "\(res),fps,hdr:sdr,+vcodec:avc,proto",
            "--merge-output-format", "mp4",
        ]
    }

    /// Format choice for MP3: best stereo audio in the original language.
    /// TikTok also lists the post's background "sound" as a separate audio track, which is not
    /// what you hear in the video, so there the sound is taken from the video itself.
    static func audioFormatArguments(extractor: String?) -> [String] {
        if extractor == "TikTok" { return ["-f", "b[acodec!=none]/ba/b"] }
        return [
            "-f", "ba[acodec~='^(opus|mp4a|aac|vorbis|mp3|flac|alac)'][audio_channels<=?2]/ba[acodec~='^(opus|mp4a|aac|vorbis|mp3|flac|alac)']/ba/b",
            "-S", "lang",
        ]
    }
}

// MARK: - Reading a video's details before downloading

struct QualityOption: Hashable, Identifiable {
    let height: Int
    let fps: Int
    var id: Int { height }

    var label: String {
        var s = "\(height)p"
        if fps > 30 { s += "\(fps)" }
        switch height {
        case 4320...: s += "  (8K)"
        case 2160..<4320: s += "  (4K)"
        case 1440..<2160: s += "  (2K)"
        case 1080..<1440: s += "  (Full HD)"
        case 720..<1080: s += "  (HD)"
        default: break
        }
        return s
    }
}

struct VideoInfo {
    let url: String
    let title: String
    let channel: String?
    let duration: Double?
    let thumbnail: URL?
    let qualities: [QualityOption]   // highest first
    let infoJSON: URL
    let fetchedAt: Date
    let usedSignIn: Bool
    let site: String            // "YouTube", "Bilibili", …
    let extractor: String?      // yt-dlp's name for the site
    var audioOnly: Bool { qualities.isEmpty }   // e.g. SoundCloud: only MP3 makes sense

    /// Reads the video's details. Tries without signing in first; only if the website asks for a
    /// signed-in viewer (bot check, age restriction, login wall) does it use the browser sign-in, if one is chosen.
    /// Dropped connections (common on VPNs) are retried automatically.
    static func fetch(url: String, tools: ToolSet, signIn: String?) -> Result<VideoInfo, AppError> {
        guard let ytdlp = tools.ytdlp else { return .failure(AppError("The downloader is missing.")) }
        let dir = AppPaths.jobs.deletingLastPathComponent().appendingPathComponent("info", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let site = Site.name(url)

        func attempt(_ cookies: String?) -> (code: Int32, out: String, err: String) {
            var r = ProcessRunner.capture(ytdlp, YtDlp.baseArguments(tools, signIn: cookies) + ["-J", "--", url])
            var tries = 1
            while r.code != 0, tries < 5, ErrorText.isNetwork(ErrorText.errorLines(r.err)) {
                Thread.sleep(forTimeInterval: Double(tries) * 1.5)
                r = ProcessRunner.capture(ytdlp, YtDlp.baseArguments(tools, signIn: cookies) + ["-J", "--", url])
                tries += 1
            }
            return r
        }

        var usedSignIn = false
        var r = attempt(nil)
        if r.code != 0, let signIn, ErrorText.needsSignIn(ErrorText.errorLines(r.err)) {
            usedSignIn = true
            r = attempt(signIn)
        }
        guard r.code == 0, var data = r.out.data(using: .utf8),
              var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(AppError(ErrorText.friendly(r.err.isEmpty ? "Couldn't read this link." : r.err,
                                                        site: site, signIn: signIn, triedSignIn: usedSignIn)))
        }
        if (obj["_type"] as? String) == "playlist" {
            // A post holding exactly one video (common on X and Instagram) is fine: use that video.
            let entries = (obj["entries"] as? [[String: Any]]) ?? []
            guard entries.count == 1, let entry = entries.first,
                  let entryData = try? JSONSerialization.data(withJSONObject: entry) else {
                return .failure(AppError(entries.isEmpty
                    ? "There's no video on this page."
                    : "This link has several videos (a playlist, channel or post with \(entries.count) videos). Please paste the link of a single video."))
            }
            obj = entry
            data = entryData
        }
        let hasMedia = !((obj["formats"] as? [Any]) ?? []).isEmpty || obj["url"] != nil
        if !hasMedia {
            return .failure(AppError("This post has no video or audio to download (it may be photos only)."))
        }
        if (obj["is_live"] as? Bool) == true {
            return .failure(AppError("This is a live stream that's still going on. You can download it after it ends."))
        }

        // Collect the resolutions this video really offers.
        var best: [Int: Int] = [:]  // height -> fps
        for f in (obj["formats"] as? [[String: Any]]) ?? [] {
            let vcodec = (f["vcodec"] as? String) ?? "none"
            guard vcodec != "none", (f["ext"] as? String) != "mhtml" else { continue }
            let w = (f["width"] as? NSNumber)?.intValue
            let h = (f["height"] as? NSNumber)?.intValue
            let size: Int?
            if let w, let h { size = min(w, h) } else { size = h }
            guard let size, size > 0 else { continue }
            let fps = Int(((f["fps"] as? NSNumber)?.doubleValue ?? 0).rounded())
            best[size] = max(best[size] ?? 0, fps)
        }
        let qualities = best.keys.sorted(by: >).map { QualityOption(height: $0, fps: best[$0] ?? 0) }

        let file = dir.appendingPathComponent("\(UUID().uuidString).json")
        do { try data.write(to: file) } catch {
            return .failure(AppError("Couldn't save temporary data: \(error.localizedDescription)"))
        }
        // Some sites (e.g. Bilibili) give thumbnails as http://, which macOS blocks; ask for https.
        let thumbText = (obj["thumbnail"] as? String).map { $0.hasPrefix("http://") ? "https://" + $0.dropFirst(7) : $0 }
        let thumb = thumbText.flatMap { URL(string: $0) }
        let channel = (obj["channel"] as? String) ?? (obj["uploader"] as? String)
        return .success(VideoInfo(url: url,
                                  title: (obj["title"] as? String) ?? "Untitled video",
                                  channel: channel,
                                  duration: (obj["duration"] as? NSNumber)?.doubleValue,
                                  thumbnail: thumb,
                                  qualities: qualities,
                                  infoJSON: file,
                                  fetchedAt: Date(),
                                  usedSignIn: usedSignIn,
                                  site: site,
                                  extractor: obj["extractor_key"] as? String))
    }
}

struct AppError: Error, LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

// MARK: - Turning tool errors into plain language

enum ErrorText {
    /// Only the tool's ERROR lines (warnings often mention sign-in options even when nothing is wrong).
    static func errorLines(_ raw: String) -> String {
        let lines = raw.split(separator: "\n").filter { $0.hasPrefix("ERROR:") }
        return lines.isEmpty ? raw : lines.joined(separator: "\n")
    }

    /// The website wants a signed-in viewer: YouTube's bot check (common on VPNs) or age check,
    /// Bilibili's "412" block, login walls on Instagram, X, Vimeo and others.
    static func needsSignIn(_ raw: String) -> Bool {
        let l = raw.lowercased()
        return l.contains("not a bot") || l.contains("sign in to confirm") || l.contains("confirm your age")
            || l.contains("age-restricted") || l.contains("inappropriate for some users")
            || l.contains("--cookies") || l.contains("login required") || l.contains("logged-in") || l.contains("logged in")
            || l.contains("log in to") || l.contains("requires authentication") || l.contains("http error 412")
            || l.contains("only available for registered users")
    }

    /// A dropped or refused connection (the VPN's typical failure), worth trying again.
    static func isNetwork(_ raw: String) -> Bool {
        let l = raw.lowercased()
        return ["ssl", "eof occurred", "curl: (35)", "curl: (28)", "curl: (7)", "curl: (52)", "curl: (55)", "curl: (56)",
                "timed out", "connection reset", "connection refused", "connection aborted", "remote end closed",
                "network is unreachable", "nodename nor servname", "name resolution", "urlopen error", "broken pipe"]
            .contains { l.contains($0) }
    }

    /// `raw` may be a single error line or everything the tool printed on stderr.
    static func friendly(_ rawText: String, site: String = "YouTube", signIn: String? = nil, triedSignIn: Bool = false) -> String {
        let all = rawText.lowercased()
        let raw = rawText.split(separator: "\n").last { $0.hasPrefix("ERROR:") }.map(String.init)
            ?? rawText.split(separator: "\n").last.map(String.init) ?? rawText
        let l = raw.lowercased()
        let browser = Browser.name(signIn)

        // Problems reading the browser's sign-in.
        if triedSignIn || all.contains("cookies-from-browser") && all.contains("error") {
            if all.contains("operation not permitted") && (signIn == "safari" || all.contains("safari")) {
                return "To use Safari's sign-in, allow YT Downloader in System Settings › Privacy & Security › Full Disk Access (or pick another browser at the bottom of the window), then click Try Again."
            }
            if all.contains("keychain") || all.contains("decrypt") || all.contains("safe storage") {
                return "macOS didn't let the app read \(browser)'s sign-in. Click Try Again and choose “Always Allow” when macOS asks."
            }
            if all.contains("could not find") && all.contains("cookies") {
                return "\(browser) has no profile on this Mac. Pick another browser under “Browser sign-in” at the bottom of the window."
            }
        }
        if needsSignIn(l) {
            let age = l.contains("confirm your age") || l.contains("age-restricted") || l.contains("inappropriate")
            if signIn == nil {
                if age { return "This video is age-restricted. Choose a browser under “Browser sign-in” at the bottom of the window (you must be signed in to \(site) there), then click Try Again." }
                if l.contains("not a bot") || l.contains("sign in to confirm") {
                    return "\(site) wants to confirm you're not a bot (common when using a VPN). Choose a browser under “Browser sign-in” at the bottom of the window, then click Try Again."
                }
                if l.contains("http error 412") {
                    return "\(site) blocked the request (it often does this on VPNs). Choose a browser under “Browser sign-in” at the bottom of the window (open \(site) in that browser once, ideally signed in), then click Try Again."
                }
                return "\(site) only shows this to signed-in viewers. Choose a browser under “Browser sign-in” at the bottom of the window (you must be signed in to \(site) there), then click Try Again."
            }
            return "\(site) still wants a signed-in viewer. Open \(site) in \(browser), make sure you're signed in to your account, then click Try Again."
        }
        if l.contains("private video") || l.contains("this video is private") || l.contains("private account") { return "This video is private." }
        if l.contains("members-only") || l.contains("join this channel") { return "This video is only for channel members." }
        if l.contains("live event will begin") || l.contains("premieres in") || l.contains("premiere will begin") {
            return "This video hasn't started yet (it's an upcoming premiere or live stream)."
        }
        if l.contains("requested format is not available") { return "\(site) didn't offer a downloadable version of this video." }
        if l.contains("no video formats found") || l.contains("no video in this") || l.contains("no video could be found") || l.contains("there's no video") {
            return "This post has no video or audio to download (it may be photos only)."
        }
        if l.contains("unsupported url") || l.contains("is not a valid url") {
            return "This link isn't a video page, or this website isn't supported. Open the video itself, copy its link, and paste it here."
        }
        if l.contains("drm") { return "This video is copy-protected (DRM) by \(site), so it can't be downloaded." }
        if l.contains("video unavailable") || l.contains("is unavailable") || l.contains("is not available") || l.contains("has been removed")
            || l.contains("http error 404") || l.contains("not found") {
            return "This video is unavailable (it was removed, the link is wrong, or it isn't available in your country)."
        }
        if l.contains("geo") && l.contains("restrict") || l.contains("not available in your country") {
            return "\(site) doesn't allow this video in your country (or your VPN's country). Try another VPN location."
        }
        if l.contains("no space left") { return "Your disk is full." }
        if l.contains("http error 403") { return "\(site) refused the download (error 403). Please try again in a minute." }
        if l.contains("http error 429") || l.contains("too many requests") || l.contains("rate-limit") || l.contains("rate limit") {
            return "\(site) says there were too many requests. Wait a few minutes and click Try Again."
        }
        if isNetwork(l) || l.contains("unable to download") || l.contains("connection") {
            return "Couldn't connect to \(site): the internet or VPN connection kept dropping. Click Try Again, or switch VPN server if it keeps happening."
        }
        // Fallback: the tool's own message without its prefixes.
        var s = raw
        if s.hasPrefix("ERROR:") { s = String(s.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") { s = String(s[s.index(after: close)...]).trimmingCharacters(in: .whitespaces) }
        // Drop a leading "VIDEOID: " that yt-dlp puts before most messages.
        if let r = s.range(of: #"^[A-Za-z0-9_-]{6,}: "#, options: .regularExpression) { s.removeSubrange(r) }
        return s.isEmpty ? "The download failed." : s
    }

    static func isRetryable(_ raw: String) -> Bool {
        let l = raw.lowercased()
        if needsSignIn(l) || l.contains("private") || l.contains("unavailable") || l.contains("drm") { return false }
        if isNetwork(l) { return true }
        return ["http error 403", "http error 5", "fragment", "incomplete", "unable to download video data",
                "giving up", "did not get any data", "unable to download webpage", "unable to download json"]
            .contains { l.contains($0) }
    }
}

// MARK: - One download, start to finish

final class JobEngine: @unchecked Sendable {
    struct Config {
        var url: String
        var infoJSON: URL?
        var infoFetchedAt: Date?
        var kind: MediaKind
        var height: Int?        // video: chosen resolution, nil = best
        var audioKbps: Int      // mp3 bitrate
        var destinationDir: URL
        var tools: ToolSet
        var signIn: String? = nil      // browser whose sign-in may be used
        var useSignIn = false          // true when reading the details already needed it
        var site = "YouTube"           // for messages
        var extractor: String? = nil   // yt-dlp's name for the site
    }

    enum Event {
        case progress(phase: String, fraction: Double?, status: String?)
        case done(URL, note: String?)
        case failed(String)
        case cancelled
    }

    private enum StepResult { case success(URL), failure(message: String, retryable: Bool, needsSignIn: Bool) }

    private final class ParseState {
        var expected: [String: Double] = [:]
        var totals: [String: Double] = [:]
        var done: [String: Double] = [:]
        var files: [URL] = []
        var lastError: String?
        var lastStderr: String?
        var lastEmit = Date.distantPast
        var lastPhase = ""
        var postprocessing = false
        var cookieNotes: [String] = []   // once true, late download-progress lines are ignored
    }

    private let config: Config
    private let handler: (Event) -> Void
    private let lock = NSLock()
    private var cancelledFlag = false
    private var runner: ProcessRunner?
    private var logLines: [String] = []
    private var lastRaw = ""        // the tool's last error, untranslated

    init(config: Config, handler: @escaping (Event) -> Void) {
        self.config = config
        self.handler = handler
    }

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelledFlag }

    func start() {
        let t = Thread { [self] in self.work() }
        t.qualityOfService = .userInitiated
        t.start()
    }

    func cancel() {
        lock.lock()
        cancelledFlag = true
        let r = runner
        lock.unlock()
        r?.terminate()
    }

    func logText() -> String { lock.lock(); defer { lock.unlock() }; return logLines.joined(separator: "\n") }

    private func appendLog(_ s: String) {
        lock.lock()
        logLines.append(s)
        if logLines.count > 500 { logLines.removeFirst(logLines.count - 500) }
        lock.unlock()
    }

    private func send(_ e: Event) { DispatchQueue.main.async { self.handler(e) } }

    private func setRunner(_ r: ProcessRunner?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if cancelledFlag && r != nil { return false }
        runner = r
        return true
    }

    // MARK: Main flow

    private func work() {
        let jobDir = AppPaths.jobs.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let event = perform(jobDir: jobDir)
        // Remove temporary files before reporting, so nothing is left behind.
        try? FileManager.default.removeItem(at: jobDir)
        send(event)
    }

    private func perform(jobDir: URL) -> Event {
        let fm = FileManager.default
        do { try fm.createDirectory(at: jobDir, withIntermediateDirectories: true) } catch {
            return .failed("Couldn't create a temporary folder: \(error.localizedDescription)")
        }

        var produced: URL?
        var failure = "The download failed."
        // Reuse the details read a moment ago (saves a trip to the website); they expire after a few hours.
        var useInfo = config.infoJSON != nil && Date().timeIntervalSince(config.infoFetchedAt ?? .distantPast) < 2 * 3600
        var useSignIn = config.useSignIn && config.signIn != nil
        for attempt in 1...5 {
            if isCancelled { break }
            if attempt > 1 {
                send(.progress(phase: useSignIn ? "Retrying with your browser sign-in…" : "Connection dropped, retrying…", fraction: nil, status: nil))
                clear(jobDir)
                Thread.sleep(forTimeInterval: Double(attempt))
                if isCancelled { break }
            }
            let result = runYtDlp(jobDir: jobDir, useInfoJSON: useInfo, useSignIn: useSignIn)
            if case .success(let url) = result {
                produced = url
                break
            }
            guard case .failure(let message, let retryable, let needsSignIn) = result else { break }
            failure = message
            if needsSignIn && !useSignIn && config.signIn != nil {
                useSignIn = true      // the website asked: try again with the user's sign-in
                useInfo = false
            } else if useInfo {
                useInfo = false       // saved details may have expired: read them fresh
            } else if !retryable || attempt >= 4 && !ErrorText.isNetwork(lastRaw) {
                break
            }
        }
        if isCancelled { return .cancelled }
        guard var file = produced else { return .failed(failure) }

        var note: String?
        do {
            if config.kind == .video {
                let r = try finalizeVideo(file, jobDir: jobDir)
                file = r.0
                note = r.1
            }
            if isCancelled { return .cancelled }
            send(.progress(phase: "Saving…", fraction: nil, status: nil))
            let dest = try moveToDestination(file)
            return .done(dest, note: note)
        } catch {
            return isCancelled ? .cancelled : .failed(error.localizedDescription)
        }
    }

    private func clear(_ dir: URL) {
        let fm = FileManager.default
        for item in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: item)
        }
    }

    // MARK: yt-dlp

    private func ytdlpArguments(jobDir: URL, useInfoJSON: Bool, useSignIn: Bool) -> [String] {
        var a = YtDlp.baseArguments(config.tools, signIn: useSignIn ? config.signIn : nil)
        a += ["--no-simulate", "--quiet", "--progress", "--newline", "-N", "4",
              "--retries", "10", "--fragment-retries", "10",
              "-P", jobDir.path, "-o", "%(title).200B.%(ext)s",
              "--print", "video:@@FMTS@@%(requested_formats.:.{format_id,filesize,filesize_approx,vcodec})j",
              "--print", "after_move:@@FILE@@%(filepath)s",
              "--progress-template", "download:@@DL@@%(progress.status)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.eta)s|%(info.format_id)s|%(info.vcodec)s",
              "--progress-template", "postprocess:@@PP@@%(progress.status)s|%(progress.postprocessor)s",
              "--embed-metadata"]
        switch config.kind {
        case .video:
            a += YtDlp.videoFormatArguments(height: config.height)
            a += ["--embed-chapters"]
        case .audio:
            a += YtDlp.audioFormatArguments(extractor: config.extractor)
            a += ["-x", "--audio-format", "mp3", "--audio-quality", "\(config.audioKbps)K",
                  "--postprocessor-args", "ExtractAudio:-ac 2",
                  "--embed-thumbnail"]
        }
        if useInfoJSON, let info = config.infoJSON {
            a += ["--load-info-json", info.path]
        } else {
            a += ["--", config.url]
        }
        return a
    }

    private func runYtDlp(jobDir: URL, useInfoJSON: Bool, useSignIn: Bool) -> StepResult {
        guard let ytdlp = config.tools.ytdlp else { return .failure(message: "The downloader is missing.", retryable: false, needsSignIn: false) }
        let args = ytdlpArguments(jobDir: jobDir, useInfoJSON: useInfoJSON, useSignIn: useSignIn)
        appendLog("$ yt-dlp " + args.joined(separator: " "))
        let runner = ProcessRunner(executable: ytdlp, arguments: args)
        guard setRunner(runner) else { return .failure(message: "Cancelled", retryable: false, needsSignIn: false) }
        defer { _ = setRunner(nil) }

        let st = ParseState()
        send(.progress(phase: "Starting…", fraction: nil, status: nil))
        let code: Int32
        do {
            code = try runner.run { [self] line, isError in handleLine(line, isError: isError, st: st) }
        } catch {
            return .failure(message: "Couldn't start the downloader: \(error.localizedDescription)", retryable: false, needsSignIn: false)
        }
        if isCancelled { return .failure(message: "Cancelled", retryable: false, needsSignIn: false) }
        if code == 0 {
            if let f = st.files.last, FileManager.default.fileExists(atPath: f.path) { return .success(f) }
            if let f = findMediaFile(in: jobDir) { return .success(f) }
            return .failure(message: "The download finished, but no file was produced.", retryable: false, needsSignIn: false)
        }
        let raw = st.lastError ?? st.lastStderr ?? "The downloader stopped unexpectedly (code \(code))."
        let context = st.cookieNotes.joined(separator: "\n") + "\n" + raw
        lastRaw = raw
        return .failure(message: ErrorText.friendly(context, site: config.site, signIn: useSignIn ? config.signIn : nil, triedSignIn: useSignIn),
                        retryable: ErrorText.isRetryable(raw), needsSignIn: ErrorText.needsSignIn(raw))
    }

    private func handleLine(_ line: String, isError: Bool, st: ParseState) {
        if line.hasPrefix("@@DL@@") { handleProgress(String(line.dropFirst(6)), st: st); return }
        appendLog(line)
        if line.hasPrefix("@@FMTS@@") {
            handleFormats(String(line.dropFirst(8)), st: st)
        } else if line.hasPrefix("@@FILE@@") {
            st.files.append(URL(fileURLWithPath: String(line.dropFirst(8))))
        } else if line.hasPrefix("@@PP@@") {
            let parts = line.dropFirst(6).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            if parts.count >= 2, parts[0] == "started" {
                st.postprocessing = true
                let phase: String
                switch parts[1] {
                case "Merger": phase = "Joining video and audio…"
                case "ExtractAudio": phase = "Converting to MP3…"
                case "EmbedThumbnail": phase = "Adding cover art…"
                case "Metadata", "FFmpegMetadata": phase = "Adding title and details…"
                case "MoveFiles", "MoveFilesAfterDownload": return
                default: phase = "Processing…"
                }
                st.lastPhase = phase
                send(.progress(phase: phase, fraction: nil, status: nil))
            }
        } else if line.hasPrefix("ERROR:") {
            st.lastError = line
            if line.lowercased().contains("cookie") { st.cookieNotes.append(line) }
        } else if isError && line.hasPrefix("WARNING:") {
            let l = line.lowercased()
            if l.contains("cookie") || l.contains("keychain") || l.contains("decrypt") { st.cookieNotes.append(line) }
        } else if isError {
            st.lastStderr = line
        }
    }

    private func handleFormats(_ json: String, st: ParseState) {
        guard let data = json.data(using: .utf8),
              let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
        for f in arr {
            guard let id = f["format_id"] as? String else { continue }
            let size = (f["filesize"] as? NSNumber)?.doubleValue ?? (f["filesize_approx"] as? NSNumber)?.doubleValue
            if let size, size > 0 { st.expected[id] = size }
        }
    }

    private func handleProgress(_ s: String, st: ParseState) {
        let f = s.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        // Progress and status lines arrive on different pipes, so a last progress line can show up
        // after processing has begun; don't let it flip the status back to "Downloading".
        guard f.count >= 8, !st.postprocessing else { return }
        let status = f[0]
        let id = f[6]
        let downloaded = Double(f[1]) ?? 0
        let total = Double(f[2]) ?? Double(f[3]) ?? st.expected[id]
        if let total, total > 0 { st.totals[id] = total }
        st.done[id] = (status == "finished") ? (st.totals[id] ?? downloaded) : downloaded

        let now = Date()
        let isVideoPart = f[7] != "none" && !f[7].isEmpty && f[7] != "NA"
        let phase: String
        if config.kind == .audio { phase = "Downloading audio…" }
        else if st.expected.count > 1 { phase = isVideoPart ? "Downloading video…" : "Downloading audio…" }
        else { phase = "Downloading…" }
        guard status == "finished" || phase != st.lastPhase || now.timeIntervalSince(st.lastEmit) > 0.2 else { return }
        st.lastEmit = now
        st.lastPhase = phase

        var sumDone = 0.0, sumTotal = 0.0, known = true
        for key in Set(st.expected.keys).union(st.totals.keys).union(st.done.keys) {
            guard let t = st.totals[key] ?? st.expected[key], t > 0 else { known = false; continue }
            sumTotal += t
            sumDone += min(st.done[key] ?? 0, t)
        }
        let fraction: Double? = (known && sumTotal > 0) ? min(1, sumDone / sumTotal) : nil

        var parts: [String] = []
        if let fraction { parts.append("\(Int(fraction * 100))%") }
        if sumTotal > 0 { parts.append("\(Fmt.bytes(sumDone)) of \(Fmt.bytes(sumTotal))") }
        if let speed = Double(f[4]), speed > 0 { parts.append("\(Fmt.bytes(speed))/s") }
        if let eta = Double(f[5]), eta > 0, status != "finished" { parts.append("\(Fmt.duration(eta)) left") }
        send(.progress(phase: phase, fraction: fraction, status: parts.joined(separator: " · ")))
    }

    private func findMediaFile(in dir: URL) -> URL? {
        let exts: Set<String> = ["mp4", "mkv", "webm", "mov", "mp3", "m4a", "opus", "ogg"]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files
            .filter { exts.contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.contains(".part") }
            .max { a, b in
                ((try? a.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) < ((try? b.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
    }

    // MARK: Making sure the MP4 plays everywhere

    struct ProbeInfo {
        var videoCodec: String?
        var videoTag: String?
        var pixFmt: String?
        var videoBitrate: Double?
        var audioCodecs: [String] = []
        var audioChannels = 0
        var duration: Double?
        var formatBitrate: Double?
        var size: Double = 0
    }

    static let hardwareAV1: Bool = VTIsHardwareDecodeSupported(CMVideoCodecType(0x6176_3031)) // 'av01'

    private func probe(_ file: URL) -> ProbeInfo? {
        guard let ffprobe = config.tools.ffprobe else { return nil }
        let r = ProcessRunner.capture(ffprobe, ["-v", "error", "-show_entries",
            "stream=codec_type,codec_name,codec_tag_string,pix_fmt,bit_rate,channels:stream_disposition=attached_pic:format=duration,bit_rate",
            "-of", "json", file.path])
        guard r.code == 0, let data = r.out.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var p = ProbeInfo()
        for s in (obj["streams"] as? [[String: Any]]) ?? [] {
            let type = s["codec_type"] as? String
            let codec = (s["codec_name"] as? String) ?? ""
            let attached = ((s["disposition"] as? [String: Any])?["attached_pic"] as? NSNumber)?.intValue == 1
            if type == "video", !attached, p.videoCodec == nil {
                p.videoCodec = codec
                p.videoTag = s["codec_tag_string"] as? String
                p.pixFmt = s["pix_fmt"] as? String
                p.videoBitrate = (s["bit_rate"] as? String).flatMap(Double.init)
            } else if type == "audio" {
                p.audioCodecs.append(codec)
                p.audioChannels = max(p.audioChannels, (s["channels"] as? NSNumber)?.intValue ?? 0)
            }
        }
        let fmt = obj["format"] as? [String: Any]
        p.duration = (fmt?["duration"] as? String).flatMap(Double.init)
        p.formatBitrate = (fmt?["bit_rate"] as? String).flatMap(Double.init)
        p.size = Double((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return p
    }

    /// YouTube (and some other sites) serve 1440p/4K/8K only as VP9 or AV1, which QuickTime, iPhone and iMovie can't open.
    /// Such videos are re-encoded to HEVC (same resolution and frame rate, generous bitrate).
    /// Returns the final file and an optional note for the user.
    private func finalizeVideo(_ file: URL, jobDir: URL) throws -> (URL, String?) {
        guard let ffmpeg = config.tools.ffmpeg else { return (file, nil) }
        send(.progress(phase: "Checking the video…", fraction: nil, status: nil))
        guard let info = probe(file), let vcodec = info.videoCodec else { return (file, nil) }

        let videoOK = vcodec == "h264" || vcodec == "hevc" || (vcodec == "av1" && Self.hardwareAV1)
        let audioOK = info.audioCodecs.allSatisfy { ["aac", "mp3", "alac", "ac3", "eac3"].contains($0) }
        let isMP4 = file.pathExtension.lowercased() == "mp4"
        // HEVC must be tagged "hvc1" for QuickTime and iPhone to play it (TikTok and Bilibili often use "hev1").
        let tagOK = vcodec != "hevc" || info.videoTag == "hvc1"
        if videoOK && audioOK && isMP4 && tagOK { return (file, nil) }

        let duration = info.duration ?? 0
        var source = info.videoBitrate ?? 0
        if source <= 0, let fb = info.formatBitrate { source = fb - 300_000 }
        if source <= 0, duration > 0 { source = info.size * 8 / duration }
        let factor = vcodec == "av1" ? 1.6 : 1.35
        let hevcRate = Int(min(max(source * factor, 2_500_000), 250_000_000))
        let tenBit = (info.pixFmt ?? "").contains("10")

        var audioArgs = ["-c:a", "copy"]
        if !audioOK { audioArgs = ["-c:a", "aac", "-b:a", info.audioChannels > 2 ? "384k" : "256k"] }

        var plans: [(name: String, args: [String])] = []
        if videoOK {
            plans.append(("copy", ["-c:v", "copy"] + (vcodec == "hevc" ? ["-tag:v", "hvc1"] : [])))
        } else {
            plans.append(("hevc", ["-c:v", "hevc_videotoolbox", "-b:v", "\(hevcRate)", "-tag:v", "hvc1", "-allow_sw", "1"]
                          + (tenBit ? ["-profile:v", "main10", "-pix_fmt", "p010le"] : ["-profile:v", "main", "-pix_fmt", "yuv420p"])))
            plans.append(("h264", ["-c:v", "h264_videotoolbox", "-b:v", "\(Int(Double(hevcRate) * 1.3))", "-profile:v", "high",
                                   "-pix_fmt", "yuv420p", "-allow_sw", "1"]))
            plans.append(("x264", ["-c:v", "libx264", "-crf", "17", "-preset", "medium", "-pix_fmt", "yuv420p"]))
        }

        let out = jobDir.appendingPathComponent("converted-\(UUID().uuidString).mp4")
        let label = videoOK ? "Finishing the MP4…" : "Converting so it plays on Mac & iPhone…"
        var lastError = ""
        for plan in plans {
            if isCancelled { throw AppError("Cancelled") }
            try? FileManager.default.removeItem(at: out)
            let args = ["-hide_banner", "-nostdin", "-y", "-i", file.path,
                        "-map", "0:v:0", "-map", "0:a?", "-map_metadata", "0", "-map_chapters", "0"]
                + plan.args + audioArgs
                + ["-movflags", "+faststart", "-progress", "pipe:1", "-nostats", "-loglevel", "error", "-f", "mp4", out.path]
            appendLog("$ ffmpeg " + args.joined(separator: " "))
            let (code, err) = runFFmpeg(ffmpeg, args: args, duration: duration, phase: label)
            if isCancelled { throw AppError("Cancelled") }
            if code == 0, let check = probe(out), check.videoCodec != nil,
               duration <= 0 || abs((check.duration ?? 0) - duration) <= max(2.0, duration * 0.02) {
                let final = file.deletingPathExtension().appendingPathExtension("mp4")
                try? FileManager.default.removeItem(at: file)
                try? FileManager.default.removeItem(at: final)
                try FileManager.default.moveItem(at: out, to: final)
                return (final, nil)
            }
            lastError = err
            appendLog("Conversion with \(plan.name) failed: \(err)")
        }
        try? FileManager.default.removeItem(at: out)
        appendLog("All conversions failed: \(lastError)")
        return (file, "Saved in \(config.site)'s original format (\(vcodec.uppercased())); it plays in VLC or IINA but may not open in QuickTime.")
    }

    private func runFFmpeg(_ ffmpeg: URL, args: [String], duration: Double, phase: String) -> (Int32, String) {
        let runner = ProcessRunner(executable: ffmpeg, arguments: args)
        guard setRunner(runner) else { return (-1, "Cancelled") }
        defer { _ = setRunner(nil) }
        var errors: [String] = []
        var lastEmit = Date.distantPast
        let started = Date()
        send(.progress(phase: phase, fraction: duration > 0 ? 0 : nil, status: nil))
        let code = (try? runner.run { [self] line, isError in
            if isError { errors.append(line); if errors.count > 20 { errors.removeFirst() }; return }
            guard duration > 0, line.hasPrefix("out_time_us=") || line.hasPrefix("out_time_ms=") else { return }
            guard let us = Double(line.split(separator: "=").last ?? ""), us > 0 else { return }
            let frac = min(1, us / 1_000_000 / duration)
            let now = Date()
            guard now.timeIntervalSince(lastEmit) > 0.25 else { return }
            lastEmit = now
            let elapsed = now.timeIntervalSince(started)
            var status = "\(Int(frac * 100))%"
            if frac > 0.02 { status += " · about \(Fmt.duration(elapsed / frac - elapsed)) left" }
            send(.progress(phase: phase, fraction: frac, status: status))
        }) ?? -1
        return (code, errors.joined(separator: "\n"))
    }

    // MARK: Saving

    private func moveToDestination(_ file: URL) throws -> URL {
        let fm = FileManager.default
        let dir = config.destinationDir
        do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            throw AppError("Couldn't open the folder \(dir.path): \(error.localizedDescription)")
        }
        var name = file.lastPathComponent
        while name.hasPrefix(".") || name.hasPrefix(" ") { name.removeFirst() }
        let ext = file.pathExtension
        if name.isEmpty || name == ext { name = "Download.\(ext)" }

        let base = (name as NSString).deletingPathExtension
        var dest = dir.appendingPathComponent(name)
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent("\(base) (\(n)).\(ext)")
            n += 1
        }
        do { try fm.moveItem(at: file, to: dest) } catch {
            let ns = error as NSError
            if ns.code == NSFileWriteNoPermissionError || ns.localizedDescription.lowercased().contains("permission") {
                throw AppError("macOS didn't allow saving into \(dir.lastPathComponent). Choose another folder, or allow access in System Settings › Privacy & Security › Files and Folders.")
            }
            throw AppError("Couldn't save the file: \(error.localizedDescription)")
        }
        return dest
    }
}
