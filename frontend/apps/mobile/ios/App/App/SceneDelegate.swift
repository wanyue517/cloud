import UIKit
import WebKit
import Capacitor

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var privacyCover: UIView?
    private var wasBackgrounded = false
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
        cover.accessibilityLabel = "挽月云盘 隐私保护"

        let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        blurView.frame = cover.bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.addSubview(blurView)

        let logoContainer = UIView()
        logoContainer.translatesAutoresizingMaskIntoConstraints = false
        logoContainer.backgroundColor = .white
        logoContainer.layer.cornerRadius = 22
        logoContainer.layer.cornerCurve = .continuous
        logoContainer.layer.shadowColor = UIColor.black.cgColor
        logoContainer.layer.shadowOpacity = 0.08
        logoContainer.layer.shadowRadius = 18
        logoContainer.layer.shadowOffset = CGSize(width: 0, height: 8)

        let logoView = UIImageView()
        logoView.translatesAutoresizingMaskIntoConstraints = false
        logoView.contentMode = .scaleAspectFit
        logoView.layer.cornerRadius = 22
        logoView.layer.cornerCurve = .continuous
        logoView.clipsToBounds = true
        if let brandImage = UIImage(named: "BrandLogo") {
            logoView.image = brandImage
        } else {
            logoView.image = UIImage(systemName: "cloud.fill")
            logoView.tintColor = .systemBlue
        }
        logoContainer.addSubview(logoView)
        NSLayoutConstraint.activate([
            logoContainer.widthAnchor.constraint(equalToConstant: 88),
            logoContainer.heightAnchor.constraint(equalToConstant: 88),
            logoView.topAnchor.constraint(equalTo: logoContainer.topAnchor, constant: 6),
            logoView.bottomAnchor.constraint(equalTo: logoContainer.bottomAnchor, constant: -6),
            logoView.leadingAnchor.constraint(equalTo: logoContainer.leadingAnchor, constant: 6),
            logoView.trailingAnchor.constraint(equalTo: logoContainer.trailingAnchor, constant: -6),
        ])

        let titleLabel = UILabel()
        titleLabel.text = "挽月云盘"
        titleLabel.font = .systemFont(ofSize: 21, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center

        let shieldPill = UIStackView()
        shieldPill.axis = .horizontal
        shieldPill.alignment = .center
        shieldPill.spacing = 6
        shieldPill.isLayoutMarginsRelativeArrangement = true
        shieldPill.layoutMargins = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        shieldPill.backgroundColor = UIColor.secondarySystemFill.withAlphaComponent(0.75)
        shieldPill.layer.cornerRadius = 14
        shieldPill.layer.cornerCurve = .continuous

        let shieldIcon = UIImageView(image: UIImage(systemName: "lock.shield.fill"))
        shieldIcon.tintColor = .secondaryLabel
        shieldIcon.contentMode = .scaleAspectFit
        shieldIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            shieldIcon.widthAnchor.constraint(equalToConstant: 14),
            shieldIcon.heightAnchor.constraint(equalToConstant: 14),
        ])

        let shieldLabel = UILabel()
        shieldLabel.text = "隐私保护中"
        shieldLabel.font = .systemFont(ofSize: 12, weight: .medium)
        shieldLabel.textColor = .secondaryLabel

        shieldPill.addArrangedSubview(shieldIcon)
        shieldPill.addArrangedSubview(shieldLabel)

        let stack = UIStackView(arrangedSubviews: [logoContainer, titleLabel, shieldPill])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.setCustomSpacing(10, after: titleLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: cover.centerYAnchor, constant: -16),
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
        recoveryReloadAttempted = false
        BackupBackgroundTransfer.shared.enteredBackground()
        ManualUploadLease.shared.enteredBackground()
        NativeBackgroundBackupManager.shared.handleEnteredBackground()
        coverWindow()
        (window?.rootViewController as? CloudlaneViewController)?.webView?.evaluateJavaScript("window.dispatchEvent(new Event('cloudlane-native-background'))", completionHandler: nil)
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
        privacyGeneration += 1
        notifyWebActive(generation: privacyGeneration, attempt: 0)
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
            if (error != nil || (!mounted && attempt >= 3)), !self.recoveryReloadAttempted {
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
