import AVKit
import SwiftUI
import VidGrabCore

/// Player window for one Drive video, streamed through DriveStreamer.
struct DrivePlayerView: View {
    @Environment(DriveLibrary.self) private var library
    let fileID: String
    @State private var session: PlaybackSession?
    @State private var errorMessage: String?
    @State private var rate: Float = 1
    @State private var notice: String?

    private static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    var body: some View {
        ZStack {
            Color.black
            if let session {
                PlayerSurface(player: session.player)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Can't play this video", systemImage: "play.slash")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Download to Mac") { download() }
                        .buttonStyle(.borderedProminent)
                }
                .foregroundStyle(.white)
            } else {
                ProgressView().controlSize(.large).tint(.white)
            }
        }
        .navigationTitle(library.video(fileID)?.file.name ?? "Player")
        .toolbar {
            ToolbarItemGroup {
                Picker("Speed", selection: $rate) {
                    ForEach(Self.rates, id: \.self) { value in
                        Text(value == 1 ? "Normal" : "\(value.formatted())×").tag(value)
                    }
                }
                .pickerStyle(.menu)
                .help("Playback speed")
                .disabled(session == nil)
                Button("Download to Mac", systemImage: "arrow.down.circle") { download() }
                    .help("Download this video to your Mac")
                if let link = library.video(fileID)?.file.webViewLink {
                    Button("Open in Google Drive", systemImage: "arrow.up.forward.app") { NSWorkspace.shared.open(link) }
                        .help("Open in Google Drive")
                }
            }
        }
        .onChange(of: rate) { _, value in session?.setRate(value) }
        .alert("Drive Library", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK") {}
        } message: {
            Text(notice ?? "")
        }
        .task(id: fileID) { await start() }
        .onDisappear {
            session?.close()
            session = nil
        }
        .frame(minWidth: 640, minHeight: 360)
    }

    private func start() async {
        do {
            let streamer = try library.makeStreamer(for: fileID)
            let asset = streamer.makeAsset()
            guard try await asset.load(.isPlayable) else {
                streamer.invalidate()
                throw DriveLibraryError.unplayable
            }
            session = PlaybackSession(fileID: fileID, asset: asset, streamer: streamer, library: library)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func download() {
        do {
            try library.download(fileID)
            notice = "Added to your downloads."
        } catch {
            notice = error.localizedDescription
        }
    }
}

/// Owns the player and streamer for one window, and saves the position as it plays.
@MainActor
final class PlaybackSession {
    let player: AVPlayer
    private let fileID: String
    private let streamer: DriveStreamer
    private let library: DriveLibrary
    private var observer: Any?
    private var failure: NSKeyValueObservation?

    init(fileID: String, asset: AVURLAsset, streamer: DriveStreamer, library: DriveLibrary) {
        self.fileID = fileID
        self.streamer = streamer
        self.library = library
        let item = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: item)

        if let resume = library.position(for: fileID) {
            player.seek(to: CMTime(seconds: resume, preferredTimescale: 600))
        }
        let duration = library.video(fileID)?.file.durationSeconds
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 1), queue: .main) { [weak library] time in
            Task { @MainActor in library?.savePosition(time.seconds, for: fileID, duration: duration) }
        }
        player.play()
    }

    func setRate(_ rate: Float) {
        player.defaultRate = rate
        if player.rate != 0 { player.rate = rate }
    }

    func close() {
        library.savePosition(player.currentTime().seconds, for: fileID, duration: library.video(fileID)?.file.durationSeconds)
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        player.replaceCurrentItem(with: nil)
        streamer.invalidate()
    }
}

/// AppKit's player view: floating controls, Picture in Picture and full screen.
private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.allowsPictureInPicturePlayback = true
        view.showsFullScreenToggleButton = true
        view.showsSharingServiceButton = false
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
