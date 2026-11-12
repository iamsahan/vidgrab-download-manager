# VidGrab

A download manager for macOS with a connected Chrome extension. Hover any video in the
browser, pick a quality, and the Mac app downloads it with parallel transfers, pause and
resume, and a persistent queue.

- **Mac app** (`mac/`): Swift 6 + SwiftUI. Queue, progress, pause/resume, history, menu bar
  panel, notifications, speed limit, filename styles.
- **Engine**: [yt-dlp](https://github.com/yt-dlp/yt-dlp) for extraction and transfers,
  ffmpeg for merging streams into MP4 without re-encoding.
- **Extension** (`extension/`): Manifest V3 + TypeScript. Detects streams and puts a
  Download button with a quality menu on every video.
- **Cloud uploads** (optional): send finished videos to Google Drive, then remove
  the local copy. Off by default; see [docs/CLOUD_SETUP.md](docs/CLOUD_SETUP.md).
- **Drive Library** (optional): browse and stream videos from chosen Google Drive folders,
  read-only, with resume and "Download to Mac". See [docs/DRIVE_LIBRARY.md](docs/DRIVE_LIBRARY.md).
- **Bridge**: Chrome Native Messaging to a small host binary, which relays to the app over a
  private Unix socket. No network ports are opened.

DRM-protected services (Netflix, Prime Video, Disney+, Spotify and similar) are not supported
and are reported as protected.

## Requirements

- To use: a Mac with Apple Silicon and macOS 14 or later. yt-dlp, ffmpeg and Deno are built in.
- To build: Xcode 16+ (Swift 6) and Node 24 for the extension.

## Build and run

```sh
make test       # Swift + extension tests
make app        # builds build/VidGrab.app (ad hoc signed)
make run        # builds and opens the app
make ping       # talks to the app through the native host, like Chrome does
make ext        # builds the extension into extension/dist
make tools      # downloads the pinned yt-dlp, Deno and ffmpeg (checksum-verified)
make dmg        # builds build/VidGrab-<version>.dmg with the tools inside
make pkg        # builds build/VidGrab-<version>.pkg, a guided installer (welcome, terms, progress)
```

The promotional website lives in its own repository, `vidgrab-website`.

The `.pkg` installer uses the pages in `installer/resources` and the scripts in
`installer/scripts` (quit VidGrab before installing, open it afterwards). Set
`INSTALLER_SIGN_IDENTITY` to a "Developer ID Installer" certificate to sign it.

Bundled tool versions and SHA-256 checksums are pinned in `tools.lock.json`; a download that
doesn't match is rejected. VidGrab then keeps yt-dlp current by itself, installing a new release
only if it matches yt-dlp's published checksum (Settings > Tools).

To build your Google client ID into the app, copy `config/cloud.env.example` to
`config/cloud.env` (kept out of git) and fill in `GOOGLE_CLIENT_ID`.

Load the extension: open `chrome://extensions`, turn on Developer mode, click
**Load unpacked** and choose `extension/dist`. Its ID is always
`adnclpdhjpbeoaddpfmgbegjokmkccgl` (pinned by `extension/public-key.txt`), which is the only
ID the app accepts. Open VidGrab once so it registers with the browser, then reload the extension.

On launch the app registers its native messaging host with every installed Chromium-based
browser (Chrome, Brave, Edge, Arc, Vivaldi, Chromium).

## Layout

```
mac/
  Sources/VidGrabProtocol   wire protocol, validation, framing, socket helpers
  Sources/VidGrabCore       download engine, yt-dlp runner, probing, persistence, IPC server
  Sources/VidGrabApp        SwiftUI app
  Sources/VidGrabHost       native messaging host (bundled in the app)
  Tests/                    Swift Testing suites
extension/
  src/background            stream detection, native messaging client, request handling
  src/content               hover Download button and quality menu (closed shadow DOM)
  src/popup                 status, detected streams, preferences
  src/shared                protocol types, messages, formatting, settings
  static/                   manifest, popup HTML/CSS, icons
  test/                     Vitest suites
scripts/                    build and diagnostic scripts
docs/                       architecture and protocol
```

## Roadmap

1. **Foundation** (done): protocol, bridge, engine, queue, pause/resume, app shell, tests, CI.
2. **Extension** (done): stream detection, hover Download button with quality menu, popup.
3. **Manager** (done): menu bar item, notifications, live progress in the browser, speed limit,
   filename styles, Dock and login options, app icon.
4. **Ship** (done): bundled pinned yt-dlp, Deno and ffmpeg, verified yt-dlp auto-update, built-in
   Google client ID, `.dmg` installer. Developer ID signing and notarization only if distributed.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [docs/PROTOCOL.md](docs/PROTOCOL.md).

Thanks
