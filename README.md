<p align="center">
  <img src="docs/icon.png" width="128" alt="App icon">
</p>

<h1 align="center">YT Downloader</h1>

<p align="center">
  A simple native Mac app to save videos as <b>MP4</b> or music as <b>MP3</b>,<br>
  in the best quality the video offers.<br>
  by 任海洋
</p>

<p align="center">
  <img src="docs/screenshot.jpg" width="600" alt="YT Downloader window">
</p>

## Features

- **One link bar.** Paste a link, choose MP4 or MP3, choose the quality, click Download.
- **Highest quality available.** The quality list shows the resolutions the video really has (up to 4K/8K and 60 fps); the best one is selected by default.
- **Plays everywhere.** 1440p/4K videos that are only offered as VP9 or AV1 are converted to HEVC with the Mac's hardware encoder, at the same resolution and frame rate, so they open in QuickTime, Photos and on iPhone.
- **Real 320 kbps MP3s**, with title, artist and cover art.
- **Many websites:** YouTube, Bilibili, TikTok, X (Twitter), Instagram, Vimeo, SoundCloud, Facebook, Reddit and about 1,000 more.
- **Browser sign-in, only when needed.** If a site asks for a signed-in viewer (for example YouTube's "confirm you're not a bot" check on VPNs, age-restricted videos, or Bilibili/Instagram login walls), the app can use your existing sign-in from Brave, Chrome, Edge, Firefox or Safari. Passwords are never read or stored.
- **Reliable on unstable connections.** Dropped connections are retried automatically.
- Progress, speed and time left for each download, cancel at any time, never overwrites a file.
- Light and Dark Mode.

## Requirements

- macOS 13 Ventura or later, Apple Silicon (M1 or newer)
- Xcode Command Line Tools to build (`xcode-select --install`)

On first launch the app downloads the free tools it uses into
`~/Library/Application Support/YT Downloader/bin`:

- [yt-dlp](https://github.com/yt-dlp/yt-dlp), which reads the websites and downloads the media
- [FFmpeg](https://ffmpeg.org) (ffmpeg and ffprobe), which joins, converts and tags the files
- [Deno](https://deno.com), only if no JavaScript runtime (Deno, or Node.js 22+) is installed

yt-dlp updates itself automatically once a day so the app keeps working when websites change.

## Build and install

```bash
./build.sh
```

```bash
cp -R "build/YT Downloader.app" /Applications/
```

## Project structure

| File | What it does |
| --- | --- |
| `Sources/App.swift` | App entry, window and menu |
| `Sources/Views.swift` | The interface |
| `Sources/Model.swift` | App state, reading links, download queue, tool updates |
| `Sources/Engine.swift` | Format choice, downloading, converting and saving |
| `Sources/Tools.swift` | Finding and installing yt-dlp, FFmpeg and a JavaScript runtime |
| `Sources/Proc.swift` | Running the command-line tools |
| `Sources/Shared.swift` | Settings, websites, browsers, paths |
| `Sources/main.swift` | Starts the app (plus a small command-line test mode) |
| `build.sh` | Compiles and packages `YT Downloader.app` |

## Please note

Only download videos and music you have the right to save, such as your own uploads or openly licensed content, and follow each website's terms of service.

yt-dlp and FFmpeg are separate open-source projects with their own licenses; they are downloaded from their official releases and are not part of this repository.
