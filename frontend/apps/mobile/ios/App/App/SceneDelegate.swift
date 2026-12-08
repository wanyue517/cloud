import UIKit
import WebKit
import Capacitor

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var privacyCover: UIView?
    private var wasBackgrounded = false
    private var backgroundEnteredAt: Date?
    private var inForeground = true
    private var recoveryReloadAttempted = false
    private var privacyGeneration = 0
    static let protectionKey = "cloudlane.native.backgroundProtection"
    private var protected: Bool { UserDefaults.standard.object(forKey: Self.protectionKey) as? Bool ?? true }

    private func coverWindow() {
        guard protected, let window = window else { return }
        if let cover = privacyCover { window.bringSubviewToFront(cover); return }
        let cover = UIView(frame: window.bounds)
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = .systemBackground
        cover.accessibilityLabel = "挽月云盘"

        let logoView = UIImageView()
        logoView.translatesAutoresizingMaskIntoConstraints = false
        logoView.contentMode = .scaleAspectFit
        if let brandImage = UIImage(named: "BrandLogo") {
            logoView.image = brandImage
        } else {
            logoView.image = UIImage(systemName: "cloud.fill")
            logoView.tintColor = .systemBlue
        }
        NSLayoutConstraint.activate([
            logoView.widthAnchor.constraint(equalToConstant: 80),
            logoView.heightAnchor.constraint(equalToConstant: 80),
        ])

        let titleLabel = UILabel()
        titleLabel.text = "挽月云盘"
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [logoView, titleLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: cover.centerYAnchor, constant: -12),
        ])

        window.addSubview(cover)
        privacyCover = cover
    }

    func sceneWillResignActive(_ scene: UIScene) {
        inForeground = false
        privacyGeneration += 1
        coverWindow()
    }
    func sceneDidEnterBackground(_ scene: UIScene) {
        inForeground = false
        wasBackgrounded = true
        backgroundEnteredAt = Date()
        recoveryReloadAttempted = false
        BackupBackgroundTransfer.shared.enteredBackground()
        ManualUploadLease.shared.enteredBackground()
        NativeBackgroundBackupManager.shared.handleEnteredBackground()
        coverWindow()
        // 原生全屏视频播放期间，下拉 iOS 通知栏也会触发 sceneDidEnterBackground；
        // 暂缓立即派发 cloudlane-native-background 锁定私密会话，交由回到前台时按停留时长判定，避免看片拉通知栏立刻中断播放。
        let vc = window?.rootViewController as? CloudlaneViewController
        if !(vc?.presentedViewController is CloudlaneVideoPlayerController) {
            vc?.webView?.evaluateJavaScript("window.dispatchEvent(new Event('cloudlane-native-background'))", completionHandler: nil)
        }
    }
    func sceneWillEnterForeground(_ scene: UIScene) {
        inForeground = true
        recoveryReloadAttempted = false
        coverWindow()
    }
    func sceneDidBecomeActive(_ scene: UIScene) {
        // The web layer must first render any startup/vault lock, then acknowledge.
        inForeground = true
        NativeBackgroundBackupManager.shared.handleBecameActive()
        let bgElapsed = backgroundEnteredAt.map { Date().timeIntervalSince($0) } ?? 0
        backgroundEnteredAt = nil
        // 1) 若仅下拉通知栏/控制中心/系统弹窗（未真正进入后台），直接移除隐私保护遮罩。
        if !wasBackgrounded {
            acknowledgePrivacyReady()
            return
        }
        // 2) 若当前存在原生全屏弹窗（如原生视频播放器 CloudlaneVideoPlayerController），
        //    底层 WKWebView 已被完全遮挡，iOS 会挂起其 JS/渲染管线导致 evaluateJavaScript 回调不触发；
        //    视频播放期间短时（<15s）拉通知栏收起不触发私密锁定，真正切后台超过 15s 仍正常锁定。
        if let vc = window?.rootViewController as? CloudlaneViewController, vc.presentedViewController != nil {
            let isVideoPlayer = vc.presentedViewController is CloudlaneVideoPlayerController
            let shouldLock = !(isVideoPlayer && bgElapsed < 15.0)
            let flag = shouldLock ? "true" : "false"
            let script = "window.dispatchEvent(new CustomEvent('cloudlane-native-active',{detail:{backgrounded:\(flag)}}))"
            vc.webView?.evaluateJavaScript(script, completionHandler: nil)
            acknowledgePrivacyReady()
            return
        }
        privacyGeneration += 1
        let gen = privacyGeneration
        notifyWebActive(generation: gen, attempt: 0)
        // 墙钟兜底：若 WebKit 挂起导致 evaluateJavaScript 连回调都不触发，2 秒后强制移除遮罩，绝不永久卡死。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self, gen == self.privacyGeneration, self.inForeground, self.privacyCover != nil else { return }
            self.acknowledgePrivacyReady()
        }
    }

    private func reloadWebViewToRoot(_ webView: WKWebView) {
        if let current = webView.url, var comps = URLComponents(url: current, resolvingAgainstBaseURL: false), comps.scheme != nil, comps.host != nil {
            comps.path = "/"
            comps.query = nil
            comps.fragment = nil
            if let rootURL = comps.url {
                webView.load(URLRequest(url: rootURL))
                return
            }
        }
        if let fallback = URL(string: "capacitor://localhost/") {
            webView.load(URLRequest(url: fallback))
        } else {
            webView.reload()
        }
    }

    private func notifyWebActive(generation: Int, attempt: Int) {
        guard generation == privacyGeneration, inForeground else { return }
        guard let vc = window?.rootViewController as? CloudlaneViewController, let webView = vc.webView else {
            if attempt >= 12 { acknowledgePrivacyReady(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
                self?.notifyWebActive(generation: generation, attempt: attempt + 1)
            }
            return
        }
        let backgrounded = wasBackgrounded ? "true" : "false"
        let script = "(function(){ window.dispatchEvent(new CustomEvent('cloudlane-native-active',{detail:{backgrounded:\(backgrounded)}})); return Boolean(window.__cloudlanePrivacyMounted); })()"
        webView.evaluateJavaScript(script) { [weak self] result, error in
            guard let self = self, generation == self.privacyGeneration, self.inForeground else { return }
            guard self.privacyCover != nil || self.wasBackgrounded else { return }
            let mounted = (result as? Bool) == true
            // Recover automatically if iOS terminated the WKWebView WebContent process
            // in the background or a deep-route reload failed to boot the Vue app.
            if vc.presentedViewController == nil, (error != nil || (!mounted && attempt >= 3)), !self.recoveryReloadAttempted {
                self.recoveryReloadAttempted = true
                self.reloadWebViewToRoot(webView)
            }
            // Defensive ceiling: never permanently trap the app on the Cloudlane cover.
            if attempt >= 12 {
                self.acknowledgePrivacyReady()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
                self?.notifyWebActive(generation: generation, attempt: attempt + 1)
            }
        }
    }

    func acknowledgePrivacyReady() {
        let state = window?.windowScene?.activationState
        guard inForeground || state == .foregroundActive || state == .foregroundInactive else { return }
        privacyGeneration += 1
        wasBackgrounded = false
        recoveryReloadAttempted = false
        privacyCover?.removeFromSuperview()
        privacyCover = nil
    }


    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }

        window = UIWindow(windowScene: windowScene)
        window?.rootViewController = CloudlaneViewController()
        window?.makeKeyAndVisible()

        SceneDelegateProxy.shared.scene(scene, willConnectTo: session, options: connectionOptions)
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        SceneDelegateProxy.shared.scene(scene, openURLContexts: URLContexts)
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        SceneDelegateProxy.shared.scene(scene, continue: userActivity)
    }
}
