import UIKit
import Capacitor

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var privacyCover: UIView?
    private var wasBackgrounded = false
    static let protectionKey = "cloudlane.native.backgroundProtection"
    private var protected: Bool { UserDefaults.standard.object(forKey: Self.protectionKey) as? Bool ?? true }

    private func coverWindow() {
        guard protected, let window = window else { return }
        if let cover = privacyCover { window.bringSubviewToFront(cover); return }
        let cover = UIView(frame: window.bounds)
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = .systemBackground
        cover.accessibilityLabel = "Cloudlane 隐私保护"
        let label = UILabel()
        label.text = "Cloudlane"
        label.font = .systemFont(ofSize: 26, weight: .semibold)
        label.textColor = .label
        label.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(label)
        NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: cover.centerXAnchor), label.centerYAnchor.constraint(equalTo: cover.centerYAnchor)])
        window.addSubview(cover)
        privacyCover = cover
    }

    func sceneWillResignActive(_ scene: UIScene) { coverWindow() }
    func sceneDidEnterBackground(_ scene: UIScene) {
        wasBackgrounded = true
        BackupBackgroundTransfer.shared.enteredBackground()
        coverWindow()
        (window?.rootViewController as? CloudlaneViewController)?.webView?.evaluateJavaScript("window.dispatchEvent(new Event('cloudlane-native-background'))", completionHandler: nil)
    }
    func sceneWillEnterForeground(_ scene: UIScene) { coverWindow() }
    func sceneDidBecomeActive(_ scene: UIScene) {
        // The web layer must first render any startup/vault lock, then acknowledge.
        let backgrounded = wasBackgrounded ? "true" : "false"
        wasBackgrounded = false
        (window?.rootViewController as? CloudlaneViewController)?.webView?.evaluateJavaScript("window.dispatchEvent(new CustomEvent('cloudlane-native-active',{detail:{backgrounded:\(backgrounded)}}))", completionHandler: nil)
    }

    func acknowledgePrivacyReady() {
        guard window?.windowScene?.activationState == .foregroundActive else { return }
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
