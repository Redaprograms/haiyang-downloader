import Foundation

// MARK: - Basic types

enum MediaKind: String, CaseIterable, Identifiable {
    case video, audio
    var id: String { rawValue }
}

// MARK: - Preferences

enum Prefs {
    static let destination = "destinationPath"
    static let kind = "mediaKind"
    static let lastEngineUpdate = "lastEngineUpdate"
    static let signIn = "signInBrowser"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            destination: AppPaths.defaultDownloads.path,
            kind: MediaKind.video.rawValue,
            lastEngineUpdate: 0.0,
            signIn: Browser.installed.first?.id ?? "off",
        ])
    }

}

// MARK: - Websites

enum Site {
    /// Common sites, for friendly names and to read a pasted link right away.
    static let known: [(suffix: String, name: String)] = [
        ("youtube.com", "YouTube"), ("youtu.be", "YouTube"), ("youtube-nocookie.com", "YouTube"),
        ("bilibili.com", "Bilibili"), ("b23.tv", "Bilibili"), ("bilibili.tv", "Bilibili"),
        ("tiktok.com", "TikTok"), ("douyin.com", "Douyin"), ("instagram.com", "Instagram"),
        ("x.com", "X"), ("twitter.com", "X"), ("facebook.com", "Facebook"), ("fb.watch", "Facebook"),
        ("vimeo.com", "Vimeo"), ("soundcloud.com", "SoundCloud"), ("dailymotion.com", "Dailymotion"),
        ("twitch.tv", "Twitch"), ("reddit.com", "Reddit"), ("redd.it", "Reddit"), ("bandcamp.com", "Bandcamp"),
        ("weibo.com", "Weibo"), ("weibo.cn", "Weibo"), ("xiaohongshu.com", "Xiaohongshu"), ("xhslink.com", "Xiaohongshu"),
        ("ixigua.com", "Xigua Video"), ("youku.com", "Youku"), ("iqiyi.com", "iQIYI"), ("pinterest.com", "Pinterest"),
        ("threads.net", "Threads"), ("threads.com", "Threads"), ("mixcloud.com", "Mixcloud"), ("vk.com", "VK"),
        ("rumble.com", "Rumble"), ("ted.com", "TED"), ("archive.org", "Internet Archive"), ("linkedin.com", "LinkedIn"),
        ("snapchat.com", "Snapchat"), ("kick.com", "Kick"), ("nicovideo.jp", "Niconico"), ("streamable.com", "Streamable"),
    ]

    private static func host(_ link: String) -> String? {
        URL(string: link)?.host?.lowercased()
    }

    static func knownName(_ link: String) -> String? {
        guard let h = host(link) else { return nil }
        return known.first { h == $0.suffix || h.hasSuffix("." + $0.suffix) }?.name
    }

    /// "YouTube", "Bilibili", … or the site's address for less common ones.
    static func name(_ link: String) -> String {
        if let n = knownName(link) { return n }
        guard var h = host(link) else { return "the website" }
        for p in ["www.", "m.", "mobile."] where h.hasPrefix(p) { h.removeFirst(p.count) }
        return h
    }

    static func isYouTube(_ link: String) -> Bool { knownName(link) == "YouTube" }
}

// MARK: - Browsers whose sign-in can be used (only when a website asks for it)

struct Browser: Identifiable, Hashable {
    let id: String      // yt-dlp's name for it
    let name: String
    let app: String

    // Brave/Chrome/Edge first: they need no special permission (macOS asks once for the login keychain).
    static let all: [Browser] = [
        Browser(id: "brave", name: "Brave", app: "Brave Browser.app"),
        Browser(id: "chrome", name: "Google Chrome", app: "Google Chrome.app"),
        Browser(id: "edge", name: "Microsoft Edge", app: "Microsoft Edge.app"),
        Browser(id: "firefox", name: "Firefox", app: "Firefox.app"),
        Browser(id: "safari", name: "Safari", app: "Safari.app"),
    ]

    static var installed: [Browser] {
        let dirs = ["/Applications", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
        return all.filter { b in b.id == "safari" || dirs.contains { FileManager.default.fileExists(atPath: "\($0)/\(b.app)") } }
    }

    static func name(_ id: String?) -> String { all.first { $0.id == id }?.name ?? "your browser" }
}

// MARK: - Paths

enum AppPaths {
    static let appName = "YT Downloader"

    static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appName, isDirectory: true)
    }

    static var bin: URL { support.appendingPathComponent("bin", isDirectory: true) }

    static var jobs: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appName, isDirectory: true)
            .appendingPathComponent("jobs", isDirectory: true)
    }

    static var defaultDownloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    static var destination: URL {
        let p = UserDefaults.standard.string(forKey: Prefs.destination) ?? ""
        return p.isEmpty ? defaultDownloads : URL(fileURLWithPath: p, isDirectory: true)
    }
}

// MARK: - Formatting helpers

enum Fmt {
    static func bytes(_ v: Double) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB]
        return f.string(fromByteCount: Int64(v))
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "" }
        let s = Int(seconds.rounded())
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Makes a string safe to use as a single folder name.
    static func folderName(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        s = s.components(separatedBy: .controlCharacters).joined()
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") { s.removeFirst() }
        if s.count > 120 { s = String(s.prefix(120)).trimmingCharacters(in: .whitespaces) }
        return s.isEmpty ? "Playlist" : s
    }
}

/// Environment for child processes: a sane PATH and UTF-8 everywhere.
enum ToolEnvironment {
    static func make() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let extra = [AppPaths.bin.path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        env["PATH"] = (extra + [env["PATH"] ?? ""]).filter { !$0.isEmpty }.joined(separator: ":")
        env["PYTHONIOENCODING"] = "utf-8"
        env["PYTHONUTF8"] = "1"
        env["PYTHONUNBUFFERED"] = "1"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        env["NO_COLOR"] = "1"
        return env
    }
}
