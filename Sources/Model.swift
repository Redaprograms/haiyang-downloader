import Foundation
import AppKit

/// One download shown in the list.
final class DownloadJob: ObservableObject, Identifiable {
    enum State: Equatable {
        case running
        case done(URL)
        case failed(String)
        case cancelled
    }

    let id = UUID()
    let title: String
    let thumbnail: URL?
    let detail: String
    let config: JobEngine.Config

    @Published var state: State = .running
    @Published var phase = "Starting…"
    @Published var fraction: Double?
    @Published var status: String?
    @Published var note: String?
    var engine: JobEngine?
    var log = ""

    init(title: String, thumbnail: URL?, detail: String, config: JobEngine.Config) {
        self.title = title
        self.thumbnail = thumbnail
        self.detail = detail
        self.config = config
    }

    var isRunning: Bool { state == .running }
}

final class AppModel: ObservableObject {
    static let shared = AppModel()

    // Link → details
    @Published var reading = false
    @Published var readError: String?
    @Published var info: VideoInfo?
    @Published var kind: MediaKind = MediaKind(rawValue: UserDefaults.standard.string(forKey: Prefs.kind) ?? "") ?? .video {
        didSet { UserDefaults.standard.set(kind.rawValue, forKey: Prefs.kind) }
    }
    @Published var selectedHeight = 0          // 0 = best available
    @Published var audioKbps = 320
    /// Browser whose sign-in is used when a website asks for one ("off" = never).
    @Published var signInChoice: String = UserDefaults.standard.string(forKey: Prefs.signIn) ?? "off" {
        didSet { UserDefaults.standard.set(signInChoice, forKey: Prefs.signIn) }
    }
    var signInBrowser: String? { signInChoice == "off" ? nil : signInChoice }

    @Published var destination: URL = AppPaths.destination {
        didSet { UserDefaults.standard.set(destination.path, forKey: Prefs.destination) }
    }

    // Downloads
    @Published var jobs: [DownloadJob] = []

    private var readToken = UUID()
    private var lastReadURL: String?

    static let audioChoices: [(kbps: Int, label: String)] = [
        (320, "320 kbps  (best)"), (256, "256 kbps"), (192, "192 kbps"), (128, "128 kbps  (smallest)"),
    ]

    var runningCount: Int { jobs.filter(\.isRunning).count }

    // MARK: Reading a link

    /// Cleans up what the user typed into a usable link, or nil.
    static func normalize(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let firstLine = s.split(whereSeparator: \.isNewline).first { s = String(firstLine) }
        guard !s.isEmpty, !s.contains(" ") else { return nil }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") { s = "https://" + s }
        guard let url = URL(string: s), let host = url.host?.lowercased(), host.contains(".") else { return nil }
        return url.absoluteString
    }

    /// MP4 or MP3 as it will really be downloaded (audio-only links can only be MP3).
    var effectiveKind: MediaKind { info?.audioOnly == true ? .audio : kind }

    func read(_ text: String, force: Bool = false) {
        guard let link = Self.normalize(text) else {
            info = nil
            readError = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "That doesn't look like a link. Copy the video's link (Share › Copy link) and paste it here."
            return
        }
        if !force, link == lastReadURL, info != nil || reading { return }
        lastReadURL = link
        let tools = ToolManager.shared.tools
        let signIn = signInBrowser
        let token = UUID()
        readToken = token
        reading = true
        readError = nil
        info = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = VideoInfo.fetch(url: link, tools: tools, signIn: signIn)
            DispatchQueue.main.async {
                guard self.readToken == token else { return }   // a newer link was pasted meanwhile
                self.reading = false
                switch result {
                case .success(let info):
                    self.info = info
                    self.selectedHeight = info.qualities.first?.height ?? 0
                case .failure(let error):
                    self.readError = error.message
                    self.lastReadURL = nil
                }
            }
        }
    }

    func clearLink() {
        readToken = UUID()
        reading = false
        info = nil
        readError = nil
        lastReadURL = nil
    }

    // MARK: Downloading

    func startDownload() {
        guard let info else { return }
        let kind = effectiveKind
        let height: Int? = selectedHeight > 0 ? selectedHeight : nil
        let detail: String
        if kind == .video {
            let q = info.qualities.first { $0.height == selectedHeight }
            detail = "MP4 video · " + (q?.label ?? "best quality").replacingOccurrences(of: "  ", with: " ")
        } else {
            detail = "MP3 audio · \(audioKbps) kbps"
        }
        let config = JobEngine.Config(url: info.url, infoJSON: info.infoJSON, infoFetchedAt: info.fetchedAt,
                                      kind: kind, height: height, audioKbps: audioKbps,
                                      destinationDir: destination, tools: ToolManager.shared.tools,
                                      signIn: signInBrowser, useSignIn: info.usedSignIn,
                                      site: info.site, extractor: info.extractor)
        let job = DownloadJob(title: info.title, thumbnail: info.thumbnail, detail: detail, config: config)
        jobs.insert(job, at: 0)
        run(job)
        clearLink()
    }

    private func run(_ job: DownloadJob) {
        var config = job.config
        config.tools = ToolManager.shared.tools
        config.signIn = signInBrowser   // a retry uses the current sign-in choice
        job.state = .running
        job.phase = "Starting…"
        job.fraction = nil
        job.status = nil
        job.note = nil
        let engine = JobEngine(config: config) { [weak self, weak job] event in
            guard let job else { return }
            switch event {
            case .progress(let phase, let fraction, let status):
                guard job.state == .running else { return }
                job.phase = phase
                job.fraction = fraction
                job.status = status
            case .done(let url, let note):
                job.state = .done(url)
                job.note = note
                job.fraction = 1
                self?.finished(job)
            case .failed(let message):
                job.state = .failed(message)
                self?.finished(job)
            case .cancelled:
                job.state = .cancelled
                self?.finished(job)
            }
        }
        job.engine = engine
        engine.start()
        updateBadge()
    }

    private func finished(_ job: DownloadJob) {
        job.log = job.engine?.logText() ?? job.log
        job.engine = nil
        updateBadge()
        if case .done = job.state, runningCount == 0 { NSSound(named: "Glass")?.play() }
    }

    func cancel(_ job: DownloadJob) {
        guard job.isRunning else { return }
        job.phase = "Cancelling…"
        job.engine?.cancel()
    }

    func retry(_ job: DownloadJob) {
        guard !job.isRunning else { return }
        run(job)
    }

    func remove(_ job: DownloadJob) {
        guard !job.isRunning else { return }
        jobs.removeAll { $0.id == job.id }
    }

    func clearFinished() { jobs.removeAll { !$0.isRunning } }

    func cancelAllForQuit() { for job in jobs where job.isRunning { job.engine?.cancel() } }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Save Here"
        panel.directoryURL = destination
        if panel.runModal() == .OK, let url = panel.url { destination = url }
    }

    private func updateBadge() {
        let n = runningCount
        NSApp?.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
    }

    /// Removes leftovers from a previous run (called at launch, when nothing is running).
    static func cleanTemporaryFiles() {
        let base = AppPaths.jobs.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: base)
    }
}

/// Finds, installs and updates the command-line components.
final class ToolManager: ObservableObject {
    static let shared = ToolManager()

    @Published var tools = ToolSet()
    @Published var checked = false
    @Published var installing = false
    @Published var installStatus = ""
    @Published var installFraction: Double?
    @Published var installError: String?
    @Published var updating = false
    @Published var engineVersion = ""

    func startup() {
        DispatchQueue.global(qos: .userInitiated).async {
            let t = ToolLocator.locate()
            DispatchQueue.main.async {
                self.tools = t
                self.checked = true
                if t.isComplete {
                    self.loadVersion()
                    self.autoUpdateIfDue()
                }
            }
        }
    }

    func install(reinstallAll: Bool = false) {
        guard !installing else { return }
        let items = ToolInstaller.items(for: tools, reinstallAll: reinstallAll)
        installing = true
        installError = nil
        installStatus = "Preparing…"
        installFraction = nil
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String?
            do {
                try ToolInstaller.install(items) { text, fraction in
                    DispatchQueue.main.async {
                        self.installStatus = text
                        self.installFraction = fraction
                    }
                }
            } catch {
                failure = error.localizedDescription
            }
            let t = ToolLocator.locate()
            DispatchQueue.main.async {
                self.installing = false
                self.tools = t
                self.installError = failure
                if failure == nil {
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Prefs.lastEngineUpdate)
                }
                self.loadVersion()
            }
        }
    }

    func loadVersion() {
        guard let y = tools.ytdlp else { return }
        DispatchQueue.global(qos: .utility).async {
            let r = ProcessRunner.capture(y, ["--version"])
            let v = r.code == 0 ? r.out.trimmingCharacters(in: .whitespacesAndNewlines) : ""
            DispatchQueue.main.async { self.engineVersion = v }
        }
    }

    /// YouTube changes often; keeping yt-dlp current is what keeps downloads working.
    func autoUpdateIfDue() {
        let last = UserDefaults.standard.double(forKey: Prefs.lastEngineUpdate)
        guard Date().timeIntervalSince1970 - last > 20 * 3600 else { return }
        updateEngine(manual: false)
    }

    func updateEngine(manual: Bool) {
        guard !updating, !installing, let y = tools.ytdlp, tools.ytdlpIsManaged else {
            if manual, !tools.ytdlpIsManaged {
                showAlert("yt-dlp is managed outside this app", "Update it with the tool you installed it with (for example Homebrew).")
            }
            return
        }
        // Only update while nothing is downloading.
        guard AppModel.shared.runningCount == 0 else {
            if manual { showAlert("Downloads in progress", "Please wait until your downloads have finished, then try again.") }
            return
        }
        updating = true
        DispatchQueue.global(qos: .utility).async {
            let r = ProcessRunner.capture(y, ["-U"])
            let text = (r.out + "\n" + r.err)
            DispatchQueue.main.async {
                self.updating = false
                let ok = r.code == 0
                if ok { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Prefs.lastEngineUpdate) }
                self.loadVersion()
                if manual {
                    if text.contains("Updated yt-dlp to") {
                        self.showAlert("Download engine updated", "The newest version of yt-dlp is now installed.")
                    } else if text.contains("up to date") || text.contains("up-to-date") {
                        self.showAlert("Already up to date", "You have the newest version of yt-dlp.")
                    } else {
                        let line = text.split(separator: "\n").last { $0.hasPrefix("ERROR") }.map(String.init) ?? "Please try again later."
                        self.showAlert("Couldn't update", line)
                    }
                }
            }
        }
    }

    private func showAlert(_ title: String, _ message: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.runModal()
    }
}
