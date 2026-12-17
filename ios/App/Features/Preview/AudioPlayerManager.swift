import AVFoundation
import CloudlaneKit
import MediaPlayer
import Observation
import SwiftUI

/// 原生后台音频播放器（AVPlayer + AVAudioSession + 锁屏/控制中心/AirPlay 媒体控制）
@MainActor
@Observable
final class AudioPlayerManager {
    static let shared = AudioPlayerManager()

    var currentNode: DriveNode?
    var isPlaying = false
    var isLoading = false
    var currentTime: Double = 0
    var duration: Double = 0
    var playbackRate: Float = 1.0
    var errorMessage: String?

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    private init() {
        configureRemoteCommands()
    }

    func play(node: DriveNode) {
        currentNode = node
        isLoading = true
        errorMessage = nil

        Task {
            do {
                try configureAudioSession()
                let url: URL
                if let local = OfflineCacheStore.shared.existingFileURL(for: node, versionId: node.currentVersionId) {
                    url = local
                } else {
                    let ticket = try await DriveAPI.streamTicket(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId, assetType: "ORIGINAL")
                    guard let resolved = ServerConfigStore.shared.resolveAssetURL(ticket.streamUrl) else {
                        throw CloudlaneError.networkError("无法解析音频播放地址")
                    }
                    url = resolved
                }

                let savedProgress = await DriveAPI.getProgress(spaceId: node.spaceId, nodeId: node.id)
                setupPlayer(url: url, resumeSeconds: savedProgress?.positionValue ?? 0)
                isLoading = false
            } catch {
                isLoading = false
                errorMessage = error.localizedDescription
                ToastCenter.shared.show("音频加载失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func togglePlayPause() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
            persistProgress()
        } else {
            player.rate = playbackRate
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: target)
        currentTime = seconds
        updateNowPlayingInfo()
    }

    func setRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying { player?.rate = rate }
        updateNowPlayingInfo()
    }

    func stop() {
        persistProgress()
        teardownPlayer()
        currentNode = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.allowAirPlay, .allowBluetoothA2DP])
        try session.setActive(true)
    }

    private func setupPlayer(url: URL, resumeSeconds: Double) {
        teardownPlayer()
        let item = AVPlayerItem(url: url)
        let avPlayer = AVPlayer(playerItem: item)
        self.player = avPlayer

        if resumeSeconds > 3 {
            avPlayer.seek(to: CMTime(seconds: resumeSeconds, preferredTimescale: 600))
        }
        avPlayer.rate = playbackRate
        isPlaying = true

        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
                if let dur = self.player?.currentItem?.duration.seconds, dur.isFinite, dur > 0 {
                    self.duration = dur
                }
                self.updateNowPlayingInfo()
            }
        }

        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.updateNowPlayingInfo()
            }
        }
        updateNowPlayingInfo()
    }

    private func teardownPlayer() {
        if let obs = timeObserver {
            player?.removeTimeObserver(obs)
            timeObserver = nil
        }
        if let end = endObserver {
            NotificationCenter.default.removeObserver(end)
            endObserver = nil
        }
        player?.pause()
        player = nil
    }

    private func persistProgress() {
        guard let node = currentNode, currentTime > 2 else { return }
        let pos = currentTime
        Task { await DriveAPI.saveProgress(spaceId: node.spaceId, nodeId: node.id, type: "AUDIO", position: pos) }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isPlaying else { return }
                self.togglePlayPause()
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                self.togglePlayPause()
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: posEvent.positionTime) }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let node = currentNode else { return }
        let safeTitle = node.hidden ? "私密音频" : node.name
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: safeTitle,
            MPMediaItemPropertyArtist: node.hidden ? "挽月云盘" : (node.spaceName ?? "挽月云盘"),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? playbackRate : 0.0
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

/// 全局悬浮音频迷你条（支持点击展开全屏播放器）
struct FloatingAudioMiniBar: View {
    @State private var showFullPlayer = false

    var body: some View {
        let mgr = AudioPlayerManager.shared
        if let node = mgr.currentNode {
            HStack(spacing: 12) {
                Button { showFullPlayer = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "music.note")
                            .foregroundStyle(.pink)
                            .frame(width: 32, height: 32)
                            .background(.pink.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(node.hidden ? "私密音频" : node.name)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("\(CloudlaneFormatters.formatDuration(mgr.currentTime)) / \(CloudlaneFormatters.formatDuration(mgr.duration))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                Button { mgr.togglePlayPause() } label: {
                    Image(systemName: mgr.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                }
                Button { mgr.stop() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.1), radius: 10, y: 3)
            .padding(.horizontal, 12)
            .fullScreenCover(isPresented: $showFullPlayer) {
                NavigationStack {
                    AudioFullPlayerView(node: node)
                        .background(MoonlightPageBackground())
                    .moonHeader(node.hidden ? "私密音频" : node.name, back: false, leading: {
                            Button("收起") { showFullPlayer = false }
                        })
                }
                .previewSwipeDismiss { showFullPlayer = false }
            }
        }
    }
}
