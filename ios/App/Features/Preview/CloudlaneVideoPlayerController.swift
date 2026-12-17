import UIKit
import AVFoundation
import AVKit

/// 原生封装自定义视频播放器（基于 AVPlayerLayer + UIKit 磨砂玻璃控制层）
/// 保留 AVFoundation 硬件直解（含 .MOV / HEVC / HDR）与秒开起播能力，
/// 同时提供全套自定义网盘播放器交互：倍速菜单、长按 2.0x、双击快进/快退、
/// 滑动进度/亮度/音量、锁屏防误触、画中画、比例切换、跨端续播跳转与流畅/原画切换。
final class CloudlaneVideoPlayerController: UIViewController, UIGestureRecognizerDelegate, AVPictureInPictureControllerDelegate {
    var onFinish: (([String: Any]) -> Void)?
    var onClose: (() -> Void)?
    var onFileActions: (() -> Void)?
    private let fileButton = UIButton(type: .system)
    var videoTitle: String = ""
    var requestedRate: Float = 1.0
    var initialStartPosition: Double = 0.0
    var resumePromptPosition: Double = 0.0
    var previewSource: (URL, String)?
    var originalSource: (URL, String)?

    private var player: AVPlayer?
    private var playerLayer: AVPlayerLayer?
    private var pipController: AVPictureInPictureController?
    private static var activePiPController: CloudlaneVideoPlayerController?
    private var isInPiP = false
    private var isRestoringFromPiP = false
    private weak var presenterForPiP: UIViewController?

    private var finished = false
    private var didReachEnd = false
    private var hasTriggeredInitialPlay = false
    private var userPaused = false
    private var playingOriginal = false
    private var isBoosting = false
    private var preBoostRate: Float = 1.0
    private var isScrubbing = false
    private var isSeeking = false
    private var seekGeneration = 0
    private var lastSliderTarget: Double?
    private var isControlsVisible = true
    private var isLocked = false
    private var isFillAspect = false
    private var isLandscapeLocked = false
    private var playbackErrorMessage: String?

    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var stallObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var bufferObservation: NSKeyValueObservation?
    private var keepUpObservation: NSKeyValueObservation?
    private var pipPossibleObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private var hideControlsWork: DispatchWorkItem?
    private var resumeAutoHideWork: DispatchWorkItem?
    private var hudAutoHideWork: DispatchWorkItem?

    // Gesture state
    private enum PanMode { case none, seek, brightness, volume }
    private var panMode: PanMode = .none
    private var panStartPoint: CGPoint = .zero
    private var panStartTime: Double = 0
    private var panTargetTime: Double = 0
    private var panStartBrightness: CGFloat = 0.5
    private var panStartVolume: Float = 1.0

    // UI elements
    private let videoContainer = UIView()
    private let topGradientLayer = CAGradientLayer()
    private let bottomGradientLayer = CAGradientLayer()
    private let topBar = UIView()
    private let bottomBar = UIView()
    private let titleLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let pipButton = UIButton(type: .system)
    private let aspectButton = UIButton(type: .system)
    private let lockButton = UIButton(type: .system)
    private let unlockFloatingButton = UIButton(type: .system)

    private let centerControlsStack = UIStackView()
    private let centerPlayButton = UIButton(type: .system)
    private let centerRewindButton = UIButton(type: .system)
    private let centerForwardButton = UIButton(type: .system)
    private let loadingIndicator = UIActivityIndicatorView(style: .large)

    private let bottomPlayButton = UIButton(type: .system)
    private let currentTimeLabel = UILabel()
    private let durationLabel = UILabel()
    private let progressContainer = UIView()
    private let trackBgView = UIView()
    private let bufferedTrackView = UIView()
    private var bufferedWidthConstraint: NSLayoutConstraint?
    private let scrubSlider = UISlider()
    private let qualityButton = UIButton(type: .system)
    private let speedButton = UIButton(type: .system)
    private let muteButton = UIButton(type: .system)
    private let rotateButton = UIButton(type: .system)

    private let hudPill = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let hudLabel = UILabel()
    private let boostBadge = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private var resumePill: UIVisualEffectView?

    private let errorCard = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let errorDetailLabel = UILabel()

    static func makePlayerItem(url: URL, mimeType: String, initialBuffer: TimeInterval) -> AVPlayerItem {
        var assetOptions: [String: Any] = [:]
        if !mimeType.isEmpty {
            assetOptions["AVURLAssetOutOfBandMIMETypeKey"] = mimeType
        }
        let asset = AVURLAsset(url: url, options: assetOptions.isEmpty ? nil : assetOptions)
        let item = AVPlayerItem(asset: asset)
        // 低起播缓冲（2s）避免大视频在可播状态下死等囤满几十 MB，起播后再动态放大到 10s
        item.preferredForwardBufferDuration = initialBuffer
        return item
    }

    func attachPlayer(_ player: AVPlayer) {
        self.player = player
    }

    override var prefersStatusBarHidden: Bool {
        return !isControlsVisible
    }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        return .lightContent
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        return isLandscapeLocked ? .landscape : .allButUpsideDown
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        UIApplication.shared.isIdleTimerDisabled = true
        // 显式激活 playback 音频会话，确保画中画（PiP）与后台音频正常可用
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        setupVideoLayer()
        setupChromeUI()
        setupGestures()
        setupPiP()
        bindPlayerObservers()
        scheduleHideControls()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        playerLayer?.frame = videoContainer.bounds
        topGradientLayer.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: view.safeAreaInsets.top + 88)
        bottomGradientLayer.frame = CGRect(x: 0, y: view.bounds.height - (view.safeAreaInsets.bottom + 140), width: view.bounds.width, height: view.safeAreaInsets.bottom + 140)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if !isInPiP && (isBeingDismissed || isMovingFromParent) {
            completeIfNeeded()
        }
    }

    // MARK: - Playback Lifecycle

    func beginInitialPlayback() {
        guard let player = player else { return }
        userPaused = false
        if initialStartPosition > 0.5 {
            let target = CMTime(seconds: initialStartPosition, preferredTimescale: 600)
            let tol = CMTime(seconds: 0.5, preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.tryStartImmediately()
                }
            }
        } else {
            player.play()
            tryStartImmediately()
        }
    }

    private func bindPlayerObservers() {
        guard let player = player else { return }
        if let item = player.currentItem {
            observeItem(item)
        }
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new, .initial]) { [weak self] p, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let playing = p.timeControlStatus == .playing
                let waiting = p.timeControlStatus == .waitingToPlayAtSpecifiedRate
                self.updatePlayPauseIcons(isPlaying: playing || waiting)
                if waiting && !self.isScrubbing {
                    self.loadingIndicator.startAnimating()
                } else {
                    self.loadingIndicator.stopAnimating()
                }
                if playing {
                    self.errorCard.isHidden = true
                    if !self.isScrubbing && self.panMode == .none {
                        self.hideHud()
                    }
                    if let currentItem = p.currentItem, currentItem.preferredForwardBufferDuration < 10.0 {
                        currentItem.preferredForwardBufferDuration = 10.0
                    }
                    self.scheduleHideControls()
                }
            }
        }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self = self, !self.isScrubbing, !self.isSeeking, self.panMode != .seek else { return }
            let sec = CMTimeGetSeconds(time)
            let dur = self.currentDurationSeconds()
            if sec.isFinite && sec >= 0 {
                self.currentTimeLabel.text = Self.formatTime(sec)
                if dur > 0 {
                    self.durationLabel.text = Self.formatTime(dur)
                    self.scrubSlider.value = Float(min(1.0, max(0.0, sec / dur)))
                }
            }
        }
    }

    private func observeItem(_ item: AVPlayerItem) {
        statusObservation?.invalidate()
        bufferObservation?.invalidate()
        keepUpObservation?.invalidate()
        if let obs = endObserver { NotificationCenter.default.removeObserver(obs); endObserver = nil }
        if let obs = failObserver { NotificationCenter.default.removeObserver(obs); failObserver = nil }
        if let obs = stallObserver { NotificationCenter.default.removeObserver(obs); stallObserver = nil }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.didReachEnd = true
            self.setControlsVisible(true, autoHide: false)
            self.updatePlayPauseIcons(isPlaying: false)
        }
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            guard let self = self else { return }
            let msg: String
            if let err = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError {
                msg = err.localizedDescription
            } else {
                msg = "视频播放中断，请检查网络后重试"
            }
            self.showPlaybackError(msg)
        }
        stallObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, !self.userPaused, !self.isScrubbing, !self.didReachEnd else { return }
            self.loadingIndicator.startAnimating()
            if let current = self.player?.currentItem {
                self.tryResumeIfBuffered(for: current)
            }
        }
        statusObservation = item.observe(\.status, options: [.new, .initial]) { [weak self] observed, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if observed.status == .readyToPlay {
                    let dur = CMTimeGetSeconds(observed.duration)
                    if dur.isFinite && dur > 0 {
                        self.durationLabel.text = Self.formatTime(dur)
                    }
                    self.tryStartImmediately()
                    self.maybeShowResumePill(for: observed)
                } else if observed.status == .failed {
                    let logComment = observed.errorLog()?.events.last?.errorComment
                    let msg = observed.error?.localizedDescription ?? logComment ?? "无法加载该视频，请检查网络后重试"
                    self.showPlaybackError(msg)
                }
            }
        }
        keepUpObservation = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] observed, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if observed.isPlaybackLikelyToKeepUp {
                    self.tryResumeIfBuffered(for: observed)
                }
            }
        }
        bufferObservation = item.observe(\.loadedTimeRanges, options: [.new]) { [weak self] observed, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.updateBufferedProgress(for: observed)
                if !self.hasTriggeredInitialPlay && observed.status == .readyToPlay {
                    if self.bufferedAheadSeconds(observed) >= 0.8 || observed.isPlaybackLikelyToKeepUp {
                        self.tryStartImmediately()
                    }
                } else {
                    self.tryResumeIfBuffered(for: observed)
                }
            }
        }
    }

    private func tryResumeIfBuffered(for item: AVPlayerItem) {
        guard !finished, !userPaused, !isScrubbing, !didReachEnd else { return }
        guard let player = player, player.currentItem === item, item.status == .readyToPlay else { return }
        guard player.timeControlStatus != .playing else { return }
        // 中途缓冲枯竭卡顿后，一旦已有 >= 2s 缓冲或系统判定可流畅续播，立刻自动恢复播放，无需手动暂停再点播放
        if item.isPlaybackLikelyToKeepUp || bufferedAheadSeconds(item) >= 2.0 {
            hasTriggeredInitialPlay = true
            let rate = isBoosting ? 2.0 : requestedRate
            player.playImmediately(atRate: rate)
        }
    }

    private func bufferedAheadSeconds(_ item: AVPlayerItem) -> Double {
        let now = CMTimeGetSeconds(item.currentTime())
        guard now.isFinite else { return 0 }
        for val in item.loadedTimeRanges {
            let range = val.timeRangeValue
            let start = CMTimeGetSeconds(range.start)
            let end = start + CMTimeGetSeconds(range.duration)
            if start <= now + 0.5 && end > now {
                return max(0, end - now)
            }
        }
        return 0
    }

    private func updateBufferedProgress(for item: AVPlayerItem) {
        let dur = CMTimeGetSeconds(item.duration)
        guard dur.isFinite, dur > 0 else { return }
        let now = CMTimeGetSeconds(item.currentTime())
        var bestEnd = 0.0
        for val in item.loadedTimeRanges {
            let range = val.timeRangeValue
            let start = CMTimeGetSeconds(range.start)
            let end = start + CMTimeGetSeconds(range.duration)
            if start <= now + 0.5 && end >= now {
                bestEnd = max(bestEnd, end)
            } else {
                bestEnd = max(bestEnd, end)
            }
        }
        let ratio = CGFloat(min(1.0, max(0.0, bestEnd / dur)))
        bufferedWidthConstraint?.isActive = false
        bufferedWidthConstraint = bufferedTrackView.widthAnchor.constraint(equalTo: trackBgView.widthAnchor, multiplier: max(0.001, ratio))
        bufferedWidthConstraint?.isActive = true
    }

    private func tryStartImmediately() {
        guard !finished, let player = player, let item = player.currentItem else { return }
        guard item.status == .readyToPlay else { return }
        if !hasTriggeredInitialPlay {
            let buffered = bufferedAheadSeconds(item)
            if buffered >= 0.8 || item.isPlaybackLikelyToKeepUp {
                hasTriggeredInitialPlay = true
                player.playImmediately(atRate: requestedRate)
            } else if player.timeControlStatus == .paused {
                player.play()
            }
        } else if requestedRate != 1.0 && player.timeControlStatus == .playing && !isBoosting {
            player.rate = requestedRate
        }
    }

    private func currentDurationSeconds() -> Double {
        guard let item = player?.currentItem else { return 0 }
        let dur = CMTimeGetSeconds(item.duration)
        return (dur.isFinite && dur > 0) ? dur : 0
    }

    private func seekFast(to seconds: Double, autoPlay: Bool) {
        guard let player = player else { return }
        let dur = currentDurationSeconds()
        let clamped = dur > 0 ? min(dur, max(0, seconds)) : max(0, seconds)
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        let tol = CMTime(seconds: 0.5, preferredTimescale: 600)
        seekGeneration += 1
        let gen = seekGeneration
        isSeeking = true
        currentTimeLabel.text = Self.formatTime(clamped)
        if dur > 0 {
            scrubSlider.value = Float(clamped / dur)
        }
        if autoPlay {
            userPaused = false
        }
        player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] completed in
            DispatchQueue.main.async {
                guard let self = self, self.seekGeneration == gen else { return }
                self.isSeeking = false
                guard let p = self.player else { return }
                if completed && autoPlay {
                    p.playImmediately(atRate: self.isBoosting ? 2.0 : self.requestedRate)
                }
            }
        }
    }

    // MARK: - UI Construction

    private func setupVideoLayer() {
        videoContainer.translatesAutoresizingMaskIntoConstraints = false
        videoContainer.backgroundColor = .black
        view.addSubview(videoContainer)
        NSLayoutConstraint.activate([
            videoContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            videoContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            videoContainer.topAnchor.constraint(equalTo: view.topAnchor),
            videoContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        videoContainer.layer.addSublayer(layer)
        self.playerLayer = layer
    }

    private func setupPiP() {
        guard let layer = playerLayer, AVPictureInPictureController.isPictureInPictureSupported() else {
            pipButton.isHidden = true
            return
        }
        let pip = AVPictureInPictureController(playerLayer: layer)
        pip?.delegate = self
        if #available(iOS 14.2, *) {
            pip?.canStartPictureInPictureAutomaticallyFromInline = true
        }
        self.pipController = pip
        pipButton.isHidden = false
        pipButton.alpha = (pip?.isPictureInPicturePossible == true) ? 1.0 : 0.55
        pipPossibleObservation = pip?.observe(\.isPictureInPicturePossible, options: [.new, .initial]) { [weak self] ctrl, _ in
            DispatchQueue.main.async {
                self?.pipButton.alpha = ctrl.isPictureInPicturePossible ? 1.0 : 0.55
            }
        }
    }

    private func setupChromeUI() {
        // Gradients
        topGradientLayer.colors = [UIColor.black.withAlphaComponent(0.75).cgColor, UIColor.clear.cgColor]
        bottomGradientLayer.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.82).cgColor]
        view.layer.addSublayer(topGradientLayer)
        view.layer.addSublayer(bottomGradientLayer)

        // Top Bar
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)
        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            topBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            topBar.heightAnchor.constraint(equalToConstant: 44),
        ])

        configureIconButton(closeButton, symbol: "xmark", pointSize: 17)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = videoTitle
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingMiddle

        configureIconButton(pipButton, symbol: "pip.enter", pointSize: 17)
        pipButton.addTarget(self, action: #selector(pipTapped), for: .touchUpInside)

        configureIconButton(aspectButton, symbol: "arrow.up.left.and.arrow.down.right", pointSize: 16)
        aspectButton.addTarget(self, action: #selector(aspectTapped), for: .touchUpInside)

        configureIconButton(lockButton, symbol: "lock.open", pointSize: 16)
        lockButton.addTarget(self, action: #selector(lockTapped), for: .touchUpInside)

        configureIconButton(fileButton, symbol: "ellipsis", pointSize: 18)
        fileButton.addTarget(self, action: #selector(showFileActions), for: .touchUpInside)
        fileButton.isHidden = onFileActions == nil
        fileButton.accessibilityLabel = "文件操作"
        closeButton.accessibilityLabel = "关闭"
        pipButton.accessibilityLabel = "画中画"
        aspectButton.accessibilityLabel = "切换画面比例"
        lockButton.accessibilityLabel = "锁定或解锁"
        let topStack = UIStackView(arrangedSubviews: [closeButton, titleLabel, pipButton, aspectButton, lockButton, fileButton])
        topStack.translatesAutoresizingMaskIntoConstraints = false
        topStack.axis = .horizontal
        topStack.alignment = .center
        topStack.spacing = 2
        topBar.addSubview(topStack)
        NSLayoutConstraint.activate([
            topStack.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            topStack.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            topStack.topAnchor.constraint(equalTo: topBar.topAnchor),
            topStack.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            ])
            for button in [closeButton, pipButton, aspectButton, lockButton, fileButton] {
                let width = button.widthAnchor.constraint(equalToConstant: 44)
                width.priority = .defaultHigh
                width.isActive = true
                button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            }

        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // Floating unlock button (shown only when locked)
        configureIconButton(unlockFloatingButton, symbol: "lock.fill", pointSize: 18)
        unlockFloatingButton.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        unlockFloatingButton.layer.cornerRadius = 22
        unlockFloatingButton.layer.borderWidth = 0.5
        unlockFloatingButton.layer.borderColor = UIColor.white.withAlphaComponent(0.2).cgColor
        unlockFloatingButton.isHidden = true
        unlockFloatingButton.addTarget(self, action: #selector(lockTapped), for: .touchUpInside)
        view.addSubview(unlockFloatingButton)
        NSLayoutConstraint.activate([
            unlockFloatingButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 18),
            unlockFloatingButton.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            unlockFloatingButton.widthAnchor.constraint(equalToConstant: 44),
            unlockFloatingButton.heightAnchor.constraint(equalToConstant: 44),
        ])

        // Center Controls & Loading Indicator
        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        loadingIndicator.color = .white
        loadingIndicator.hidesWhenStopped = true
        view.addSubview(loadingIndicator)
        NSLayoutConstraint.activate([
            loadingIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])

        configureCircleButton(centerRewindButton, symbol: "gobackward.10", size: 48, iconSize: 20)
        centerRewindButton.addTarget(self, action: #selector(rewindTapped), for: .touchUpInside)

        configureCircleButton(centerPlayButton, symbol: "pause.fill", size: 64, iconSize: 28)
        centerPlayButton.addTarget(self, action: #selector(playPauseTapped), for: .touchUpInside)

        configureCircleButton(centerForwardButton, symbol: "goforward.10", size: 48, iconSize: 20)
        centerForwardButton.addTarget(self, action: #selector(forwardTapped), for: .touchUpInside)

        centerControlsStack.translatesAutoresizingMaskIntoConstraints = false
        centerControlsStack.axis = .horizontal
        centerControlsStack.alignment = .center
        centerControlsStack.spacing = 32
        centerControlsStack.addArrangedSubview(centerRewindButton)
        centerControlsStack.addArrangedSubview(centerPlayButton)
        centerControlsStack.addArrangedSubview(centerForwardButton)
        view.addSubview(centerControlsStack)
        NSLayoutConstraint.activate([
            centerControlsStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            centerControlsStack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])

        // Bottom Bar
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomBar)
        NSLayoutConstraint.activate([
            bottomBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            bottomBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            bottomBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
        ])

        // Progress Track + Slider
        progressContainer.translatesAutoresizingMaskIntoConstraints = false
        trackBgView.translatesAutoresizingMaskIntoConstraints = false
        trackBgView.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        trackBgView.layer.cornerRadius = 2

        bufferedTrackView.translatesAutoresizingMaskIntoConstraints = false
        bufferedTrackView.backgroundColor = UIColor.white.withAlphaComponent(0.45)
        bufferedTrackView.layer.cornerRadius = 2

        scrubSlider.translatesAutoresizingMaskIntoConstraints = false
        scrubSlider.minimumValue = 0
        scrubSlider.maximumValue = 1
        scrubSlider.minimumTrackTintColor = .white
        scrubSlider.maximumTrackTintColor = .clear
        scrubSlider.setThumbImage(Self.makeThumbImage(diameter: 14), for: .normal)
        scrubSlider.setThumbImage(Self.makeThumbImage(diameter: 18), for: .highlighted)
        scrubSlider.addTarget(self, action: #selector(sliderTouchDown), for: .touchDown)
        scrubSlider.addTarget(self, action: #selector(sliderValueChanged), for: .valueChanged)
        scrubSlider.addTarget(self, action: #selector(sliderTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        progressContainer.addSubview(trackBgView)
        progressContainer.addSubview(bufferedTrackView)
        progressContainer.addSubview(scrubSlider)
        let initBufWidth = bufferedTrackView.widthAnchor.constraint(equalTo: trackBgView.widthAnchor, multiplier: 0.001)
        self.bufferedWidthConstraint = initBufWidth
        NSLayoutConstraint.activate([
            progressContainer.heightAnchor.constraint(equalToConstant: 32),
            trackBgView.leadingAnchor.constraint(equalTo: progressContainer.leadingAnchor),
            trackBgView.trailingAnchor.constraint(equalTo: progressContainer.trailingAnchor),
            trackBgView.centerYAnchor.constraint(equalTo: progressContainer.centerYAnchor),
            trackBgView.heightAnchor.constraint(equalToConstant: 4),
            bufferedTrackView.leadingAnchor.constraint(equalTo: trackBgView.leadingAnchor),
            bufferedTrackView.centerYAnchor.constraint(equalTo: trackBgView.centerYAnchor),
            bufferedTrackView.heightAnchor.constraint(equalToConstant: 4),
            initBufWidth,
            scrubSlider.leadingAnchor.constraint(equalTo: progressContainer.leadingAnchor),
            scrubSlider.trailingAnchor.constraint(equalTo: progressContainer.trailingAnchor),
            scrubSlider.centerYAnchor.constraint(equalTo: progressContainer.centerYAnchor),
        ])

        // Bottom Actions Row
        configureIconButton(bottomPlayButton, symbol: "pause.fill", pointSize: 18)
        bottomPlayButton.addTarget(self, action: #selector(playPauseTapped), for: .touchUpInside)

        currentTimeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        currentTimeLabel.textColor = .white
        currentTimeLabel.text = "00:00"

        let slashLabel = UILabel()
        slashLabel.font = .systemFont(ofSize: 11)
        slashLabel.textColor = UIColor.white.withAlphaComponent(0.5)
        slashLabel.text = "/"

        durationLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        durationLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        durationLabel.text = "00:00"

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        configurePillButton(qualityButton, title: "流畅")
        qualityButton.isHidden = (originalSource == nil)
        qualityButton.addTarget(self, action: #selector(toggleQualityTapped), for: .touchUpInside)

        configurePillButton(speedButton, title: formatSpeedLabel(requestedRate))
        speedButton.addTarget(self, action: #selector(showSpeedChoices), for: .touchUpInside)

        configureIconButton(muteButton, symbol: "speaker.wave.2.fill", pointSize: 16)
        muteButton.addTarget(self, action: #selector(muteTapped), for: .touchUpInside)

        configureIconButton(rotateButton, symbol: "rotate.right", pointSize: 16)
        rotateButton.addTarget(self, action: #selector(rotateTapped), for: .touchUpInside)

        let controlsRow = UIStackView(arrangedSubviews: [
            bottomPlayButton, currentTimeLabel, slashLabel, durationLabel, spacer,
            qualityButton, speedButton, muteButton, rotateButton
        ])
        controlsRow.translatesAutoresizingMaskIntoConstraints = false
        controlsRow.axis = .horizontal
        controlsRow.alignment = .center
        controlsRow.spacing = 8

        let bottomStack = UIStackView(arrangedSubviews: [progressContainer, controlsRow])
        bottomStack.translatesAutoresizingMaskIntoConstraints = false
        bottomStack.axis = .vertical
        bottomStack.spacing = 4
        bottomBar.addSubview(bottomStack)
        NSLayoutConstraint.activate([
            bottomStack.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            bottomStack.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),
            bottomStack.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            bottomStack.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor),
            bottomPlayButton.widthAnchor.constraint(equalToConstant: 36),
            bottomPlayButton.heightAnchor.constraint(equalToConstant: 36),
            muteButton.widthAnchor.constraint(equalToConstant: 36),
            muteButton.heightAnchor.constraint(equalToConstant: 36),
            rotateButton.widthAnchor.constraint(equalToConstant: 36),
            rotateButton.heightAnchor.constraint(equalToConstant: 36),
        ])

        // 2.0x Boost Pill
        styleBlurPill(boostBadge)
        boostBadge.isUserInteractionEnabled = false
        boostBadge.alpha = 0
        let boostLabel = UILabel()
        boostLabel.text = "2.0x 倍速播放中"
        boostLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        boostLabel.textColor = .white
        boostLabel.translatesAutoresizingMaskIntoConstraints = false
        boostBadge.contentView.addSubview(boostLabel)
        NSLayoutConstraint.activate([
            boostLabel.leadingAnchor.constraint(equalTo: boostBadge.contentView.leadingAnchor, constant: 14),
            boostLabel.trailingAnchor.constraint(equalTo: boostBadge.contentView.trailingAnchor, constant: -14),
            boostLabel.topAnchor.constraint(equalTo: boostBadge.contentView.topAnchor, constant: 7),
            boostLabel.bottomAnchor.constraint(equalTo: boostBadge.contentView.bottomAnchor, constant: -7),
        ])
        view.addSubview(boostBadge)
        NSLayoutConstraint.activate([
            boostBadge.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            boostBadge.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 56),
        ])

        // Center HUD Pill (seek / brightness / volume / ±10s)
        styleBlurPill(hudPill)
        hudPill.isUserInteractionEnabled = false
        hudPill.alpha = 0
        hudLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        hudLabel.textColor = .white
        hudLabel.textAlignment = .center
        hudLabel.translatesAutoresizingMaskIntoConstraints = false
        hudPill.contentView.addSubview(hudLabel)
        NSLayoutConstraint.activate([
            hudLabel.leadingAnchor.constraint(equalTo: hudPill.contentView.leadingAnchor, constant: 16),
            hudLabel.trailingAnchor.constraint(equalTo: hudPill.contentView.trailingAnchor, constant: -16),
            hudLabel.topAnchor.constraint(equalTo: hudPill.contentView.topAnchor, constant: 10),
            hudLabel.bottomAnchor.constraint(equalTo: hudPill.contentView.bottomAnchor, constant: -10),
        ])
        view.addSubview(hudPill)
        NSLayoutConstraint.activate([
            hudPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hudPill.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -72),
        ])

        // Error Card
        errorCard.translatesAutoresizingMaskIntoConstraints = false
        errorCard.layer.cornerRadius = 22
        errorCard.clipsToBounds = true
        errorCard.layer.borderWidth = 0.5
        errorCard.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        errorCard.isHidden = true

        let errTitle = UILabel()
        errTitle.text = "视频加载失败"
        errTitle.font = .systemFont(ofSize: 16, weight: .semibold)
        errTitle.textColor = .white
        errTitle.textAlignment = .center

        errorDetailLabel.font = .systemFont(ofSize: 13)
        errorDetailLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        errorDetailLabel.textAlignment = .center
        errorDetailLabel.numberOfLines = 3

        let retryBtn = UIButton(type: .system)
        retryBtn.setTitle("重新加载", for: .normal)
        retryBtn.setTitleColor(.white, for: .normal)
        retryBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        retryBtn.backgroundColor = .systemBlue
        retryBtn.layer.cornerRadius = 18
        retryBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        retryBtn.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)

        let closeErrBtn = UIButton(type: .system)
        closeErrBtn.setTitle("关闭", for: .normal)
        closeErrBtn.setTitleColor(UIColor.white.withAlphaComponent(0.8), for: .normal)
        closeErrBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        closeErrBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        let errStack = UIStackView(arrangedSubviews: [errTitle, errorDetailLabel, retryBtn, closeErrBtn])
        errStack.translatesAutoresizingMaskIntoConstraints = false
        errStack.axis = .vertical
        errStack.spacing = 12
        errorCard.contentView.addSubview(errStack)
        view.addSubview(errorCard)
        NSLayoutConstraint.activate([
            errStack.leadingAnchor.constraint(equalTo: errorCard.contentView.leadingAnchor, constant: 20),
            errStack.trailingAnchor.constraint(equalTo: errorCard.contentView.trailingAnchor, constant: -20),
            errStack.topAnchor.constraint(equalTo: errorCard.contentView.topAnchor, constant: 20),
            errStack.bottomAnchor.constraint(equalTo: errorCard.contentView.bottomAnchor, constant: -16),
            errorCard.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            errorCard.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorCard.widthAnchor.constraint(equalToConstant: 280),
        ])
    }

    private func setupGestures() {
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        singleTap.delegate = self

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.delegate = self

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self

        videoContainer.addGestureRecognizer(singleTap)
        videoContainer.addGestureRecognizer(doubleTap)
        videoContainer.addGestureRecognizer(longPress)
        videoContainer.addGestureRecognizer(pan)
    }

    // MARK: - Controls & Actions

    @objc private func showSpeedChoices() {
        let cover = UIControl()
        cover.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        cover.frame = view.bounds
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.addAction(UIAction { [weak cover] _ in cover?.removeFromSuperview() }, for: .touchUpInside)
        let panel = UIStackView()
        panel.axis = .vertical
        panel.backgroundColor = UIColor(white: 0.12, alpha: 0.98)
        panel.layer.cornerRadius = 24
        panel.isLayoutMarginsRelativeArrangement = true
        panel.layoutMargins = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        panel.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(panel)
        view.addSubview(cover)
        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            panel.widthAnchor.constraint(equalToConstant: 288),
            panel.bottomAnchor.constraint(equalTo: cover.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        ])
        for rates: [Float] in [[0.5, 0.75, 1], [1.25, 1.5, 2]] {
            let row = UIStackView()
            row.distribution = .fillEqually
            for rate in rates {
                let title = formatSpeedLabel(rate)
                let button = UIButton(type: .system)
                button.setTitle(title, for: .normal)
                button.tintColor = abs(rate - requestedRate) < 0.01 ? .systemTeal : .white
                button.heightAnchor.constraint(equalToConstant: 48).isActive = true
                button.addAction(UIAction { [weak self, weak cover] _ in
                    cover?.removeFromSuperview()
                    guard let self else { return }
                    self.requestedRate = rate
                    self.speedButton.setTitle(title, for: .normal)
                    if let player = self.player, player.timeControlStatus == .playing { player.rate = rate }
                    self.showHud("倍速 \(title)")
                    self.scheduleHideControls()
                }, for: .touchUpInside)
                row.addArrangedSubview(button)
            }
            panel.addArrangedSubview(row)
        }
    }

    private func formatSpeedLabel(_ rate: Float) -> String {
        return rate == floor(rate) ? String(format: "%.0fx", rate) : "\(rate)x"
    }

    private func updatePlayPauseIcons(isPlaying: Bool) {
        let symbol = isPlaying ? "pause.fill" : "play.fill"
        centerPlayButton.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold)), for: .normal)
        bottomPlayButton.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)), for: .normal)
    }

    private func setControlsVisible(_ visible: Bool, autoHide: Bool = true) {
        hideControlsWork?.cancel()
        hideControlsWork = nil
        isControlsVisible = visible
        let alpha: CGFloat = (visible && !isLocked) ? 1.0 : 0.0
        UIView.animate(withDuration: 0.2) {
            self.topBar.alpha = alpha
            self.bottomBar.alpha = alpha
            self.centerControlsStack.alpha = alpha
            self.topGradientLayer.opacity = Float(alpha)
            self.bottomGradientLayer.opacity = Float(alpha)
            if self.isLocked {
                self.unlockFloatingButton.isHidden = false
                self.unlockFloatingButton.alpha = visible ? 1.0 : 0.0
            } else {
                self.unlockFloatingButton.alpha = 0.0
                self.unlockFloatingButton.isHidden = true
            }
            self.setNeedsStatusBarAppearanceUpdate()
        }
        if visible && autoHide {
            scheduleHideControls()
        }
    }

    private func scheduleHideControls() {
        hideControlsWork?.cancel()
        guard let p = player, p.timeControlStatus == .playing, !isScrubbing else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.setControlsVisible(false, autoHide: false)
        }
        hideControlsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    private func hideHud() {
        hudAutoHideWork?.cancel()
        hudAutoHideWork = nil
        hudPill.layer.removeAllAnimations()
        UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.hudPill.alpha = 0.0
        }
    }

    private func showHud(_ text: String, autoHide: Bool = true) {
        hudAutoHideWork?.cancel()
        hudAutoHideWork = nil
        hudLabel.text = text
        hudPill.layer.removeAllAnimations()
        UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.hudPill.alpha = 1.0
        }
        let delay: TimeInterval = autoHide ? 1.0 : 1.8
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if autoHide || (!self.isScrubbing && self.panMode == .none) {
                self.hideHud()
            }
        }
        hudAutoHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func showPlaybackError(_ message: String) {
        playbackErrorMessage = message
        loadingIndicator.stopAnimating()
        errorDetailLabel.text = message
        errorCard.isHidden = false
        setControlsVisible(true, autoHide: false)
    }

    @objc private func showFileActions() {
        onFileActions?()
    }

    func detachFromPreview() {
        guard !isInPiP else { return }
        completeIfNeeded()
    }

    @objc private func closeTapped() {
        if let onClose, parent != nil { onClose() }
        else { dismiss(animated: true) }
    }

    @objc private func pipTapped() {
        guard let pip = pipController else {
            showHud("当前设备不支持画中画")
            return
        }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
            return
        }
        guard pip.isPictureInPicturePossible else {
            showHud("视频加载中，请稍候再试")
            return
        }
        presenterForPiP = presentingViewController
        Self.activePiPController = self
        pip.startPictureInPicture()
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        isInPiP = true
        Self.activePiPController = self
        if presentingViewController != nil {
            dismiss(animated: true)
        }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        isInPiP = false
        Self.activePiPController = nil
        showHud("无法开启画中画")
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        isRestoringFromPiP = true
        let host = presenterForPiP ?? UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }
            .first
        guard let hostVC = host, presentingViewController == nil else {
            completionHandler(true)
            return
        }
        var top: UIViewController = hostVC
        while let presented = top.presentedViewController {
            top = presented
        }
        top.present(self, animated: true) {
            completionHandler(true)
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        let restored = isRestoringFromPiP || presentingViewController != nil
        isInPiP = false
        isRestoringFromPiP = false
        if Self.activePiPController === self {
            Self.activePiPController = nil
        }
        if !restored {
            completeIfNeeded()
        }
    }

    @objc private func aspectTapped() {
        isFillAspect.toggle()
        playerLayer?.videoGravity = isFillAspect ? .resizeAspectFill : .resizeAspect
        let icon = isFillAspect ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        aspectButton.setImage(UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)), for: .normal)
        showHud(isFillAspect ? "铺满画面" : "原始比例")
        scheduleHideControls()
    }

    @objc private func lockTapped() {
        isLocked.toggle()
        setControlsVisible(true, autoHide: true)
        showHud(isLocked ? "已锁定屏幕" : "已解锁屏幕")
    }

    @objc private func playPauseTapped() {
        guard let player = player else { return }
        if didReachEnd {
            didReachEnd = false
            seekFast(to: 0, autoPlay: true)
            return
        }
        if player.timeControlStatus == .paused {
            userPaused = false
            player.playImmediately(atRate: requestedRate)
            scheduleHideControls()
        } else {
            userPaused = true
            player.pause()
            setControlsVisible(true, autoHide: false)
        }
    }

    @objc private func rewindTapped() {
        let now = player.map { CMTimeGetSeconds($0.currentTime()) } ?? 0
        seekFast(to: max(0, (now.isFinite ? now : 0) - 10), autoPlay: player?.timeControlStatus != .paused)
        showHud("快退 10 秒")
        scheduleHideControls()
    }

    @objc private func forwardTapped() {
        let now = player.map { CMTimeGetSeconds($0.currentTime()) } ?? 0
        seekFast(to: (now.isFinite ? now : 0) + 10, autoPlay: player?.timeControlStatus != .paused)
        showHud("快进 10 秒")
        scheduleHideControls()
    }

    @objc private func muteTapped() {
        guard let player = player else { return }
        player.isMuted.toggle()
        let icon = player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        muteButton.setImage(UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)), for: .normal)
        showHud(player.isMuted ? "已静音" : "已取消静音")
        scheduleHideControls()
    }

    @objc private func rotateTapped() {
        isLandscapeLocked.toggle()
        if #available(iOS 16.0, *) {
            setNeedsUpdateOfSupportedInterfaceOrientations()
            let mask: UIInterfaceOrientationMask = isLandscapeLocked ? .landscapeRight : .portrait
            view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        }
        scheduleHideControls()
    }

    @objc private func retryTapped() {
        guard let player = player else { return }
        let source = playingOriginal ? (originalSource ?? previewSource) : previewSource
        guard let src = source else { return }
        playbackErrorMessage = nil
        errorCard.isHidden = true
        loadingIndicator.startAnimating()
        hasTriggeredInitialPlay = false
        userPaused = false
        let newItem = Self.makePlayerItem(url: src.0, mimeType: src.1, initialBuffer: 2.0)
        player.replaceCurrentItem(with: newItem)
        observeItem(newItem)
        player.play()
    }

    @objc private func sliderTouchDown() {
        isScrubbing = true
        lastSliderTarget = nil
        hideControlsWork?.cancel()
    }

    @objc private func sliderValueChanged() {
        guard isScrubbing else {
            hideHud()
            return
        }
        let dur = currentDurationSeconds()
        if dur > 0 {
            let target = Double(scrubSlider.value) * dur
            lastSliderTarget = target
            currentTimeLabel.text = Self.formatTime(target)
            showHud("\(Self.formatTime(target)) / \(Self.formatTime(dur))", autoHide: false)
        }
    }

    @objc private func sliderTouchUp() {
        let dur = currentDurationSeconds()
        let target = lastSliderTarget ?? (dur > 0 ? Double(scrubSlider.value) * dur : nil)
        lastSliderTarget = nil
        isScrubbing = false
        hideHud()
        if let target = target, dur > 0 {
            seekFast(to: target, autoPlay: !userPaused)
        }
        scheduleHideControls()
    }

    @objc private func toggleQualityTapped() {
        guard let player = player, let preview = previewSource, let original = originalSource else { return }
        let currentSec = CMTimeGetSeconds(player.currentTime())
        let resumeAt = (currentSec.isFinite && currentSec > 0) ? currentSec : 0
        playingOriginal.toggle()
        qualityButton.setTitle(playingOriginal ? "原画" : "流畅", for: .normal)
        showHud(playingOriginal ? "已切换至原画" : "已切换至流畅")
        let source = playingOriginal ? original : preview
        hasTriggeredInitialPlay = false
        userPaused = false
        let newItem = Self.makePlayerItem(url: source.0, mimeType: source.1, initialBuffer: 2.0)
        player.replaceCurrentItem(with: newItem)
        observeItem(newItem)
        if resumeAt > 0.5 {
            seekFast(to: resumeAt, autoPlay: true)
        } else {
            player.play()
        }
    }

    // MARK: - Gestures

    @objc private func handleSingleTap() {
        setControlsVisible(!isControlsVisible, autoHide: true)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard !isLocked else { setControlsVisible(true, autoHide: true); return }
        let x = gesture.location(in: view).x
        let width = max(1, view.bounds.width)
        if x < width * 0.3 {
            rewindTapped()
        } else if x > width * 0.7 {
            forwardTapped()
        } else {
            playPauseTapped()
        }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard !isLocked, let player = player else { return }
        switch gesture.state {
        case .began:
            guard player.timeControlStatus == .playing else { return }
            isBoosting = true
            preBoostRate = player.rate > 0 ? player.rate : requestedRate
            player.rate = 2.0
            UIView.animate(withDuration: 0.15) { self.boostBadge.alpha = 1 }
        case .ended, .cancelled, .failed:
            guard isBoosting else { return }
            isBoosting = false
            player.rate = preBoostRate
            UIView.animate(withDuration: 0.15) { self.boostBadge.alpha = 0 }
        default:
            break
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard !isLocked, let player = player else { return }
        let location = gesture.location(in: view)
        let translation = gesture.translation(in: view)
        switch gesture.state {
        case .began:
            panMode = .none
            panStartPoint = location
            let now = CMTimeGetSeconds(player.currentTime())
            panStartTime = now.isFinite ? now : 0
            panTargetTime = panStartTime
            panStartBrightness = view.window?.windowScene?.screen.brightness ?? UIScreen.main.brightness
            panStartVolume = player.volume
        case .changed:
            if panMode == .none {
                if abs(translation.x) > 12 && abs(translation.x) > abs(translation.y) {
                    panMode = .seek
                    isScrubbing = true
                } else if abs(translation.y) > 12 && abs(translation.y) >= abs(translation.x) {
                    panMode = panStartPoint.x < view.bounds.width * 0.5 ? .brightness : .volume
                } else {
                    return
                }
            }
            switch panMode {
            case .seek:
                let dur = currentDurationSeconds()
                guard dur > 0 else { return }
                let delta = Double(translation.x / max(1, view.bounds.width)) * min(120.0, max(30.0, dur * 0.4))
                panTargetTime = min(dur, max(0, panStartTime + delta))
                let sign = delta >= 0 ? "+" : "-"
                showHud("\(Self.formatTime(panTargetTime)) / \(Self.formatTime(dur)) (\(sign)\(Int(abs(delta)))s)", autoHide: false)
                currentTimeLabel.text = Self.formatTime(panTargetTime)
                scrubSlider.value = Float(panTargetTime / dur)
            case .brightness:
                let next = min(1.0, max(0.0, panStartBrightness - translation.y / 260.0))
                (view.window?.windowScene?.screen ?? UIScreen.main).brightness = next
                showHud("亮度 \(Int(round(next * 100)))%", autoHide: false)
            case .volume:
                let next = min(1.0, max(0.0, panStartVolume - Float(translation.y / 260.0)))
                player.isMuted = (next <= 0.001)
                player.volume = next
                showHud("音量 \(Int(round(next * 100)))%", autoHide: false)
            case .none:
                break
            }
        case .ended, .cancelled, .failed:
            if panMode == .seek {
                isScrubbing = false
                seekFast(to: panTargetTime, autoPlay: player.timeControlStatus != .paused)
            }
            panMode = .none
            hideHud()
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.view is UIControl { return false }
        return true
    }

    // MARK: - Resume Pill

    private func maybeShowResumePill(for item: AVPlayerItem) {
        guard resumePromptPosition >= 5.0, resumePill == nil else { return }
        let total = CMTimeGetSeconds(item.duration)
        guard total.isFinite, total > 15.0, resumePromptPosition < total - 10.0 else {
            resumePromptPosition = 0
            return
        }
        let targetSec = resumePromptPosition
        resumePromptPosition = 0

        let pill = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        styleBlurPill(pill)
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        let text = UILabel()
        text.text = "上次看到 \(Self.formatTime(targetSec))"
        text.font = .systemFont(ofSize: 12, weight: .medium)
        text.textColor = .white

        let jumpBtn = UIButton(type: .system)
        jumpBtn.setTitle("跳转", for: .normal)
        jumpBtn.setTitleColor(.systemBlue, for: .normal)
        jumpBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        jumpBtn.tag = Int(targetSec)
        jumpBtn.addTarget(self, action: #selector(resumeJumpTapped(_:)), for: .touchUpInside)

        let closeBtn = UIButton(type: .system)
        closeBtn.setTitle("✕", for: .normal)
        closeBtn.setTitleColor(UIColor.white.withAlphaComponent(0.7), for: .normal)
        closeBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        closeBtn.addTarget(self, action: #selector(dismissResumePill), for: .touchUpInside)

        stack.addArrangedSubview(text)
        stack.addArrangedSubview(jumpBtn)
        stack.addArrangedSubview(closeBtn)
        pill.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: pill.contentView.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: pill.contentView.trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: pill.contentView.topAnchor, constant: 7),
            stack.bottomAnchor.constraint(equalTo: pill.contentView.bottomAnchor, constant: -7),
        ])
        view.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            pill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 56),
        ])
        self.resumePill = pill

        let hideWork = DispatchWorkItem { [weak self] in self?.dismissResumePill() }
        self.resumeAutoHideWork = hideWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 7.0, execute: hideWork)
    }

    @objc private func resumeJumpTapped(_ sender: UIButton) {
        let targetSec = Double(sender.tag)
        dismissResumePill()
        if targetSec > 0 {
            seekFast(to: targetSec, autoPlay: true)
        }
    }

    @objc private func dismissResumePill() {
        resumeAutoHideWork?.cancel()
        resumeAutoHideWork = nil
        guard let pill = resumePill else { return }
        resumePill = nil
        UIView.animate(withDuration: 0.2, animations: { pill.alpha = 0 }) { _ in
            pill.removeFromSuperview()
        }
    }

    // MARK: - Helpers & Cleanup

    private func configureIconButton(_ btn: UIButton, symbol: String, pointSize: CGFloat) {
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.tintColor = .white
        btn.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)), for: .normal)
    }

    private func configureCircleButton(_ btn: UIButton, symbol: String, size: CGFloat, iconSize: CGFloat) {
        configureIconButton(btn, symbol: symbol, pointSize: iconSize)
        btn.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        btn.layer.cornerRadius = size / 2
        btn.layer.borderWidth = 0.5
        btn.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        btn.widthAnchor.constraint(equalToConstant: size).isActive = true
        btn.heightAnchor.constraint(equalToConstant: size).isActive = true
    }

    private func configurePillButton(_ btn: UIButton, title: String) {
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setTitle(title, for: .normal)
        btn.setTitleColor(.white, for: .normal)
        btn.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        btn.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        btn.layer.cornerRadius = 14
        var cfg = UIButton.Configuration.plain()
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        cfg.baseForegroundColor = .white
        btn.configuration = cfg
    }

    private func styleBlurPill(_ pill: UIVisualEffectView) {
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.layer.cornerRadius = 18
        pill.clipsToBounds = true
        pill.layer.borderWidth = 0.5
        pill.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
    }

    private static func makeThumbImage(diameter: CGFloat) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: diameter, height: diameter))
        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: diameter, height: diameter))
        }
    }

    private static func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }

    private func completeIfNeeded() {
        guard !finished else { return }
        finished = true
        UIApplication.shared.isIdleTimerDisabled = false
        hideControlsWork?.cancel()
        hideControlsWork = nil
        resumeAutoHideWork?.cancel()
        resumeAutoHideWork = nil
        hudAutoHideWork?.cancel()
        hudAutoHideWork = nil
        if let obs = timeObserver { player?.removeTimeObserver(obs); timeObserver = nil }
        statusObservation?.invalidate()
        statusObservation = nil
        bufferObservation?.invalidate()
        bufferObservation = nil
        keepUpObservation?.invalidate()
        keepUpObservation = nil
        pipPossibleObservation?.invalidate()
        pipPossibleObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        if let obs = endObserver { NotificationCenter.default.removeObserver(obs); endObserver = nil }
        if let obs = failObserver { NotificationCenter.default.removeObserver(obs); failObserver = nil }
        if let obs = stallObserver { NotificationCenter.default.removeObserver(obs); stallObserver = nil }
        let current = player.map { CMTimeGetSeconds($0.currentTime()) } ?? 0
        let total = currentDurationSeconds()
        let safeCurrent = current.isFinite && current >= 0 ? current : 0
        let itemFailed = player?.currentItem?.status == .failed
        let errText = playbackErrorMessage ?? player?.currentItem?.error?.localizedDescription ?? ""
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        pipController = nil
        let callback = onFinish
        onFinish = nil
        callback?([
            "currentTime": safeCurrent,
            "duration": total,
            "ended": didReachEnd,
            "failed": itemFailed || !errText.isEmpty,
            "error": errText
        ])
    }

    deinit {
        hideControlsWork?.cancel()
        resumeAutoHideWork?.cancel()
        hudAutoHideWork?.cancel()
        if let obs = timeObserver { player?.removeTimeObserver(obs) }
        if let obs = endObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = failObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = stallObserver { NotificationCenter.default.removeObserver(obs) }
    }
}
