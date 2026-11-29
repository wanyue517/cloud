import Capacitor
import UIKit

final class CloudlaneViewController: CAPBridgeViewController {
    override func capacitorDidLoad() {
        view.backgroundColor = .systemGroupedBackground
        webView?.backgroundColor = .systemGroupedBackground
        webView?.isOpaque = false
        // Use WebKit's interactive edge swipe for the router's browser history.
        webView?.allowsBackForwardNavigationGestures = true
        webView?.scrollView.contentInsetAdjustmentBehavior = .never
        // Keep real scrolling and native momentum, without an empty overscroll region.
        webView?.scrollView.alwaysBounceVertical = false
        webView?.scrollView.alwaysBounceHorizontal = false
        webView?.scrollView.bounces = false
        webView?.scrollView.decelerationRate = .normal
        bridge?.registerPluginInstance(LivePhotoPlugin())
    }
}
