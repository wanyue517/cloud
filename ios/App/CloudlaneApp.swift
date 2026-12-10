import CloudlaneKit
import CoreSpotlight
import SwiftUI

@main
struct CloudlaneApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var showPrivacyBlur = false

    init() {
        PhotoBackupEngine.shared.registerBackgroundTasks()
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                rootContent
                    .blur(radius: showPrivacyBlur ? 18 : 0)

                if SessionManager.shared.isAppLocked {
                    AppLockOverlayView()
                }
            }
            .overlay(alignment: .top) {
                ToastOverlayView()
                    .padding(.top, 8)
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    showPrivacyBlur = false
                    Task { await APIClient.shared.keepSessionAliveIfNeeded() }
                case .inactive, .background:
                    if SessionManager.shared.backgroundBlurEnabled && SessionManager.shared.authState == .authenticated {
                        showPrivacyBlur = true
                    }
                    PhotoBackupEngine.shared.scheduleNextBackgroundRun()
                @unknown default:
                    break
                }
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                if let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String {
                    ToastCenter.shared.show("已从 Spotlight 定位：\(identifier)")
                }
            }
        }
    }

    @ViewBuilder
    private var rootContent: some View {
        switch SessionManager.shared.authState {
        case .needsServerConfig:
            ServerConfigView()
        case .unauthenticated:
            AuthView()
        case .authenticated:
            MainTabView()
        }
    }
}
