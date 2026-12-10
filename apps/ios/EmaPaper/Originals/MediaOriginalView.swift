@preconcurrency import AVFoundation
import AVKit
import SwiftUI

/// The player: a kept video or audio file read in ranges, else downloaded whole; the audio
/// layout for a file with no video track; the sheet for a file the system cannot play
/// (docs/ios-originals.md § The player).
struct MediaOriginalView: View {
    let model: DocumentModel
    let source: OriginalSource
    let loader: OriginalLoader
    let controller: OriginalController
    let export: () -> Void
    let quickLook: () -> Void

    private enum Phase {
        case opening
        case playing(AVURLAsset, isAudio: Bool)
        case unplayable
    }

    @State private var phase = Phase.opening
    /// Made once: the player keeps the first asset, and an asset without its stream has
    /// nobody to answer its reads.
    @State private var stream: MediaStream?

    private var isAudioByType: Bool {
        OriginalKind.isAudio(name: model.document.name, mediaType: model.document.mediaType)
    }

    var body: some View {
        Group {
            switch phase {
            case .opening:
                // A download's bar and Cancel are the pane's banner above.
                switch loader.state {
                case .failed(let failure):
                    FailureSheet(failure: failure, title: title) {
                        loader.reset()
                        Task { await open() }
                    }
                default:
                    DelayedSpinner()
                }
            case .playing(let asset, let isAudio):
                PlayerView(asset: asset, isAudio: isAudio)
                    .ignoresSafeArea(edges: .bottom)
                    .overlay {
                        if isAudio {
                            Image(systemName: "music.note")
                                .font(.system(size: 48, weight: .light))
                                .foregroundStyle(.tertiary)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            case .unplayable:
                StateSheet(systemImage: "play.slash", title: title, message: Text("originals.media.failed.body")) {
                    Button("action.quick_look", action: quickLook).buttonStyle(.borderedProminent)
                    Button("originals.export", action: export)
                }
            }
        }
        .task { await open() }
    }

    private var title: Text {
        isAudioByType ? Text("originals.audio.failed") : Text("originals.video.failed")
    }

    /// Read in ranges or not at all: a server that ignores `Range`, and a file the player
    /// refuses that way, are downloaded whole and asked again.
    private func open() async {
        if source.streams, loader.file == nil {
            let stream = self.stream ?? model.mediaStream()
            self.stream = stream
            if (try? await stream.asset.load(.isPlayable)) == true {
                await play(stream.asset)
                return
            }
        }
        await loader.load()
        guard let file = loader.file else { return }
        let asset = AVURLAsset(url: file)
        if (try? await asset.load(.isPlayable)) == true {
            await play(asset)
        } else {
            phase = .unplayable
        }
    }

    private func play(_ asset: AVURLAsset) async {
        let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        phase = .playing(asset, isAudio: videoTracks.isEmpty)
        // The More menu's facts, once the asset has said them.
        if let duration = try? await asset.load(.duration), duration.isNumeric {
            controller.duration = duration.seconds
        }
        if let track = videoTracks.first, let loaded = try? await track.load(.naturalSize, .preferredTransform) {
            let upright = loaded.0.applying(loaded.1)
            controller.pixelSize = CGSize(width: abs(upright.width), height: abs(upright.height))
        }
    }
}

/// The system's player, with its own controls, full screen, AirPlay and Picture in Picture.
/// It is never played by itself.
struct PlayerView: UIViewControllerRepresentable {
    let asset: AVURLAsset
    let isAudio: Bool

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        // Sound plays with the ring switch off, as in any player.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: isAudio ? .default : .moviePlayback)
        let controller = AVPlayerViewController()
        controller.player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        if isAudio {
            // Sound alone sits on the pane's background, not on a video's black.
            controller.view.backgroundColor = .secondarySystemBackground
        }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player?.pause()
    }
}
