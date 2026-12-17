import SwiftUI
import AppKit

// MARK: - Look & feel

enum Theme {
    // Matches the app logo: charcoal, black and white. Adapts to Light and Dark Mode,
    // so buttons stay visible on both (charcoal in Light Mode, white in Dark Mode).
    private static func adaptive(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }
    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r/255, green: g/255, blue: b/255, alpha: 1) }
    static let accent = adaptive(rgb(38, 38, 44), rgb(236, 236, 240))
    static let onAccent = adaptive(.white, rgb(20, 20, 23))
    static let gradient = LinearGradient(colors: [adaptive(rgb(72, 72, 80), .white), adaptive(rgb(22, 22, 26), rgb(196, 196, 204))],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)
    // Always dark, like the logo: header banner and small badges over pictures
    static let header = LinearGradient(colors: [Color(nsColor: rgb(62, 62, 68)), Color(nsColor: rgb(20, 20, 23))],
                                       startPoint: .top, endPoint: .bottom)
    static let card = Color(nsColor: .controlBackgroundColor)
    static let stroke = Color.primary.opacity(0.08)
}

struct GradientButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 22)
            .padding(.vertical, 11)
            .background(Capsule().fill(Theme.gradient))
            .shadow(color: .black.opacity(configuration.isPressed ? 0.12 : 0.25), radius: 8, y: 3)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(isEnabled ? 1 : 0.5)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct ContentView: View {
    @EnvironmentObject var tools: ToolManager

    var body: some View {
        Group {
            if !tools.checked {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if tools.tools.isComplete {
                MainView()
            } else {
                SetupView()
            }
        }
        .frame(minWidth: 700, minHeight: 600)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// MARK: - Main screen

struct MainView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var tools: ToolManager
    @State private var link = ""
    @FocusState private var linkFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    stateArea
                    downloadsSection
                }
                .padding(.horizontal, 24)
                .padding(.top, 34)
                .padding(.bottom, 20)
            }
            footer
        }
        .ignoresSafeArea(edges: .top)
        .onAppear { linkFocused = true }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.info?.infoJSON)
        .animation(.easeInOut(duration: 0.2), value: model.reading)
    }

    // Gradient banner with the link bar sitting on its lower edge.
    private var header: some View {
        ZStack(alignment: .bottom) {
            Theme.header
                .frame(height: 150)
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 12) {
                        // The app's own logo, so the window matches the Dock icon
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 50, height: 50)
                            .padding(-5)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("YT Downloader")
                                .font(.system(size: 22, weight: .bold, design: .rounded))
                            Text("Save videos as MP4 or music as MP3 from YouTube, Bilibili, TikTok and more, in the best quality available")
                                .font(.system(size: 12.5))
                                .opacity(0.9)
                        }
                        .foregroundStyle(.white)
                    }
                    .padding(.leading, 24)
                    .padding(.top, 40)
                }
            linkBar
                .padding(.horizontal, 24)
                .offset(y: 26)
        }
        .zIndex(1)
    }

    private var linkBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "link")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.accent)
            TextField("Paste a video link (YouTube, Bilibili, TikTok, X…)", text: $link)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .focused($linkFocused)
                .onSubmit { model.read(link, force: true) }
                .onChange(of: link) { newValue in
                    if newValue.isEmpty { model.clearLink(); return }
                    // Read automatically as soon as a full link from a known site is pasted
                    // (for other sites, press Return), so half-typed addresses aren't looked up.
                    if let normalized = AppModel.normalize(newValue), Site.knownName(normalized) != nil,
                       (URL(string: normalized)?.path.count ?? 0) > 1 {
                        model.read(newValue)
                    }
                }
            if !link.isEmpty {
                Button { link = ""; model.clearLink(); linkFocused = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear")
            }
            Button {
                if let s = NSPasteboard.general.string(forType: .string) {
                    link = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    model.read(link, force: true)
                }
            } label: {
                Label("Paste", systemImage: "doc.on.clipboard")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Theme.accent.opacity(0.12)))
                    .foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(height: 52)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(linkFocused ? Theme.accent.opacity(0.6) : Theme.stroke, lineWidth: linkFocused ? 2 : 1))
        .shadow(color: .black.opacity(0.15), radius: 14, y: 6)
    }

    @ViewBuilder private var stateArea: some View {
        if model.reading {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text("Reading the video…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 26)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.stroke))
            .transition(.opacity)
        } else if let error = model.readError {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Try Again") { model.read(link, force: true) }
                    .disabled(link.isEmpty)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.orange.opacity(0.10)))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.orange.opacity(0.3)))
        } else if let info = model.info {
            ChoiceCard(info: info) {
                model.startDownload()
                link = ""
                linkFocused = true
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    @ViewBuilder private var downloadsSection: some View {
        HStack {
            Text("Downloads").font(.system(size: 15, weight: .semibold))
            if !model.jobs.isEmpty {
                Text("\(model.jobs.count)")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.secondary.opacity(0.15)))
            }
            Spacer()
            if model.jobs.contains(where: { !$0.isRunning }) {
                Button("Clear Finished") { model.clearFinished() }
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
        .padding(.top, 4)

        if model.jobs.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Theme.gradient)
                Text("Nothing downloaded yet")
                    .font(.system(size: 14, weight: .medium))
                Text("On YouTube, Bilibili, TikTok, X and more: click Share › Copy link, then paste it above.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
            .background(RoundedRectangle(cornerRadius: 16).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])).foregroundStyle(Theme.stroke))
        } else {
            VStack(spacing: 10) {
                ForEach(model.jobs) { job in
                    JobRow(job: job)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.jobs.map(\.id))
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").foregroundStyle(Theme.accent)
                Text("Save to").foregroundStyle(.secondary)
                Button { model.chooseFolder() } label: {
                    HStack(spacing: 3) {
                        Text(model.destination.lastPathComponent).fontWeight(.medium)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
                    }
                }
                .buttonStyle(.plain)
                .help("\(model.destination.path) — click to change")
            }

            Divider().frame(height: 14)

            HStack(spacing: 6) {
                Image(systemName: model.signInBrowser == nil ? "person.crop.circle.badge.xmark" : "person.crop.circle.badge.checkmark")
                    .foregroundStyle(model.signInBrowser == nil ? Color.secondary : Color.green)
                Text("Browser sign-in").foregroundStyle(.secondary)
                Menu {
                    Picker("Browser sign-in", selection: $model.signInChoice) {
                        ForEach(Browser.installed) { b in Text("Use \(b.name)").tag(b.id) }
                        Divider()
                        Text("Don't use").tag("off")
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text(model.signInBrowser.map { Browser.name($0) } ?? "Off").fontWeight(.medium)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Only used when a website asks for a signed-in viewer: YouTube's “not a bot” check (common on VPNs), age-restricted videos, or sites like Bilibili, Instagram and X that hide videos from visitors. You must be signed in to that website in this browser. Your password is never seen or stored.")
            }

            Spacer()
            if tools.updating {
                ProgressView().controlSize(.mini)
                Text("Updating engine…").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 24)
        .padding(.vertical, 11)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

// MARK: - "MP4 or MP3? Which quality?"

struct ChoiceCard: View {
    @EnvironmentObject var model: AppModel
    let info: VideoInfo
    let onDownload: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                Thumbnail(url: info.thumbnail, width: 208, height: 117, radius: 12)
                    .overlay(alignment: .bottomTrailing) {
                        if let d = info.duration, d > 0 {
                            Text(Fmt.duration(d))
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.75)))
                                .foregroundStyle(.white)
                                .padding(6)
                        }
                    }
                VStack(alignment: .leading, spacing: 6) {
                    Text(info.title)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let c = info.channel, !c.isEmpty {
                        Label(c, systemImage: "person.circle").font(.callout).foregroundStyle(.secondary)
                    }
                    if info.audioOnly || info.qualities.first != nil {
                        Text(info.qualities.first.map { "Best available: \($0.label.replacingOccurrences(of: "  ", with: " "))" } ?? "Audio only")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Theme.accent.opacity(0.12)))
                            .foregroundStyle(Theme.accent)
                    }
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("1. Choose a format").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    FormatTile(kind: .video, symbol: "film", title: "MP4",
                               subtitle: info.audioOnly ? "No video on this link" : "Video with sound")
                        .disabled(info.audioOnly)
                        .opacity(info.audioOnly ? 0.45 : 1)
                    FormatTile(kind: .audio, symbol: "music.note", title: "MP3", subtitle: "Music / audio only")
                }
            }

            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("2. Choose the quality").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    qualityPicker
                }
                Spacer()
                Button(action: onDownload) {
                    Label(model.effectiveKind == .video ? "Download MP4" : "Download MP3", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(GradientButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.stroke))
        .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
    }

    @ViewBuilder private var qualityPicker: some View {
        if model.effectiveKind == .video {
            Picker("Quality", selection: $model.selectedHeight) {
                ForEach(Array(info.qualities.enumerated()), id: \.element.id) { index, q in
                    Text(index == 0 ? "\(q.label)  ★ best" : q.label).tag(q.height)
                }
                if info.qualities.isEmpty { Text("Best available").tag(0) }
            }
            .labelsHidden()
            .frame(width: 230)
        } else {
            Picker("Quality", selection: $model.audioKbps) {
                ForEach(AppModel.audioChoices, id: \.kbps) { choice in
                    Text(choice.label).tag(choice.kbps)
                }
            }
            .labelsHidden()
            .frame(width: 230)
        }
    }
}

struct FormatTile: View {
    @EnvironmentObject var model: AppModel
    let kind: MediaKind
    let symbol: String
    let title: String
    let subtitle: String

    var body: some View {
        let selected = model.effectiveKind == kind
        Button { model.kind = kind } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(selected ? Theme.onAccent : Theme.accent)
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 10).fill(selected ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Theme.accent.opacity(0.12))))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 15, weight: .bold))
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(selected ? Theme.accent : Color.secondary.opacity(0.4))
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 14).fill(selected ? Theme.accent.opacity(0.08) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? Theme.accent.opacity(0.7) : Theme.stroke, lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

// MARK: - A download in the list

struct JobRow: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var job: DownloadJob

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Thumbnail(url: job.thumbnail, width: 112, height: 63, radius: 9)
                .overlay(alignment: .bottomLeading) {
                    Image(systemName: job.config.kind == .video ? "film" : "music.note")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(Circle().fill(Theme.header))
                        .padding(5)
                }
            VStack(alignment: .leading, spacing: 5) {
                Text(job.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).help(job.title)
                Text(job.detail).font(.caption).foregroundStyle(.secondary)
                status
            }
            Spacer(minLength: 8)
            actions
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(borderColor))
        .contextMenu {
            if case .done(let url) = job.state {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button("Open") { NSWorkspace.shared.open(url) }
                Divider()
            }
            Button("Copy Video Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(job.config.url, forType: .string)
            }
            if !job.isRunning {
                Button("Remove from List") { model.remove(job) }
            }
        }
    }

    private var borderColor: Color {
        switch job.state {
        case .failed: return .red.opacity(0.35)
        case .done: return .green.opacity(0.35)
        default: return Theme.stroke
        }
    }

    @ViewBuilder private var status: some View {
        switch job.state {
        case .running:
            VStack(alignment: .leading, spacing: 4) {
                if let f = job.fraction {
                    ProgressView(value: f).tint(Theme.accent)
                } else {
                    ProgressView().progressViewStyle(.linear).tint(Theme.accent)
                }
                Text(job.status.map { "\(job.phase)  \($0)" } ?? job.phase)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        case .done(let url):
            VStack(alignment: .leading, spacing: 2) {
                Label("Saved — \(url.lastPathComponent)", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .lineLimit(1)
                if let note = job.note {
                    Text(note).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        case .cancelled:
            Label("Cancelled", systemImage: "minus.circle").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            switch job.state {
            case .running:
                iconButton("xmark", "Cancel") { model.cancel(job) }
            case .done(let url):
                iconButton("play.fill", "Open") { NSWorkspace.shared.open(url) }
                iconButton("folder", "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            case .failed, .cancelled:
                iconButton("arrow.clockwise", "Try Again") { model.retry(job) }
                iconButton("trash", "Remove") { model.remove(job) }
            }
        }
    }

    private func iconButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.secondary.opacity(0.12)))
                .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct Thumbnail: View {
    let url: URL?
    let width: CGFloat
    let height: CGFloat
    var radius: CGFloat = 8

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius).fill(Theme.accent.opacity(0.1))
            if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: "play.rectangle.fill").foregroundStyle(Theme.accent.opacity(0.4))
                    }
                }
            } else {
                Image(systemName: "play.rectangle.fill").foregroundStyle(Theme.accent.opacity(0.4))
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius))
    }
}

// MARK: - First-run setup (only if components are missing)

struct SetupView: View {
    @EnvironmentObject var tools: ToolManager

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "shippingbox.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 76, height: 76)
                .background(RoundedRectangle(cornerRadius: 20).fill(Theme.header))
            Text("One-time setup").font(.title2.bold())
            Text("YT Downloader needs a few free components to download and convert videos (\(tools.tools.missing.joined(separator: ", "))). This takes about a minute.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            if tools.installing {
                VStack(spacing: 6) {
                    if let f = tools.installFraction { ProgressView(value: f).tint(Theme.accent) } else { ProgressView().progressViewStyle(.linear) }
                    Text(tools.installStatus).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(width: 360)
            } else {
                Button("Install Components") { tools.install() }
                    .buttonStyle(GradientButtonStyle())
            }
            if let err = tools.installError {
                Text(err).foregroundStyle(.red).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
