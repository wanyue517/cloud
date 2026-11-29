import Capacitor
import UIKit

final class CloudlaneViewController: CAPBridgeViewController {
    override func capacitorDidLoad() {
        view.backgroundColor = .systemGroupedBackground
        webView?.backgroundColor = .systemGroupedBackground
        webView?.isOpaque = false
        webView?.scrollView.contentInsetAdjustmentBehavior = .never
        bridge?.registerPluginInstance(LivePhotoPlugin())
    }
}
