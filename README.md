<p align="center"><img src="docs/icon.png" width="112" alt="Záběr app icon"></p>
<h1 align="center">Záběr</h1>
<p align="center">Screenshots and screen recordings for Mac. Recordings zoom in by themselves where you click.</p>
<p align="center"><a href="https://github.com/hrabafh-debug/zaber/releases/latest"><b>Download for free</b></a></p>

![A recording zooms in by itself where you click](docs/zoom.gif)

Full video: [landscape](video/Zaber-video.mp4), [portrait](video/Zaber-video-instagram.mp4)

## What it does

**Recording.** Records part of the screen, a window or the entire screen, including the Mac's sound. It suggests zooms based on your clicks, glides smoothly between them and adds a click sound. Everything can then be adjusted on a timeline. Saves MP4 or GIF.

**Screenshots.** Captures an area, a window, the screen or a long scrolling page. The editor has arrows, text, step numbers, highlighting, blurring, cropping and colored backgrounds. Zoom the screenshot with a gesture, the buttons or ⌘+ and ⌘−.

**Web.** Enter an address and the whole page is captured, at the width of a computer, tablet or phone.

**Library.** Everything is in one place, and search also covers the text in your screenshots.

**Sharing on the local network.** A link is valid for an hour, a day or a week and can be cancelled at any time. The transfer can be encrypted with HTTPS.

| | |
|---|---|
| ![New capture](docs/new-capture.png) | ![Recording](docs/recording.png) |
| ![Editing a video](docs/video.png) | ![Editing a screenshot](docs/editor.png) |
| ![Library](docs/library.png) | ![Web](docs/web.png) |

The content in the pictures and videos is made up.

## Language

The app is in English and Czech and follows the language of your Mac. The animation and videos above show the Czech interface.

## Installation

You need macOS 15 or later and a Mac with Apple silicon (M1 or later).

1. Download `Zaber-0.3.dmg` from the [latest release](https://github.com/hrabafh-debug/zaber/releases/latest), open it and drag Záběr to the Applications folder.
2. The first time you open it, macOS blocks the app because it isn't verified by Apple. Close the message.
3. Open **System Settings → Privacy & Security**, scroll down and choose **Open Anyway** next to Záběr.
4. Allow screen recording for the app and open it again.

Only open an unverified app if you trust where it comes from. The complete source code is here and you can build the app from it yourself.

## Shortcuts

| Shortcut | Action |
|---|---|
| ⌃⌥1 | Part of the screen |
| ⌃⌥2 | Window |
| ⌃⌥3 | Entire screen |
| ⌃⌥4 | Long page |
| ⌃⌥5 | Start and stop recording |

You can change them in Settings.

## Privacy

Screenshots and recordings stay on your Mac. The app has no accounts, ads or tracking. It connects to the network only when you capture a website or create a sharing link. A shared link works only on the local network.

The transfer isn't encrypted unless you turn on **Encrypt the transfer (HTTPS)** when you create the link, so don't share without it on public Wi‑Fi. An encrypted link uses TLS 1.3 with a certificate created on your Mac. No authority vouches for that certificate, so the browser shows a warning the recipient has to confirm. To rule out someone intercepting the transfer, the recipient can compare the certificate's SHA-256 fingerprint in the browser with the one Záběr shows next to the link. Send them the fingerprint over a channel you trust.

## Not tested yet

These haven't been tested yet: the microphone and camera, multiple monitors, opening a shared link from another device, and descriptions from Apple Intelligence. You can report a bug in [Issues](https://github.com/hrabafh-debug/zaber/issues).

## Building from source

You need Xcode with Swift 6.2. The app has no third-party dependencies.

```bash
swift test
```

```bash
scripts/build-app.sh
```

The finished app is in `build/Zaber.app`. Logic and rendering are in `Sources/ZaberCore`, windows and controls in `Sources/Zaber`. The English interface text is written directly in the source code, the Czech translation is in `Support/cs.lproj`. The three-dimensional objects are drawn by `scripts/render-art.swift`.

## License

You may use the app free of charge; the source code is published for viewing. See [LICENSE](LICENSE) for details.
