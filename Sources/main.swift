import Foundation

// Hidden test mode, so the real download code can be checked from Terminal:
//   "YT Downloader" --cli info <url>
//   "YT Downloader" --cli download <url> <mp4|mp3> <height-or-kbps> <folder>
//   "YT Downloader" --cli tools
let arguments = CommandLine.arguments
if arguments.count > 1, arguments[1] == "--cli" {
    CLI.run(Array(arguments.dropFirst(2)))
} else {
    YTDownloaderApp.main()
}

enum CLI {
    static func run(_ args: [String]) {
        Prefs.registerDefaults()
        setvbuf(stdout, nil, _IOLBF, 0)
        let tools = ToolLocator.locate()
        switch args.first {
        case "tools":
            print("yt-dlp:  \(tools.ytdlp?.path ?? "MISSING")")
            print("ffmpeg:  \(tools.ffmpeg?.path ?? "MISSING")")
            print("ffprobe: \(tools.ffprobe?.path ?? "MISSING")")
            print("js:      \(tools.js.map { "\($0.name) \($0.url.path)" } ?? "MISSING")")
            print("AV1 hardware decode: \(JobEngine.hardwareAV1)")
            exit(tools.isComplete ? 0 : 1)
        case "info" where args.count >= 2:
            switch VideoInfo.fetch(url: args[1], tools: tools, signIn: ProcessInfo.processInfo.environment["YTD_SIGNIN"]) {
            case .success(let i):
                print("title: \(i.title)\nchannel: \(i.channel ?? "-")\nduration: \(i.duration ?? 0)\nthumbnail: \(i.thumbnail?.absoluteString ?? "-")")
                print("site: \(i.site) (\(i.extractor ?? "-"))  audioOnly: \(i.audioOnly)  usedSignIn: \(i.usedSignIn)")
                print("qualities: " + i.qualities.map(\.label).joined(separator: " | "))
                exit(0)
            case .failure(let e):
                print("ERROR: \(e.message)")
                exit(1)
            }
        case "download" where args.count >= 5:
            let kind: MediaKind = args[2] == "mp3" ? .audio : .video
            let number = Int(args[3]) ?? 0
            var info: VideoInfo?
            var infoJSON: URL?
            var fetchedAt: Date?
            if let path = ProcessInfo.processInfo.environment["YTD_INFO_JSON"] {   // offline testing
                infoJSON = URL(fileURLWithPath: path); fetchedAt = Date()
            } else if case .success(let i) = VideoInfo.fetch(url: args[1], tools: tools, signIn: ProcessInfo.processInfo.environment["YTD_SIGNIN"]) {
                info = i; infoJSON = i.infoJSON; fetchedAt = i.fetchedAt
            }
            print("info: \(info?.title ?? "(using \(infoJSON?.lastPathComponent ?? "no saved details"))")")
            let config = JobEngine.Config(url: args[1], infoJSON: infoJSON, infoFetchedAt: fetchedAt,
                                          kind: kind, height: kind == .video && number > 0 ? number : nil,
                                          audioKbps: kind == .audio && number > 0 ? number : 320,
                                          destinationDir: URL(fileURLWithPath: args[4], isDirectory: true), tools: tools,
                                          site: Site.name(args[1]), extractor: info?.extractor)
            var engine: JobEngine?
            var lastPhase = ""
            var lastPrint = Date.distantPast
            engine = JobEngine(config: config) { event in
                switch event {
                case .progress(let phase, _, let status):
                    if phase != lastPhase || Date().timeIntervalSince(lastPrint) > 3 {
                        print("[\(phase)] \(status ?? "")")
                        lastPhase = phase
                        lastPrint = Date()
                    }
                case .done(let url, let note):
                    print("DONE: \(url.path)")
                    if let note { print("NOTE: \(note)") }
                    exit(0)
                case .failed(let message):
                    print("FAILED: \(message)")
                    print("---- log ----\n" + (engine?.logText() ?? ""))
                    exit(1)
                case .cancelled:
                    print("CANCELLED")
                    exit(2)
                }
            }
            engine?.start()
            if let seconds = Double(ProcessInfo.processInfo.environment["YTD_CANCEL_AFTER"] ?? "") {
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { print("(cancelling)"); engine?.cancel() }
            }
            dispatchMain()
        case "explain" where args.count >= 2:   // checks the plain-language error messages
            let browser = args.count > 2 && args[2] != "-" ? args[2] : nil
            print(ErrorText.friendly(args[1], site: ProcessInfo.processInfo.environment["YTD_SITE"] ?? "YouTube", signIn: browser, triedSignIn: args.count > 3))
            exit(0)
        default:
            print("usage: --cli tools | info <url> | download <url> <mp4|mp3> <height|kbps> <folder>")
            exit(64)
        }
    }
}
