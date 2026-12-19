import CloudlaneKit
import CoreSpotlight
import SwiftUI
import UIKit

final class CloudlaneAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PhotoBackupEngine.shared.registerBackgroundTasks()
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        BackgroundTransferCoordinator.shared.registerBackgroundCompletionHandler(completionHandler, for: identifier)
    }
}

@main
struct CloudlaneApp: App {
    @UIApplicationDelegateAdaptor(CloudlaneAppDelegate.self) private var appDelegate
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
            .tint(ThemeStore.shared.accentColor)
            .accentColor(ThemeStore.shared.accentColor)
            .preferredColorScheme(ThemeStore.shared.preferredColorScheme)
            .overlay(alignment: .top) {
                ToastOverlayView()
                    .padding(.top, 8)
            }
            .onChange(of: SessionManager.shared.currentUser?.id) { _, _ in
                PhotoBackupEngine.shared.bootstrapIfNeeded()
                if scenePhase == .active { PhotoBackupEngine.shared.triggerAutoBackupIfEnabled() }
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    showPrivacyBlur = false
                    PhotoBackupEngine.shared.handleEnterForeground()
                    Task { await APIClient.shared.keepSessionAliveIfNeeded() }
                case .inactive:
                    PhotoBackupEngine.shared.inBackground = true
                    if SessionManager.shared.backgroundBlurEnabled && SessionManager.shared.authState == .authenticated {
                        showPrivacyBlur = true
                    }
                case .background:
                    if SessionManager.shared.backgroundBlurEnabled && SessionManager.shared.authState == .authenticated {
                        showPrivacyBlur = true
                    }
                    PhotoBackupEngine.shared.handleEnterBackground()
                @unknown default:
                    break
                }
            }
            .task {
                PhotoBackupEngine.shared.inBackground = scenePhase != .active
                PhotoBackupEngine.shared.bootstrapIfNeeded()
            }
            .onContinueUserActivity(CSSearchableItemActionType) { _ in }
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
