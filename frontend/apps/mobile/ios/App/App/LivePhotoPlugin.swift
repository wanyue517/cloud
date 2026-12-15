import Capacitor
import UIKit
import Photos
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import LocalAuthentication
import UserNotifications
import CryptoKit
import Security
import AVKit
import AVFoundation
import BackgroundTasks
import Network
import WebKit

@objc(LivePhotoPlugin)
public final class LivePhotoPlugin: CAPPlugin, CAPBridgedPlugin, PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    public let identifier = "LivePhotoPlugin"
    public let jsName = "LivePhoto"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "pick", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "pickMedia", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "exportPickedAsset", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "save", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "cleanup", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "tempCacheStats", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "clearTempCaches", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "otherCacheStats", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "clearOtherCaches", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "exportFile", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "saveMediaToPhotos", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "downloadFile", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupPermission", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupStatus", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupList", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupAlbums", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupExport", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupNotificationPermission", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupSetNotifications", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupDigest", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupBegin", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupEnd", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupCancelTransfers", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupPutPart", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupSyncConfig", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupDrainCompleted", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "backupClearConfig", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "uploadLeaseBegin", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "uploadLeaseEnd", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manualUploadStageBegin", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manualUploadStageAppend", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manualUploadStageCommit", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manualUploadList", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manualUploadPause", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manualUploadResume", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manualUploadRetryAll", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manualUploadPauseAll", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manualUploadCancel", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manualUploadClearFinished", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manualUploadClearAll", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manualUploadLockPrivate", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manualUploadPreview", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "setPrivacyProtection", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "privacyReady", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "isAvailable", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "verifyIdentity", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "vaultDevice", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "vaultStore", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "vaultRead", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "vaultRemove", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "vaultClear", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "playVideo", returnType: CAPPluginReturnPromise)
    ]
    @objc func isAvailable(_ call: CAPPluginCall) {
        let context = LAContext()
        var error: NSError?
        let available = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        call.resolve(["isAvailable": available, "biometryType": context.biometryType == .faceID ? "face" : "fingerprint"])
    }

    @objc func verifyIdentity(_ call: CAPPluginCall) {
        let context = LAContext()
        var error: NSError?
        let policy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
            ? .deviceOwnerAuthentication
            : .deviceOwnerAuthenticationWithBiometrics
        guard context.canEvaluatePolicy(policy, error: &error) else {
            call.reject("设备身份验证不可用"); return
        }
        context.evaluatePolicy(policy, localizedReason: call.getString("reason") ?? "验证挽月云盘身份") { success, error in
            DispatchQueue.main.async {
                if success { call.resolve() }
                else { call.reject(error?.localizedDescription ?? "身份验证未通过") }
            }
        }
    }

    private let vaultService = "com.wanyue.cloudlane.vault-biometric.v1"
    private func vaultQuery(_ account: String? = nil) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: vaultService]
        if let account = account { query[kSecAttrAccount as String] = account }
        return query
    }
    @objc func vaultDevice(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            let key = "cloudlane.native.vaultDevice"
            let id = UserDefaults.standard.string(forKey: key) ?? UUID().uuidString.lowercased()
            UserDefaults.standard.set(id, forKey: key)
            call.resolve(["deviceId": id])
        }
    }
    @objc func vaultStore(_ call: CAPPluginCall) {
        guard let scope = call.getString("scope"), !scope.isEmpty, scope.count <= 1024,
              let secret = call.getString("credential"), secret.count == 43 else { call.reject("凭证参数无效"); return }
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
              let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                    .biometryCurrentSet, nil) else { call.reject("无法启用生物识别保护"); return }
        let query = vaultQuery(scope)
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecAttrAccessControl as String] = access
        item[kSecValueData as String] = Data(secret.utf8)
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecSuccess { call.resolve() }
        else { call.reject("无法保存安全凭证") }
    }
    @objc func vaultRead(_ call: CAPPluginCall) {
        guard let scope = call.getString("scope"), !scope.isEmpty, scope.count <= 1024 else { call.reject("凭证参数无效"); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let context = LAContext()
            context.localizedFallbackTitle = ""
            context.localizedReason = "验证身份以解锁私密空间"
            context.touchIDAuthenticationAllowableReuseDuration = 0
            var query = self.vaultQuery(scope)
            query[kSecUseAuthenticationContext as String] = context
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess, let data = result as? Data, let secret = String(data: data, encoding: .utf8) else {
                call.reject(status == errSecUserCanceled ? "已取消面容验证" : "快速解锁凭证不可用，请输入密码")
                return
            }
            call.resolve(["credential": secret])
        }
    }
    @objc func vaultRemove(_ call: CAPPluginCall) {
        guard let scope = call.getString("scope"), !scope.isEmpty else { call.reject("凭证参数无效"); return }
        let status = SecItemDelete(vaultQuery(scope) as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound { call.resolve() }
        else { call.reject("无法移除快速解锁凭证") }
    }
    @objc func vaultClear(_ call: CAPPluginCall) {
        let status = SecItemDelete(vaultQuery() as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound { call.resolve() }
        else { call.reject("无法清除快速解锁凭证") }
    }

    @objc func setPrivacyProtection(_ call: CAPPluginCall) {
        UserDefaults.standard.set(call.getBool("enabled") ?? true, forKey: SceneDelegate.protectionKey)
        call.resolve()
    }
    @objc func privacyReady(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            (self.bridge?.viewController?.view.window?.windowScene?.delegate as? SceneDelegate)?.acknowledgePrivacyReady()
            call.resolve()
        }
    }
    private var exportCall: CAPPluginCall?
    private var pickerCall: CAPPluginCall?
    private var videoCall: CAPPluginCall?

    @objc func playVideo(_ call: CAPPluginCall) {
        guard let rawUrl = call.getString("url"),
              let url = URL(string: rawUrl),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            call.reject("视频播放地址无效")
            return
        }
        let videoTitle = call.getString("title")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let startPosition = max(0.0, call.getDouble("startPosition") ?? 0.0)
        let resumePosition = max(0.0, call.getDouble("resumePosition") ?? 0.0)
        let requestedRate = call.getFloat("playbackRate") ?? 1.0
        let safeRate: Float = (requestedRate.isFinite && requestedRate > 0 && requestedRate <= 4.0) ? requestedRate : 1.0
        let rawMime = call.getString("mimeType")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawOriginalUrl = call.getString("originalUrl")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let originalUrl = (!rawOriginalUrl.isEmpty && rawOriginalUrl != rawUrl) ? URL(string: rawOriginalUrl) : nil
        let originalMime = call.getString("originalMimeType")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? rawMime
        DispatchQueue.main.async {
            guard self.videoCall == nil,
                  let controller = self.bridge?.viewController,
                  controller.presentedViewController == nil else {
                call.reject("当前已有原生弹窗打开，请关闭后重试")
                return
            }
            self.videoCall = call
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
            try? AVAudioSession.sharedInstance().setActive(true)
            let item = CloudlaneVideoPlayerController.makePlayerItem(url: url, mimeType: rawMime, initialBuffer: 2.0)
            let player = AVPlayer(playerItem: item)
            player.automaticallyWaitsToMinimizeStalling = true
            let playerVC = CloudlaneVideoPlayerController()
            playerVC.attachPlayer(player)
            playerVC.videoTitle = videoTitle
            playerVC.requestedRate = safeRate
            playerVC.initialStartPosition = startPosition
            playerVC.resumePromptPosition = resumePosition
            playerVC.previewSource = (url, rawMime)
            if let orig = originalUrl {
                playerVC.originalSource = (orig, originalMime)
            }
            playerVC.modalPresentationStyle = .fullScreen
            playerVC.onFinish = { [weak self] result in
                DispatchQueue.main.async {
                    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                    let active = self?.videoCall
                    self?.videoCall = nil
                    active?.resolve(result)
                }
            }
            controller.present(playerVC, animated: true) {
                playerVC.beginInitialPlayback()
            }
        }
    }

    @objc func exportFile(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            guard self.exportCall == nil, self.pickerCall == nil,
                  let controller = self.bridge?.viewController, controller.presentedViewController == nil else {
                call.reject("请关闭当前系统弹窗后重试"); return
            }
            guard let session = call.getString("sessionId"), UUID(uuidString: session) != nil,
                  let name = call.getString("filename"), !name.isEmpty, name != ".", name != "..",
                  name == (name as NSString).lastPathComponent else {
                call.reject("文件路径无效"); return
            }
            do {
                let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                let directory = cache.appendingPathComponent("cloudlane-export").appendingPathComponent(session).resolvingSymlinksInPath()
                let url = directory.appendingPathComponent(name).resolvingSymlinksInPath()
                guard url.deletingLastPathComponent() == directory, FileManager.default.fileExists(atPath: url.path) else {
                    call.reject("待保存文件不存在"); return
                }
                let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
                picker.delegate = self
                self.exportCall = call
                controller.present(picker, animated: true)
            } catch { call.reject("无法打开文件保存面板") }
        }
    }

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let call = exportCall
        exportCall = nil
        call?.resolve(["saved": !urls.isEmpty])
    }

    @objc func downloadFile(_ call: CAPPluginCall) {
        guard let urlStr = call.getString("url"), let url = URL(string: urlStr),
              let rawName = call.getString("filename"), !rawName.isEmpty else {
            call.reject("下载参数无效"); return
        }
        let safeName = (rawName as NSString).lastPathComponent
        let target = call.getString("target") ?? "file"
        let mediaKind = call.getString("mediaKind") ?? "other"
        let authHeader = call.getString("authorization")
        let privateToken = call.getString("privateToken")

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        if let authHeader = authHeader, !authHeader.isEmpty {
            req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        }
        if let privateToken = privateToken, !privateToken.isEmpty {
            req.setValue(privateToken, forHTTPHeaderField: "X-Private-Token")
        }

        var bgLease: UIBackgroundTaskIdentifier = .invalid
        DispatchQueue.main.async {
            bgLease = UIApplication.shared.beginBackgroundTask(withName: "cloudlane.native.download") {
                if bgLease != .invalid {
                    UIApplication.shared.endBackgroundTask(bgLease)
                    bgLease = .invalid
                }
            }
        }
        let endLease = {
            DispatchQueue.main.async {
                if bgLease != .invalid {
                    UIApplication.shared.endBackgroundTask(bgLease)
                    bgLease = .invalid
                }
            }
        }

        let task = URLSession.shared.downloadTask(with: req) { tempURL, response, error in
            if let error = error {
                endLease()
                call.reject(error.localizedDescription)
                return
            }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                endLease()
                call.reject("下载失败，请稍后重试")
                return
            }
            guard let tempURL = tempURL else {
                endLease()
                call.reject("下载文件为空")
                return
            }
            let fm = FileManager.default
            let stagingDir = fm.temporaryDirectory.appendingPathComponent("cloudlane-dl-\(UUID().uuidString)", isDirectory: true)
            let stagedFile = stagingDir.appendingPathComponent(safeName)
            do {
                try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                try fm.moveItem(at: tempURL, to: stagedFile)
            } catch {
                endLease()
                call.reject("保存临时文件失败")
                return
            }

            if target == "photos" && (mediaKind == "image" || mediaKind == "video") {
                let saveBlock = {
                    PHPhotoLibrary.shared().performChanges({
                        if mediaKind == "video" {
                            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: stagedFile)
                        } else {
                            PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: stagedFile)
                        }
                    }) { ok, err in
                        try? fm.removeItem(at: stagingDir)
                        endLease()
                        if ok { call.resolve(["savedTo": "photos"]) }
                        else { call.reject(err?.localizedDescription ?? "保存到相册失败") }
                    }
                }
                if #available(iOS 14, *) {
                    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                        if status == .authorized || status == .limited { saveBlock() }
                        else {
                            try? fm.removeItem(at: stagingDir)
                            endLease()
                            call.reject("请先在系统设置中允许访问相册")
                        }
                    }
                } else {
                    PHPhotoLibrary.requestAuthorization { status in
                        if status == .authorized { saveBlock() }
                        else {
                            try? fm.removeItem(at: stagingDir)
                            endLease()
                            call.reject("请先在系统设置中允许访问相册")
                        }
                    }
                }
            } else {
                do {
                    let docs = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                    let destDir = docs.appendingPathComponent("Downloads", isDirectory: true)
                    try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
                    var dest = destDir.appendingPathComponent(safeName)
                    if fm.fileExists(atPath: dest.path) {
                        let base = (safeName as NSString).deletingPathExtension
                        let ext = (safeName as NSString).pathExtension
                        let suffix = String(Int(Date().timeIntervalSince1970))
                        let alt = ext.isEmpty ? "\(base)_\(suffix)" : "\(base)_\(suffix).\(ext)"
                        dest = destDir.appendingPathComponent(alt)
                    }
                    try fm.moveItem(at: stagedFile, to: dest)
                    try? fm.removeItem(at: stagingDir)
                    endLease()
                    call.resolve(["savedTo": "file", "path": dest.path])
                } catch {
                    try? fm.removeItem(at: stagingDir)
                    endLease()
                    call.reject("导出文件失败")
                }
            }
        }
        task.resume()
    }

    @objc func saveMediaToPhotos(_ call: CAPPluginCall) {
        guard let session = call.getString("sessionId"), UUID(uuidString: session) != nil,
              let name = call.getString("filename"), !name.isEmpty, name != ".", name != "..",
              name == (name as NSString).lastPathComponent else {
            call.reject("文件路径无效"); return
        }
        let mediaKind = (call.getString("mediaKind") ?? "image").lowercased()
        Task {
            do {
                let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard status == .authorized || status == .limited else {
                    throw Self.failure("请在系统设置中允许挽月云盘添加照片或视频到相册")
                }
                let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                let directory = cache.appendingPathComponent("cloudlane-export").appendingPathComponent(session).resolvingSymlinksInPath()
                let url = directory.appendingPathComponent(name).resolvingSymlinksInPath()
                guard url.deletingLastPathComponent() == directory, FileManager.default.fileExists(atPath: url.path) else {
                    throw Self.failure("待保存的媒体文件不存在")
                }
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    let resourceType: PHAssetResourceType = mediaKind == "video" ? .video : .photo
                    request.addResource(with: resourceType, fileURL: url, options: nil)
                }
                DispatchQueue.main.async { call.resolve(["saved": true]) }
            } catch {
                DispatchQueue.main.async { call.reject(error.localizedDescription, "SAVE_PHOTOS_FAILED", error) }
            }
        }
    }

    public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        let call = exportCall
        exportCall = nil
        call?.resolve(["saved": false])
    }
    private var saving = false
    private var mixedSelection = false
    static let maxBytes = 64 * 1024 * 1024

    static func directory(_ session: String, create: Bool = false) throws -> URL {
        guard UUID(uuidString: session) != nil else { throw failure("实况临时会话无效") }
        let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = cache.appendingPathComponent("cloudlane-live", isDirectory: true).appendingPathComponent(session, isDirectory: true)
        if create { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        return directory
    }

    static func failure(_ message: String) -> NSError {
        NSError(domain: "Cloudlane.LivePhoto", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func checkedFile(_ directory: URL, _ name: String) throws -> URL {
        guard !name.isEmpty, name == (name as NSString).lastPathComponent, name != ".", name != ".." else { throw failure("实况文件名无效") }
        let file = directory.appendingPathComponent(name).resolvingSymlinksInPath()
        guard file.deletingLastPathComponent() == directory.resolvingSymlinksInPath() else { throw failure("实况文件路径无效") }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= maxBytes else { throw failure("实况原件须在 64 MB 以内") }
        return file
    }

    @objc func backupDigest(_ call: CAPPluginCall) {
        guard let path = call.getString("path"), let source = URL(string: path), source.isFileURL else {
            call.reject("备份文件路径无效"); return
        }
        DispatchQueue.global(qos: .utility).async {
            do {
                let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                let root = cache.appendingPathComponent("cloudlane-live").resolvingSymlinksInPath().path + "/"
                guard source.resolvingSymlinksInPath().path.hasPrefix(root) else { throw Self.failure("备份文件路径无效") }
                let input = try FileHandle(forReadingFrom: source)
                defer { try? input.close() }
                var hash = SHA256()
                while let data = try input.read(upToCount: 256 * 1024), !data.isEmpty { hash.update(data: data) }
                let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
                call.resolve(["sha256": digest])
            } catch { call.reject("备份文件校验失败") }
        }
    }

    @objc func backupNotificationPermission(_ call: CAPPluginCall) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            call.resolve(["authorized": granted])
        }
    }

    @objc func backupSetNotifications(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            BackupBackgroundTransfer.shared.setNotifications(call.getBool("enabled") ?? false)
            call.resolve()
        }
    }

    @objc func backupBegin(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            BackupBackgroundTransfer.shared.setNotifications(call.getBool("notificationsEnabled") ?? false)
            BackupBackgroundTransfer.shared.begin { [weak self] in
                self?.bridge?.webView?.evaluateJavaScript("window.dispatchEvent(new Event('cloudlane-backup-expired'))", completionHandler: nil)
            }
            call.resolve()
        }
    }

    @objc func backupEnd(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            BackupBackgroundTransfer.shared.end(state: call.getString("state") ?? "interrupted")
            call.resolve()
        }
    }

    @objc func backupCancelTransfers(_ call: CAPPluginCall) {
        DispatchQueue.main.async { BackupBackgroundTransfer.shared.cancel(); call.resolve() }
    }

    @objc func backupPutPart(_ call: CAPPluginCall) {
        DispatchQueue.main.async { BackupBackgroundTransfer.shared.put(call) }
    }

    @objc func backupSyncConfig(_ call: CAPPluginCall) {
        NativeBackgroundBackupManager.shared.syncConfig(from: call)
        call.resolve()
    }

    @objc func backupDrainCompleted(_ call: CAPPluginCall) {
        DispatchQueue.global(qos: .userInitiated).async {
            let payload = NativeBackgroundBackupManager.shared.drainCompleted()
            call.resolve(payload)
        }
    }

    @objc func backupClearConfig(_ call: CAPPluginCall) {
        NativeBackgroundBackupManager.shared.clearConfig()
        call.resolve()
    }

    @objc func uploadLeaseBegin(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            ManualUploadLease.shared.begin { [weak self] in
                self?.bridge?.webView?.evaluateJavaScript("window.dispatchEvent(new Event('cloudlane-upload-bg-expired'))", completionHandler: nil)
            }
            call.resolve()
        }
    }

    @objc func uploadLeaseEnd(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            ManualUploadLease.shared.end()
            call.resolve()
        }
    }

    @objc func manualUploadStageBegin(_ call: CAPPluginCall) {
        NativeManualUploadManager.shared.attachWebView(self.bridge?.webView)
        NativeManualUploadManager.shared.stageBegin(call)
    }

    @objc func manualUploadStageAppend(_ call: CAPPluginCall) {
        NativeManualUploadManager.shared.stageAppend(call)
    }

    @objc func manualUploadStageCommit(_ call: CAPPluginCall) {
        NativeManualUploadManager.shared.attachWebView(self.bridge?.webView)
        NativeManualUploadManager.shared.stageCommit(call)
    }

    @objc func manualUploadList(_ call: CAPPluginCall) {
        NativeManualUploadManager.shared.attachWebView(self.bridge?.webView)
        NativeManualUploadManager.shared.list(call)
    }

    @objc func manualUploadPause(_ call: CAPPluginCall) {
        NativeManualUploadManager.shared.pause(call)
    }

    @objc func manualUploadResume(_ call: CAPPluginCall) {
        NativeManualUploadManager.shared.attachWebView(self.bridge?.webView)
        NativeManualUploadManager.shared.resume(call)
    }

    @objc func manualUploadRetryAll(_ call: CAPPluginCall) {
        NativeManualUploadManager.shared.attachWebView(self.bridge?.webView)
        NativeManualUploadManager.shared.retryAll(call)
    }

    @objc func manualUploadPauseAll(_ call: CAPPluginCall) {
        NativeManualUploadManager.shared.pauseAll(call)
    }

    @objc func manualUploadCancel(_ call: CAPPluginCall) {
        NativeManualUploadManager.shared.cancel(call)
    }

    @objc func manualUploadClearFinished(_ call: CAPPluginCall) {
        NativeManualUploadManager.shared.clearFinished(call)
    }

    @objc func manualUploadClearAll(_ call: CAPPluginCall) {
        NativeManualUploadManager.shared.clearAll()
        call.resolve()
    }

    @objc func manualUploadLockPrivate(_ call: CAPPluginCall) {
        NativeManualUploadManager.shared.lockPrivate()
        call.resolve()
    }

    @objc func manualUploadPreview(_ call: CAPPluginCall) {
        NativeManualUploadManager.shared.preview(call)
    }

    private func backupAuthorized() -> Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    @objc func backupPermission(_ call: CAPPluginCall) {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            call.resolve(["authorized": status == .authorized || status == .limited])
        }
    }

    @objc func backupStatus(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            UIDevice.current.isBatteryMonitoringEnabled = true
            let state = UIDevice.current.batteryState
            call.resolve(["authorized": self.backupAuthorized(), "charging": state == .charging || state == .full])
        }
    }

    private func backupKey(_ asset: PHAsset) -> String {
        asset.localIdentifier + "::" + String(asset.modificationDate?.timeIntervalSince1970 ?? 0)
    }

    private func backupCollections(_ visit: (PHAssetCollection) -> Void) {
        for type: PHAssetCollectionType in [.smartAlbum, .album] {
            let result = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil)
            for index in 0..<result.count {
                let collection = result.object(at: index)
                if collection.assetCollectionSubtype == .smartAlbumAllHidden { continue }
                visit(collection)
            }
        }
    }

    private func backupOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        return options
    }

    @objc func backupAlbums(_ call: CAPPluginCall) {
        guard backupAuthorized() else { call.reject("请在设置中授权相册访问"); return }
        DispatchQueue.global(qos: .utility).async {
            let options = self.backupOptions()
            var albums: [[String: Any]] = [["id": "Camera", "title": "所有照片与视频", "count": PHAsset.fetchAssets(with: options).count]]
            self.backupCollections { collection in
                let count = PHAsset.fetchAssets(in: collection, options: options).count
                guard let title = collection.localizedTitle else { return }
                var album: [String: Any] = ["id": "album:" + collection.localIdentifier, "title": title, "count": count]
                if collection.assetCollectionSubtype == .smartAlbumScreenshots { album["legacy"] = "Screenshots" }
                else if collection.assetCollectionType == .album { album["legacy"] = title }
                albums.append(album)
            }
            call.resolve(["albums": albums, "limited": PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited])
        }
    }

    @objc func backupList(_ call: CAPPluginCall) {
        guard backupAuthorized() else { call.reject("请在设置中授权相册访问"); return }
        let albums = call.getArray("albums", String.self) ?? []
        let newest = call.getString("order") != "OLDEST"
        let cursor = call.getObject("cursor")
        let cursorId = cursor?["id"] as? String
        let cursorTime = (cursor?["time"] as? NSNumber)?.doubleValue
        let pending = call.getArray("pendingKeys", String.self).map { Set($0) }
        let limit = max(1, min(500, call.getInt("limit") ?? 100))
        let includeIdentity = call.getBool("includeIdentity") ?? false
        DispatchQueue.global(qos: .utility).async {
            var found: [String: PHAsset] = [:]
            let options = self.backupOptions()
            func collect(_ result: PHFetchResult<PHAsset>) {
                result.enumerateObjects { asset, _, _ in
                    if let pending = pending, !pending.contains(self.backupKey(asset)) { return }
                    found[asset.localIdentifier] = asset
                }
            }
            if albums.contains("Camera") {
                collect(PHAsset.fetchAssets(with: options))
            } else {
                self.backupCollections { collection in
                    let id = "album:" + collection.localIdentifier
                    let legacy = collection.assetCollectionSubtype == .smartAlbumScreenshots ? "Screenshots"
                        : collection.assetCollectionType == .album ? collection.localizedTitle : nil
                    if albums.contains(id) || (legacy.map { albums.contains($0) } ?? false) {
                        collect(PHAsset.fetchAssets(in: collection, options: options))
                    }
                }
            }
            // Missing dates always go last; equal dates use stable resource IDs.
            func precedes(_ lhs: Double?, _ lhsId: String, _ rhs: Double?, _ rhsId: String) -> Bool {
                switch (lhs, rhs) {
                case let (l?, r?) where l != r: return newest ? l > r : l < r
                case (_?, nil): return true
                case (nil, _?): return false
                default: return lhsId < rhsId
                }
            }
            func date(_ asset: PHAsset) -> Double? { asset.creationDate?.timeIntervalSince1970 }
            let sorted = found.values.filter { asset in
                guard let id = cursorId else { return true }
                return precedes(cursorTime, id, date(asset), asset.localIdentifier)
            }.sorted { precedes(date($0), $0.localIdentifier, date($1), $1.localIdentifier) }
            let page: [[String: Any]] = sorted.prefix(limit).map { asset in
                let time: Any = date(asset).map { $0 as Any } ?? NSNull()
                var row: [String: Any] = ["id": asset.localIdentifier, "key": self.backupKey(asset), "time": time]
                if includeIdentity {
                    row["assetHash"] = SHA256.hash(data: Data(asset.localIdentifier.utf8)).map { String(format: "%02x", $0) }.joined()
                    if let modified = asset.modificationDate { row["modifiedAtMs"] = Int64(modified.timeIntervalSince1970 * 1000) }
                    row["width"] = asset.pixelWidth
                    row["height"] = asset.pixelHeight
                    row["mediaType"] = asset.mediaType == .video ? "VIDEO" : "IMAGE"
                    row["livePhoto"] = asset.mediaSubtypes.contains(.photoLive)
                    let resource = PHAssetResource.assetResources(for: asset).first(where: { asset.mediaType == .video
                        ? ($0.type == .video || $0.type == .fullSizeVideo)
                        : ($0.type == .photo || $0.type == .fullSizePhoto) })
                    if let resource = resource { row["originalFilename"] = resource.originalFilename }
                }
                return row
            }
            call.resolve(["items": page, "more": page.count < sorted.count, "cursorVersion": 1])
        }
    }

    private func backupMetadata(_ asset: PHAsset, filename: String, includeLocation: Bool) -> [String: Any] {
        let deviceKey = "cloudlane.native.mediaSourceDevice"
        let deviceId = UserDefaults.standard.string(forKey: deviceKey) ?? UUID().uuidString.lowercased()
        UserDefaults.standard.set(deviceId, forKey: deviceKey)
        func hashed(_ value: String) -> String {
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        var subtype = asset.mediaType == .video ? "VIDEO" : "PHOTO"
        if asset.mediaSubtypes.contains(.photoLive) { subtype = "LIVE" }
        else if asset.mediaSubtypes.contains(.photoScreenshot) { subtype = "SCREENSHOT" }
        else if asset.mediaSubtypes.contains(.photoPanorama) { subtype = "PANORAMA" }
        var metadata: [String: Any] = [
            "platform": "IOS", "deviceId": deviceId, "assetId": hashed(asset.localIdentifier),
            "originalFilename": String(filename.prefix(200)), "favorite": asset.isFavorite,
            "mediaSubtype": subtype, "nativeFlags": Int64(asset.mediaSubtypes.rawValue)
        ]
        if asset.pixelWidth > 0 { metadata["width"] = asset.pixelWidth }
        if asset.pixelHeight > 0 { metadata["height"] = asset.pixelHeight }
        if let date = asset.creationDate { metadata["takenAtMs"] = Int64(date.timeIntervalSince1970 * 1000) }
        if let date = asset.modificationDate { metadata["modifiedAtMs"] = Int64(date.timeIntervalSince1970 * 1000) }
        if asset.duration.isFinite && asset.duration >= 0 { metadata["durationMs"] = Int64(asset.duration * 1000) }
        if includeLocation, let location = asset.location, location.coordinate.latitude.isFinite, location.coordinate.longitude.isFinite,
           abs(location.coordinate.latitude) <= 90, abs(location.coordinate.longitude) <= 180 {
            metadata["latitude"] = location.coordinate.latitude
            metadata["longitude"] = location.coordinate.longitude
            if location.verticalAccuracy >= 0 && location.altitude.isFinite && abs(location.altitude) <= 100000 {
                metadata["altitude"] = location.altitude
            }
        }
        let collections = PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
        var albums: [[String: String]] = []
        for i in 0..<min(collections.count, 200) {
            let collection = collections.object(at: i)
            if let title = collection.localizedTitle, !title.isEmpty {
                albums.append(["id": hashed(collection.localIdentifier), "title": String(title.prefix(120))])
            }
        }
        metadata["albums"] = albums
        return metadata
    }

    @objc func backupExport(_ call: CAPPluginCall) {
        guard backupAuthorized(), let id = call.getString("id"), let key = call.getString("key"),
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
              backupKey(asset) == key else { call.reject("照片已变更或无访问权限，请重新扫描"); return }
        let includeLocation = call.getBool("includeLocation") ?? false
        Task {
            let session = UUID().uuidString
            do {
                let directory = try Self.directory(session, create: true)
                let resources = PHAssetResource.assetResources(for: asset)
                if asset.mediaSubtypes.contains(.photoLive) {
                    guard let photo = resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto }),
                          let video = resources.first(where: { $0.type == .pairedVideo || $0.type == .fullSizePairedVideo }) else {
                        throw Self.failure("实况照片缺少原件")
                    }
                    let type = UTType(photo.uniformTypeIdentifier)
                    let photoURL = directory.appendingPathComponent("photo." + (type?.preferredFilenameExtension ?? "heic"))
                    let videoURL = directory.appendingPathComponent("paired.mov")
                    let posterURL = directory.appendingPathComponent("poster.jpg")
                    try await export(photo, to: photoURL)
                    try await export(video, to: videoURL)
                    _ = try Self.checkedFile(directory, photoURL.lastPathComponent)
                    _ = try Self.checkedFile(directory, videoURL.lastPathComponent)
                    try LivePhotoComposer.writePhoto(source: photoURL, destination: posterURL, identifier: nil, maxPixels: 2048)
                    call.resolve(["kind": "live", "sessionId": session,
                                  "metadata": self.backupMetadata(asset, filename: photo.originalFilename, includeLocation: includeLocation),
                                  "photo": resource(photoURL, type?.preferredMIMEType ?? "image/heic"),
                                  "video": resource(videoURL, "video/quicktime"), "poster": resource(posterURL, "image/jpeg")])
                } else {
                    guard let original = resources.first(where: { asset.mediaType == .video
                        ? ($0.type == .video || $0.type == .fullSizeVideo)
                        : ($0.type == .photo || $0.type == .fullSizePhoto) }) else {
                        throw Self.failure("找不到照片或视频原件")
                    }
                    let type = UTType(original.uniformTypeIdentifier)
                    let ext = Self.resolveMediaExtension(type: type, originalFilename: original.originalFilename, isVideo: asset.mediaType == .video)
                    let url = directory.appendingPathComponent("media." + ext)
                    try await export(original, to: url)
                    var file = resource(url, Self.resolveMediaMimeType(type: type, ext: ext, isVideo: asset.mediaType == .video))
                    file["name"] = (original.originalFilename as NSString).lastPathComponent
                    call.resolve(["kind": "file", "sessionId": session, "file": file,
                                  "metadata": self.backupMetadata(asset, filename: original.originalFilename, includeLocation: includeLocation)])
                }
            } catch {
                if let directory = try? Self.directory(session) { try? FileManager.default.removeItem(at: directory) }
                call.reject(error.localizedDescription)
            }
        }
    }

    @objc func pick(_ call: CAPPluginCall) {
        presentPicker(call, mixed: false)
    }

    @objc func pickMedia(_ call: CAPPluginCall) {
        presentPicker(call, mixed: true)
    }

    private func presentPicker(_ call: CAPPluginCall, mixed: Bool) {
        DispatchQueue.main.async {
            guard !self.saving else { call.reject("正在保存实况照片，请稍候", "BUSY"); return }
            guard let controller = self.bridge?.viewController else {
                call.reject("相册暂时无法打开，请重试"); return
            }
            // Self-heal any stale pickerCall if the previous PHPicker was dismissed without callback.
            if let stale = self.pickerCall, controller.presentedViewController == nil {
                self.pickerCall = nil
                stale.reject("已取消选择", "CANCELLED")
            }
            guard self.pickerCall == nil else { call.reject("相册选择器已打开，请先完成选择", "BUSY"); return }
            guard controller.presentedViewController == nil else {
                call.reject("相册暂时无法打开，请关闭当前弹窗后重试"); return
            }
            self.pickerCall = call
            self.mixedSelection = mixed
            var configuration = PHPickerConfiguration(photoLibrary: .shared())
            configuration.filter = mixed ? .any(of: [.images, .videos]) : .livePhotos
            configuration.selectionLimit = mixed ? 0 : 1
            configuration.preferredAssetRepresentationMode = .current
            let picker = PHPickerViewController(configuration: configuration)
            picker.delegate = self
            picker.presentationController?.delegate = self
            controller.present(picker, animated: true)
        }
    }

    public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if let call = pickerCall {
            pickerCall = nil
            call.reject("已取消选择", "CANCELLED")
        }
    }

    public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let call = pickerCall else { return }
        guard let result = results.first else { pickerCall = nil; call.reject("已取消选择", "CANCELLED"); return }
        if mixedSelection {
            let total = results.count
            Task {
                var resolved = Array<[String: Any]?>(repeating: nil, count: total)
                var errors = [String]()
                var fallbackIndices = [Int]()

                // 1. Fast path: resolve PHAsset metadata with zero disk I/O (avoids PHPicker XPC timeout for 60+ items).
                let assetIds = results.compactMap { $0.assetIdentifier }
                var assetMap = [String: PHAsset]()
                if !assetIds.isEmpty {
                    let fetched = PHAsset.fetchAssets(withLocalIdentifiers: assetIds, options: nil)
                    fetched.enumerateObjects { asset, _, _ in
                        assetMap[asset.localIdentifier] = asset
                    }
                }

                for (idx, item) in results.enumerated() {
                    if let id = item.assetIdentifier, let asset = assetMap[id],
                       let ref = self.describePickedAsset(asset, assetId: id) {
                        resolved[idx] = ref
                    } else {
                        fallbackIndices.append(idx)
                    }
                }

                // 2. Fallback path (unauthorized or Limited Photos misses): export via NSItemProvider with 3-way concurrency.
                if !fallbackIndices.isEmpty {
                    let fallbackTotal = fallbackIndices.count
                    DispatchQueue.main.async {
                        self.notifyListeners("pickMediaProgress", data: ["current": 1, "total": fallbackTotal])
                    }
                    let maxConcurrent = 3
                    var completed = 0
                    var cursor = 0
                    await withTaskGroup(of: (Int, Result<[String: Any], Error>).self) { group in
                        while cursor < min(maxConcurrent, fallbackIndices.count) {
                            let idx = fallbackIndices[cursor]
                            cursor += 1
                            let item = results[idx]
                            group.addTask {
                                do { return (idx, .success(try await self.exportPickedItemWithRetry(item))) }
                                catch { return (idx, .failure(error)) }
                            }
                        }
                        for await (idx, outcome) in group {
                            completed += 1
                            let current = min(completed + 1, fallbackTotal)
                            DispatchQueue.main.async {
                                self.notifyListeners("pickMediaProgress", data: ["current": current, "total": fallbackTotal])
                            }
                            switch outcome {
                            case .success(let payload): resolved[idx] = payload
                            case .failure(let error): errors.append(error.localizedDescription)
                            }
                            if cursor < fallbackIndices.count {
                                let nextIdx = fallbackIndices[cursor]
                                cursor += 1
                                let nextItem = results[nextIdx]
                                group.addTask {
                                    do { return (nextIdx, .success(try await self.exportPickedItemWithRetry(nextItem))) }
                                    catch { return (nextIdx, .failure(error)) }
                                }
                            }
                        }
                    }
                }

                let items = resolved.compactMap { $0 }
                DispatchQueue.main.async {
                    self.pickerCall = nil
                    call.resolve(["items": items, "errors": errors])
                }
            }
            return
        }
        guard result.itemProvider.canLoadObject(ofClass: PHLivePhoto.self) else {
            pickerCall = nil; call.reject("所选资源不包含完整实况照片"); return
        }
        result.itemProvider.loadObject(ofClass: PHLivePhoto.self) { object, error in
            guard let live = object as? PHLivePhoto else {
                DispatchQueue.main.async { self.pickerCall = nil; call.reject("实况原件读取失败，请确认 iCloud 原件已下载", nil, error) }
                return
            }
            Task {
                let session = UUID().uuidString
                do {
                    let directory = try Self.directory(session, create: true)
                    let resources = PHAssetResource.assetResources(for: live)
                    guard let photo = resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto }),
                          let video = resources.first(where: { $0.type == .pairedVideo || $0.type == .fullSizePairedVideo }) else {
                        throw Self.failure("所选照片缺少静态原件或配套视频")
                    }
                    let photoExt = UTType(photo.uniformTypeIdentifier)?.preferredFilenameExtension ?? "heic"
                    let photoURL = directory.appendingPathComponent("photo.\(photoExt)")
                    let videoURL = directory.appendingPathComponent("paired.mov")
                    try await self.export(photo, to: photoURL)
                    try await self.export(video, to: videoURL)
                    _ = try Self.checkedFile(directory, photoURL.lastPathComponent)
                    _ = try Self.checkedFile(directory, videoURL.lastPathComponent)
                    let posterURL = directory.appendingPathComponent("poster.jpg")
                    try LivePhotoComposer.writePhoto(source: photoURL, destination: posterURL, identifier: nil, maxPixels: 2048)
                    DispatchQueue.main.async {
                        self.pickerCall = nil
                        call.resolve([
                            "sessionId": session,
                            "photo": ["path": photoURL.absoluteString, "name": photoURL.lastPathComponent, "mimeType": UTType(photo.uniformTypeIdentifier)?.preferredMIMEType ?? "image/heic"],
                            "video": ["path": videoURL.absoluteString, "name": "paired.mov", "mimeType": "video/quicktime"],
                            "poster": ["path": posterURL.absoluteString, "name": "poster.jpg", "mimeType": "image/jpeg"]
                        ])
                    }
                } catch {
                    if let directory = try? Self.directory(session) { try? FileManager.default.removeItem(at: directory) }
                    DispatchQueue.main.async { self.pickerCall = nil; call.reject(error.localizedDescription, "EXPORT_FAILED", error) }
                }
            }
        }
    }

    private func isTransientCloudExportError(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        var depth = 0
        while let ns = current, depth < 5 {
            depth += 1
            let domain = ns.domain
            if domain == "CloudPhotoLibraryErrorDomain"
                || domain == "PHPhotosErrorDomain"
                || domain == NSURLErrorDomain
                || domain.contains("CloudPhotoLibrary") {
                return true
            }
            current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    private func export(_ resource: PHAssetResource, to url: URL) async throws {
        // Exponential backoff (1.5s -> 3s -> 6s) absorbs transient iCloud cloudphotod throttling/disconnects.
        let retryDelaysNs: [UInt64] = [1_500_000_000, 3_000_000_000, 6_000_000_000]
        var attempt = 0
        while true {
            try? FileManager.default.removeItem(at: url)
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            do {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                        if let error = error { continuation.resume(throwing: error) }
                        else { continuation.resume() }
                    }
                }
                return
            } catch {
                try? FileManager.default.removeItem(at: url)
                let transient = isTransientCloudExportError(error)
                if transient && attempt < retryDelaysNs.count {
                    let delay = retryDelaysNs[attempt]
                    attempt += 1
                    try await Task.sleep(nanoseconds: delay)
                    continue
                }
                if transient {
                    throw Self.failure("iCloud 原件下载繁忙，请稍后重试（CloudPhotoLibrary）")
                }
                throw error
            }
        }
    }

    private func pickPrimaryResources(for asset: PHAsset) -> (isLive: Bool, primary: PHAssetResource, pairedVideo: PHAssetResource?)? {
        let resources = PHAssetResource.assetResources(for: asset)
        if asset.mediaSubtypes.contains(.photoLive) {
            // Strictly prefer edited (.fullSize*) resources over raw originals.
            let photo = resources.first(where: { $0.type == .fullSizePhoto })
                ?? resources.first(where: { $0.type == .photo })
            let video = resources.first(where: { $0.type == .fullSizePairedVideo })
                ?? resources.first(where: { $0.type == .pairedVideo })
            if let photo = photo, let video = video {
                return (true, photo, video)
            }
        }
        if asset.mediaType == .video {
            if let video = resources.first(where: { $0.type == .fullSizeVideo })
                ?? resources.first(where: { $0.type == .video }) {
                return (false, video, nil)
            }
        }
        if let photo = resources.first(where: { $0.type == .fullSizePhoto })
            ?? resources.first(where: { $0.type == .photo })
            ?? resources.first {
            return (false, photo, nil)
        }
        return nil
    }

    private func resourceFileSize(_ resource: PHAssetResource) -> Int64 {
        if let value = resource.value(forKey: "fileSize") as? NSNumber {
            return max(0, value.int64Value)
        }
        return 0
    }

    static func resolveMediaExtension(type: UTType?, originalFilename: String, isVideo: Bool) -> String {
        if let preferred = type?.preferredFilenameExtension?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !preferred.isEmpty {
            return preferred
        }
        let origExt = (originalFilename as NSString).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !origExt.isEmpty { return origExt }
        return isVideo ? "mov" : "heic"
    }

    static func resolveMediaMimeType(type: UTType?, ext: String, isVideo: Bool) -> String {
        if let preferred = type?.preferredMIMEType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !preferred.isEmpty, preferred != "application/octet-stream" {
            return preferred
        }
        switch ext.lowercased() {
        case "heic", "heics": return "image/heic"
        case "heif", "hif": return "image/heif"
        case "dng": return "image/x-adobe-dng"
        case "raw": return "image/raw"
        case "cr2": return "image/x-canon-cr2"
        case "cr3": return "image/x-canon-cr3"
        case "nef": return "image/x-nikon-nef"
        case "arw": return "image/x-sony-arw"
        case "orf": return "image/x-olympus-orf"
        case "rw2": return "image/x-panasonic-rw2"
        case "raf": return "image/x-fuji-raf"
        case "tif", "tiff": return "image/tiff"
        case "jp2": return "image/jp2"
        case "jpg", "jpeg", "jpe": return "image/jpeg"
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "bmp": return "image/bmp"
        case "avif": return "image/avif"
        case "mov", "qt": return "video/quicktime"
        case "mp4": return "video/mp4"
        case "m4v": return "video/x-m4v"
        case "3gp": return "video/3gpp"
        case "3g2": return "video/3gpp2"
        case "mkv": return "video/x-matroska"
        case "webm": return "video/webm"
        case "avi": return "video/x-msvideo"
        default: return isVideo ? "video/quicktime" : "image/heic"
        }
    }

    private func describePickedAsset(_ asset: PHAsset, assetId: String) -> [String: Any]? {
        guard let picked = pickPrimaryResources(for: asset) else { return nil }
        let type = UTType(picked.primary.uniformTypeIdentifier)
        let isVideo = asset.mediaType == .video
        let rawName = picked.primary.originalFilename.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = Self.resolveMediaExtension(type: type, originalFilename: rawName, isVideo: isVideo)
        let fallbackName = "Media-\(assetId.prefix(8)).\(ext)"
        let name = rawName.isEmpty ? fallbackName : rawName
        let mime = Self.resolveMediaMimeType(type: type, ext: ext, isVideo: isVideo)
        var size = resourceFileSize(picked.primary)
        if let paired = picked.pairedVideo {
            size += resourceFileSize(paired)
        }
        return [
            "kind": "asset",
            "assetId": assetId,
            "mediaKind": picked.isLive ? "live" : "file",
            "name": name,
            "mimeType": mime,
            "size": size
        ]
    }

    @objc func exportPickedAsset(_ call: CAPPluginCall) {
        guard let assetId = call.getString("assetId"), !assetId.isEmpty else {
            call.reject("缺少相册资源标识"); return
        }
        Task {
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil)
            guard let asset = fetched.firstObject, let picked = self.pickPrimaryResources(for: asset) else {
                DispatchQueue.main.async { call.reject("相册中已找不到该照片或视频，可能已被删除") }
                return
            }
            let session = UUID().uuidString
            do {
                let directory = try Self.directory(session, create: true)
                do {
                    if picked.isLive, let pairedVideo = picked.pairedVideo {
                        let type = UTType(picked.primary.uniformTypeIdentifier)
                        let photoExt = type?.preferredFilenameExtension ?? "heic"
                        let photoURL = directory.appendingPathComponent("photo.\(photoExt)")
                        let videoURL = directory.appendingPathComponent("paired.mov")
                        let posterURL = directory.appendingPathComponent("poster.jpg")
                        try await self.export(picked.primary, to: photoURL)
                        try await self.export(pairedVideo, to: videoURL)
                        _ = try Self.checkedFile(directory, photoURL.lastPathComponent)
                        _ = try Self.checkedFile(directory, videoURL.lastPathComponent)
                        try LivePhotoComposer.writePhoto(source: photoURL, destination: posterURL, identifier: nil, maxPixels: 2048)
                        let rawName = picked.primary.originalFilename.trimmingCharacters(in: .whitespacesAndNewlines)
                        let payload: [String: Any] = [
                            "kind": "live",
                            "sessionId": session,
                            "name": rawName,
                            "photo": self.resource(photoURL, type?.preferredMIMEType ?? "image/heic"),
                            "video": self.resource(videoURL, "video/quicktime"),
                            "poster": self.resource(posterURL, "image/jpeg")
                        ]
                        DispatchQueue.main.async { call.resolve(payload) }
                    } else {
                        let type = UTType(picked.primary.uniformTypeIdentifier)
                        let isVideo = asset.mediaType == .video
                        let rawName = picked.primary.originalFilename.trimmingCharacters(in: .whitespacesAndNewlines)
                        let ext = Self.resolveMediaExtension(type: type, originalFilename: rawName, isVideo: isVideo)
                        let url = directory.appendingPathComponent("media.\(ext)")
                        try await self.export(picked.primary, to: url)
                        let exportedSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                        guard exportedSize > 0 else {
                            throw Self.failure("导出文件为空，请确认 iCloud 原件已下载")
                        }
                        var file = self.resource(url, Self.resolveMediaMimeType(type: type, ext: ext, isVideo: isVideo))
                        if !rawName.isEmpty {
                            let nsName = rawName as NSString
                            file["name"] = nsName.deletingPathExtension + "." + ext
                        } else {
                            file["name"] = "Media-\(session.prefix(8)).\(ext)"
                        }
                        let payload: [String: Any] = ["kind": "file", "sessionId": session, "file": file]
                        DispatchQueue.main.async { call.resolve(payload) }
                    }
                } catch {
                    try? FileManager.default.removeItem(at: directory)
                    throw error
                }
            } catch {
                DispatchQueue.main.async { call.reject(error.localizedDescription) }
            }
        }
    }

    private func exportPickedItemWithRetry(_ result: PHPickerResult) async throws -> [String: Any] {
        do {
            return try await exportPickedItem(result)
        } catch {
            try? await Task.sleep(nanoseconds: 250_000_000)
            return try await exportPickedItem(result)
        }
    }

    private func exportPickedItem(_ result: PHPickerResult) async throws -> [String: Any] {
        let provider = result.itemProvider
        let session = UUID().uuidString
        let directory = try Self.directory(session, create: true)
        do {
            if provider.canLoadObject(ofClass: PHLivePhoto.self) {
                let live: PHLivePhoto = try await withCheckedThrowingContinuation { continuation in
                    provider.loadObject(ofClass: PHLivePhoto.self) { object, error in
                        if let live = object as? PHLivePhoto { continuation.resume(returning: live) }
                        else { continuation.resume(throwing: error ?? Self.failure("实况原件读取失败，请确认 iCloud 原件已下载")) }
                    }
                }
                let resources = PHAssetResource.assetResources(for: live)
                guard let photo = resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto }),
                      let video = resources.first(where: { $0.type == .pairedVideo || $0.type == .fullSizePairedVideo }) else {
                    throw Self.failure("实况照片缺少原件，未作为普通图片上传")
                }
                let type = UTType(photo.uniformTypeIdentifier)
                let photoURL = directory.appendingPathComponent("photo.\(type?.preferredFilenameExtension ?? "heic")")
                let videoURL = directory.appendingPathComponent("paired.mov")
                let posterURL = directory.appendingPathComponent("poster.jpg")
                try await export(photo, to: photoURL)
                try await export(video, to: videoURL)
                _ = try Self.checkedFile(directory, photoURL.lastPathComponent)
                _ = try Self.checkedFile(directory, videoURL.lastPathComponent)
                try LivePhotoComposer.writePhoto(source: photoURL, destination: posterURL, identifier: nil, maxPixels: 2048)
                return ["kind": "live", "sessionId": session,
                        "photo": resource(photoURL, type?.preferredMIMEType ?? "image/heic"),
                        "video": resource(videoURL, "video/quicktime"), "poster": resource(posterURL, "image/jpeg")]
            }
            guard let type = provider.registeredTypeIdentifiers.compactMap({ UTType($0) }).first(where: { $0.conforms(to: .image) || $0.conforms(to: .movie) }) else {
                throw Self.failure("无法读取所选照片或视频")
            }
            let url = directory.appendingPathComponent("media.\(type.preferredFilenameExtension ?? "bin")")
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { source, error in
                    guard let source = source else { continuation.resume(throwing: error ?? Self.failure("相册原件导出失败")); return }
                    do {
                        // NSItemProvider deletes its temporary URL after this callback returns.
                        try FileManager.default.copyItem(at: source, to: url)
                        continuation.resume()
                    } catch { continuation.resume(throwing: error) }
                }
            }
            var file = resource(url, type.preferredMIMEType ?? "application/octet-stream")
            let suggested = (provider.suggestedName ?? "Media") as NSString
            file["name"] = suggested.deletingPathExtension + "." + (type.preferredFilenameExtension ?? "bin")
            return ["kind": "file", "sessionId": session, "file": file]
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private func resource(_ url: URL, _ mime: String) -> [String: String] {
        ["path": url.absoluteString, "name": url.lastPathComponent, "mimeType": mime]
    }

    @objc func save(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            guard !self.saving, self.pickerCall == nil else { call.reject("正在处理另一张实况照片", "BUSY"); return }
            guard let session = call.getString("sessionId"), let photoName = call.getString("photoName"), let videoName = call.getString("videoName") else {
                call.reject("缺少实况文件"); return
            }
            self.saving = true
            Task {
                do {
                    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                    guard status == .authorized || status == .limited else { throw Self.failure("请在系统设置中允许挽月云盘添加照片") }
                    let directory = try Self.directory(session)
                    let photo = try Self.checkedFile(directory, photoName)
                    let video = try Self.checkedFile(directory, videoName)
                    var importPhoto = photo
                    var importVideo = video
                    // Preserve existing Apple pairs byte-for-byte. Convert Android/manual pairs only if validation fails.
                    if !(await self.validPair(photo: photo, video: video)) {
                        let result = try await LivePhotoComposer.compose(photo: photo, video: video, directory: directory)
                        importPhoto = result.0
                        importVideo = result.1
                        guard await self.validPair(photo: importPhoto, video: importVideo) else { throw Self.failure("无法将此文件转换为系统实况照片") }
                    }
                    try await PHPhotoLibrary.shared().performChanges {
                        let request = PHAssetCreationRequest.forAsset()
                        request.addResource(with: .photo, fileURL: importPhoto, options: nil)
                        request.addResource(with: .pairedVideo, fileURL: importVideo, options: nil)
                    }
                    DispatchQueue.main.async { self.saving = false; call.resolve() }
                } catch {
                    DispatchQueue.main.async { self.saving = false; call.reject(error.localizedDescription, "SAVE_FAILED", error) }
                }
            }
        }
    }

    private func validPair(photo: URL, video: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            PHLivePhoto.request(withResourceFileURLs: [photo, video], placeholderImage: nil, targetSize: .zero, contentMode: .aspectFit) { livePhoto, info in
                if (info[PHLivePhotoInfoIsDegradedKey] as? Bool) == true { return }
                continuation.resume(returning: livePhoto != nil && info[PHLivePhotoInfoErrorKey] == nil)
            }
        }
    }

    public override func load() {
        super.load()
        // Automatically sweep orphaned temp directories left from prior crashes or forced kills.
        DispatchQueue.global(qos: .utility).async {
            Self.clearTempDirectoriesOnDisk(includeBackupDirs: false)
            NativeManualUploadManager.shared.cleanupOrphanFiles()
        }
    }

    private static let tempCacheSubdirNames: Set<String> = ["cloudlane-live", "cloudlane-export", "cloudlane-open"]

    private static func dirStats(_ dir: URL) -> (bytes: Int64, count: Int) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path),
              let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) else {
            return (0, 0)
        }
        var totalBytes: Int64 = 0
        var totalCount = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            totalBytes += Int64(values.fileSize ?? 0)
            totalCount += 1
        }
        return (totalBytes, totalCount)
    }

    private static func clearDirectoryChildren(_ dir: URL) {
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        if let children = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for child in children {
                try? FileManager.default.removeItem(at: child)
            }
        }
    }

    private static func clearCacheSubdir(_ name: String) {
        guard let cache = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false) else { return }
        clearDirectoryChildren(cache.appendingPathComponent(name, isDirectory: true))
    }

    private static func clearTempDirectoriesOnDisk(includeBackupDirs: Bool) {
        for name in tempCacheSubdirNames {
            clearCacheSubdir(name)
        }
        clearDirectoryChildren(FileManager.default.temporaryDirectory)
        if includeBackupDirs,
           let appSupport = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
            clearDirectoryChildren(appSupport.appendingPathComponent("backup-parts", isDirectory: true))
            let nativeBackup = appSupport.appendingPathComponent("cloudlane-native-backup", isDirectory: true)
            clearDirectoryChildren(nativeBackup.appendingPathComponent("staging", isDirectory: true))
            clearDirectoryChildren(nativeBackup.appendingPathComponent("parts", isDirectory: true))
        }
    }

    @objc func tempCacheStats(_ call: CAPPluginCall) {
        DispatchQueue.global(qos: .utility).async {
            var bytes: Int64 = 0
            var count = 0
            if let cache = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
                for name in Self.tempCacheSubdirNames {
                    let s = Self.dirStats(cache.appendingPathComponent(name, isDirectory: true))
                    bytes += s.bytes
                    count += s.count
                }
            }
            let tmp = Self.dirStats(FileManager.default.temporaryDirectory)
            bytes += tmp.bytes
            count += tmp.count
            if let appSupport = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
                for rel in ["backup-parts", "cloudlane-native-backup/staging", "cloudlane-native-backup/parts"] {
                    let s = Self.dirStats(appSupport.appendingPathComponent(rel, isDirectory: true))
                    bytes += s.bytes
                    count += s.count
                }
            }
            let orphan = NativeManualUploadManager.shared.orphanFilesStats()
            bytes += orphan.bytes
            count += orphan.count
            DispatchQueue.main.async {
                call.resolve(["bytes": bytes, "count": count])
            }
        }
    }

    @objc func clearTempCaches(_ call: CAPPluginCall) {
        DispatchQueue.global(qos: .utility).async {
            Self.clearTempDirectoriesOnDisk(includeBackupDirs: true)
            NativeManualUploadManager.shared.cleanupOrphanFiles()
            DispatchQueue.main.async {
                call.resolve()
            }
        }
    }

    @objc func otherCacheStats(_ call: CAPPluginCall) {
        DispatchQueue.global(qos: .utility).async {
            var bytes: Int64 = 0
            var count = 0
            if let cache = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false),
               let children = try? FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]) {
                for child in children {
                    if Self.tempCacheSubdirNames.contains(child.lastPathComponent) { continue }
                    let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    if isDir {
                        let s = Self.dirStats(child)
                        bytes += s.bytes
                        count += s.count
                    } else if let size = try? child.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                        bytes += Int64(size)
                        count += 1
                    }
                }
            }
            if let docs = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
                let offline = Self.dirStats(docs.appendingPathComponent("cloudlane-offline", isDirectory: true))
                bytes += offline.bytes
                count += offline.count
            }
            DispatchQueue.main.async {
                call.resolve(["bytes": bytes, "count": count])
            }
        }
    }

    @objc func clearOtherCaches(_ call: CAPPluginCall) {
        DispatchQueue.global(qos: .utility).async {
            URLCache.shared.removeAllCachedResponses()
            if let cache = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false),
               let children = try? FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil) {
                for child in children {
                    if Self.tempCacheSubdirNames.contains(child.lastPathComponent) { continue }
                    try? FileManager.default.removeItem(at: child)
                }
            }
            if let docs = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
                Self.clearDirectoryChildren(docs.appendingPathComponent("cloudlane-offline", isDirectory: true))
            }
            DispatchQueue.main.async {
                // Only clear WebKit HTTP/disk/memory caches — NEVER touch LocalStorage, Cookies, or IndexedDB!
                let types: Set<String> = [
                    WKWebsiteDataTypeDiskCache,
                    WKWebsiteDataTypeMemoryCache,
                    WKWebsiteDataTypeFetchCache,
                    WKWebsiteDataTypeOfflineWebApplicationCache,
                ]
                WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
                    call.resolve()
                }
            }
        }
    }

    @objc func cleanup(_ call: CAPPluginCall) {
        guard let session = call.getString("sessionId") else { call.reject("缺少临时会话"); return }
        do {
            let directory = try Self.directory(session)
            if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
            call.resolve()
        } catch { call.reject("实况临时文件清理失败", nil, error) }
    }
}


// Native file-backed URLSession tasks can finish an already scheduled PUT while
// the WebView is suspended. Server finalization and the next asset resume in JS.
final class BackupBackgroundTransfer: NSObject, URLSessionTaskDelegate {
    static let shared = BackupBackgroundTransfer()
    static let identifier = "com.wanyue.cloudlane.photo-backup"
    private var lease: UIBackgroundTaskIdentifier = .invalid
    private var running = false
    private var expiration: (() -> Void)?
    private var calls: [String: CAPPluginCall] = [:]
    private var cancelledGeneration = 0
    var completion: (() -> Void)?
    private lazy var session: URLSession = {
        // 前台直传分片专走 ephemeral URLSession，不占用系统 nsurlsessiond 后台队列，
        // 避免与 NativeBackgroundBackupManager 的后台 URLSession 互相争抢或被系统限流卡死在 0%。
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()
    private func partDirectory() throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var dir = root.appendingPathComponent("backup-parts", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        return dir
    }
    private static let notificationKey = "cloudlane.native.backupNotifications"
    func setNotifications(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.notificationKey)
        if !enabled {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ["cloudlane-backup-state"])
            center.removeDeliveredNotifications(withIdentifiers: ["cloudlane-backup-state"])
        }
    }
    private func notify(_ title: String, _ body: String) {
        guard UserDefaults.standard.bool(forKey: Self.notificationKey) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ["cloudlane-backup-state"])
        center.add(UNNotificationRequest(identifier: "cloudlane-backup-state", content: content, trigger: nil))
    }
    func begin(expire: @escaping () -> Void) {
        running = true
        expiration = expire
        acquireLease()
        if UIApplication.shared.applicationState != .active { enteredBackground() }
    }
    func enteredBackground() {
        guard running else { return }
        acquireLease()
    }
    private func acquireLease() {
        guard running, lease == .invalid else { return }
        lease = UIApplication.shared.beginBackgroundTask(withName: "Cloudlane photo backup") { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.expiration?()
                self.running = false
                self.releaseLease()
            }
        }
    }
    private func releaseLease() {
        if lease != .invalid { UIApplication.shared.endBackgroundTask(lease); lease = .invalid }
    }
    func end(state: String) {
        running = false
        expiration = nil
        releaseLease()
    }
    func cancel() {
        cancelledGeneration += 1
        let pending = calls
        calls.removeAll()
        for (_, call) in pending {
            call.reject("备份已暂停")
        }
        session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
        if let dir = try? partDirectory(),
           let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            items.forEach { try? FileManager.default.removeItem(at: $0) }
        }
        end(state: "interrupted")
    }
    func reconnect(_ handler: @escaping () -> Void) {
        // 前台已切至 ephemeral session；若旧版本残留后台会话事件，直接回调释放系统句柄。
        DispatchQueue.main.async { handler() }
    }
    func put(_ call: CAPPluginCall) {
        let startRaw = call.getDouble("start") ?? -1
        let endRaw = call.getDouble("end") ?? -1
        let start = startRaw.isFinite ? Int64(startRaw) : -1
        let end = endRaw.isFinite ? Int64(endRaw) : -1
        guard let raw = call.getString("url"), let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
              let path = call.getString("path"), let source = URL(string: path), source.isFileURL,
              let key = call.getString("key"), key.range(of: "^[0-9]+-[0-9]+$", options: .regularExpression) != nil,
              start >= 0, end > start,
              end - start <= Int64(128 * 1024 * 1024) else { call.reject("后台分片参数无效"); return }
        let wifiOnly = call.getBool("wifiOnly") ?? true
        let generation = cancelledGeneration
        session.getAllTasks { tasks in
            DispatchQueue.main.async {
                guard self.cancelledGeneration == generation else { call.reject("备份已暂停"); return }
                if tasks.contains(where: { $0.taskDescription == key && $0.state != .completed }) {
                    self.calls[key] = call
                    return
                }
                DispatchQueue.global(qos: .utility).async {
                    do {
                        let file = try self.partDirectory().appendingPathComponent(key)
                        // The bridge only reads exports from this app's own photo cache.
                        let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                        let root = cache.appendingPathComponent("cloudlane-live").resolvingSymlinksInPath().path + "/"
                        guard source.resolvingSymlinksInPath().path.hasPrefix(root) else { throw LivePhotoPlugin.failure("后台文件路径无效") }
                        try? FileManager.default.removeItem(at: file)
                        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
                            throw LivePhotoPlugin.failure("无法创建后台分片")
                        }
                        do {
                            let input = try FileHandle(forReadingFrom: source)
                            defer { try? input.close() }
                            let output = try FileHandle(forWritingTo: file)
                            defer { try? output.close() }
                            try input.seek(toOffset: UInt64(start))
                            var remaining = end - start
                            while remaining > 0 {
                                let step = Int(min(remaining, Int64(256 * 1024)))
                                let data = try input.read(upToCount: step) ?? Data()
                                guard !data.isEmpty else { throw LivePhotoPlugin.failure("后台分片读取不完整") }
                                try output.write(contentsOf: data)
                                remaining -= Int64(data.count)
                            }
                        } catch { try? FileManager.default.removeItem(at: file); throw error }
                        DispatchQueue.main.async {
                            guard self.cancelledGeneration == generation else {
                                try? FileManager.default.removeItem(at: file)
                                call.reject("备份已暂停")
                                return
                            }
                            var request = URLRequest(url: url)
                            request.httpMethod = "PUT"
                            request.allowsCellularAccess = !wifiOnly
                            request.httpShouldHandleCookies = false
                            self.calls[key] = call
                            let task = self.session.uploadTask(with: request, fromFile: file)
                            task.taskDescription = key
                            task.resume()
                        }
                    } catch {
                        DispatchQueue.main.async { call.reject(error.localizedDescription) }
                    }
                }
            }
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let key = task.taskDescription else { return }
        if let file = try? partDirectory().appendingPathComponent(key) { try? FileManager.default.removeItem(at: file) }
        let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let ok = error == nil && (200..<300).contains(code)
        let call = calls.removeValue(forKey: key)
        if ok { call?.resolve() } else { call?.reject("后台分片传输失败（HTTP \(code)）") }
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = completion
        completion = nil
        handler?()
    }
}

/// Holds an iOS UIBackgroundTask lease while the user's manual upload queue has active tasks,
/// allowing WKWebView chunked/direct uploads to keep running after switching to background.
final class ManualUploadLease {
    static let shared = ManualUploadLease()
    private var lease: UIBackgroundTaskIdentifier = .invalid
    private var active = false
    private var onExpire: (() -> Void)?

    func begin(expire: @escaping () -> Void) {
        active = true
        onExpire = expire
        acquireLease()
    }

    func enteredBackground() {
        guard active else { return }
        acquireLease()
    }

    func end() {
        active = false
        onExpire = nil
        releaseLease()
    }

    private func acquireLease() {
        guard active, lease == .invalid else { return }
        lease = UIApplication.shared.beginBackgroundTask(withName: "Cloudlane manual upload") { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let expire = self.onExpire
                self.active = false
                self.onExpire = nil
                self.releaseLease()
                expire?()
            }
        }
    }

    private func releaseLease() {
        if lease != .invalid {
            UIApplication.shared.endBackgroundTask(lease)
            lease = .invalid
        }
    }
}

// MARK: - Native Background & Screen-Locked Photo Backup Engine

private struct NativeBackupConfig: Codable {
    var enabled: Bool
    var serverOrigin: String
    var targetSpaceId: String
    var targetParentId: String
    var albums: [String]
    var order: String
    var conflictPolicy: String
    var wifiOnly: Bool
    var chargingOnly: Bool
    var includeLocation: Bool
    var notificationsEnabled: Bool
    var ledgerScope: String
}

private struct NativeCompletedStore: Codable {
    var ledgerScope: String
    var completedKeys: [String]
    var skippedKeys: [String]
    var uploadedCount: Int
}

private struct NativePendingUpload: Codable {
    var assetId: String
    var assetKey: String
    var ledgerScope: String
    var isLive: Bool
    var sessionDir: String
    var stem: String
    var currentRole: String
    var filePath: String
    var fileName: String
    var mimeType: String
    var fileSize: Int
    var sha256: String
    var uploadId: String
    var uploadMode: String
    var chunkSize: Int
    var chunkCount: Int
    var currentChunk: Int
    var received: [Int]
    var photoNodeId: String?
    var photoVersionId: String?
    var photoSha256: String?
    var videoNodeId: String?
    var photoPath: String?
    var photoName: String?
    var photoMime: String?
    var videoPath: String?
    var posterPath: String?
    var uploadedInRun: Int
    var tempUploadFile: String?
    var activeTaskId: String?
    var createdAt: TimeInterval
    var updatedAt: TimeInterval
}

final class NativeBackgroundBackupManager: NSObject, URLSessionTaskDelegate {
    static let shared = NativeBackgroundBackupManager()
    static let processingTaskId = "com.wanyue.cloudlane.photo-backup.processing"
    static let refreshTaskId = "com.wanyue.cloudlane.photo-backup.refresh"
    static let sessionIdentifier = "com.wanyue.cloudlane.photo-backup.native"

    private static let configKey = "cloudlane.native.bgBackup.config.v1"
    private static let tokenRefreshedKey = "cloudlane.native.bgBackup.tokenRefreshed.v1"
    private static let diagnosticKey = "cloudlane.native.bgBackup.lastDiag.v1"
    private static let keychainService = "com.wanyue.cloudlane.photo-backup-auth.v1"
    private static let maxBatchAssets = 6
    private static let maxStagingBytes: Int64 = 150 * 1024 * 1024
    private static let pendingTTLSeconds: TimeInterval = 24 * 3600
    private static let minRemainingBgSeconds: TimeInterval = 6.0
    private static let maxFillDurationSeconds: TimeInterval = 18.0
    private static let finalizeTimeoutCode = 1010

    private let workQueue = DispatchQueue(label: "com.wanyue.cloudlane.native-backup", qos: .utility)
    private var isAppActive = true
    private var bgGeneration = 0
    private var isFillingBatch = false
    private var needsRefill = false
    private var inFlightExportKeys: Set<String> = []
    private var inFlightSessionDirs: Set<String> = []
    private var activeBGTask: BGTask?
    private var bgLease: UIBackgroundTaskIdentifier = .invalid
    private var bgSessionCompletion: (() -> Void)?
    private var activeAsyncOps = 0
    private var bgEventsFinished = false
    private var consecutiveFailures = 0
    private var runUploadedCount = 0

    private let refreshLock = NSLock()
    private var inFlightRefreshTask: Task<Bool, Never>?

    private func beginBackgroundWorkLocked() {
        activeAsyncOps += 1
        beginLease()
    }

    private func endBackgroundWorkLocked() {
        activeAsyncOps = max(0, activeAsyncOps - 1)
        if activeAsyncOps == 0 {
            flushBgSessionCompletionIfReadyLocked()
            if !isFillingBatch {
                endLease()
            }
        }
    }

    private func flushBgSessionCompletionIfReadyLocked() {
        guard bgEventsFinished, activeAsyncOps == 0, !isFillingBatch, let handler = bgSessionCompletion else { return }
        bgSessionCompletion = nil
        bgEventsFinished = false
        DispatchQueue.main.async { handler() }
    }

    private func shouldKeepRunningOnForeground(_ entry: NativePendingUpload) -> Bool {
        (entry.chunkCount > 1 && !entry.received.isEmpty) || (entry.isLive && entry.photoNodeId != nil)
    }

    private func notifyForegroundBackupUpdated() {
        DispatchQueue.main.async {
            for scene in UIApplication.shared.connectedScenes {
                guard let windowScene = scene as? UIWindowScene else { continue }
                for window in windowScene.windows {
                    if let vc = window.rootViewController as? CloudlaneViewController {
                        vc.webView?.evaluateJavaScript("window.dispatchEvent(new Event('cloudlane-native-backup-updated'))", completionHandler: nil)
                        return
                    }
                }
            }
        }
    }

    private func recordDiag(_ step: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        let line = "\(f.string(from: Date())) \(step)"
        UserDefaults.standard.set(line, forKey: Self.diagnosticKey)
    }

    private func clearDiag() {
        UserDefaults.standard.removeObject(forKey: Self.diagnosticKey)
    }

    private func friendlyTransferFailure(error: Error?, statusCode: Int) -> String {
        if let urlErr = error as? URLError {
            switch urlErr.code {
            case .notConnectedToInternet, .dataNotAllowed: return "网络不可用，等待恢复后重试"
            case .timedOut: return "网络连接超时，稍后自动重试"
            case .networkConnectionLost: return "网络连接中断，稍后自动重试"
            case .cannotFindHost, .cannotConnectToHost: return "无法连接服务器，稍后自动重试"
            default: break
            }
        }
        switch statusCode {
        case 401, 403: return "登录状态失效，请打开 App 重新登录"
        case 413: return "云端存储空间不足"
        case 429: return "请求过于频繁，稍后自动重试"
        case 500..<600: return "服务器暂时繁忙，稍后自动重试"
        default:
            let errDesc = error?.localizedDescription ?? (statusCode > 0 ? "HTTP \(statusCode)" : "未知错误")
            return "传输失败：\(String(errDesc.prefix(48)))"
        }
    }

    private func readDiag() -> String {
        UserDefaults.standard.string(forKey: Self.diagnosticKey) ?? ""
    }

    private lazy var uploadSession: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForResource = 3600
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private lazy var apiSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 90
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config)
    }()

    // MARK: - App Lifecycle & BGTask Registration

    func registerBackgroundTasks() {
        let activeNow = Thread.isMainThread ? (UIApplication.shared.applicationState == .active) : false
        workQueue.async {
            self.isAppActive = activeNow
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.processingTaskId, using: nil) { [weak self] task in
            self?.handleBGTask(task)
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTaskId, using: nil) { [weak self] task in
            self?.handleBGTask(task)
        }
        _ = uploadSession
    }

    func reconnect(_ completionHandler: @escaping () -> Void) {
        let activeNow = Thread.isMainThread ? (UIApplication.shared.applicationState == .active) : false
        workQueue.async {
            if !activeNow {
                self.isAppActive = false
            }
            self.bgSessionCompletion = completionHandler
            _ = self.uploadSession
        }
    }

    func handleBecameActive() {
        ensureBatteryMonitoringOnMain()
        workQueue.async {
            self.isAppActive = true
            self.bgGeneration += 1
            self.consecutiveFailures = 0
            self.isFillingBatch = false
            self.needsRefill = false
            self.reconcileOnForegroundLocked()
            self.endLease()
        }
    }

    func handleEnteredBackground() {
        // 必须在 sceneDidEnterBackground 返回前于主线程同步申请 UIBackgroundTask，
        // 否则锁屏瞬间 iOS 会立刻挂起进程，导致异步队列中的 beginBackgroundTask 根本来不及执行。
        beginLease()
        ensureBatteryMonitoringOnMain()
        workQueue.async {
            self.isAppActive = false
            self.bgGeneration += 1
            let gen = self.bgGeneration
            self.consecutiveFailures = 0
            self.runUploadedCount = 0
            guard let config = self.loadConfig() else {
                self.cancelScheduledBGTasks()
                self.purgeAllPendingAndGarbageLocked(config: nil)
                self.endLease()
                return
            }
            if !config.enabled {
                self.clearDiag()
                self.cancelScheduledBGTasks()
                self.purgeAllPendingAndGarbageLocked(config: config)
                self.endLease()
                return
            }
            if let reason = self.ineligibleReason(config) {
                self.recordDiag("已暂停（\(reason)）")
                self.cancelScheduledBGTasks()
                self.purgeAllPendingAndGarbageLocked(config: config)
                self.endLease()
                return
            }
            self.recordDiag("正在检查待备份项")
            // 始终保留 BGTask 调度（即使当前未插电，requiresExternalPower 会在插电后唤醒）
            self.scheduleBackgroundTasks(for: config)
            self.beginBackgroundWorkLocked()
            self.checkChargingIfNeeded(config: config) { [weak self] chargingOk in
                guard let self = self else { return }
                self.workQueue.async {
                    guard chargingOk, !self.isAppActive, self.bgGeneration == gen else {
                        if !chargingOk { self.recordDiag("等待接入电源后继续") }
                        self.endBackgroundWorkLocked()
                        return
                    }
                    Task { [weak self] in
                        guard let self = self else { return }
                        defer {
                            self.workQueue.async { self.endBackgroundWorkLocked() }
                        }
                        await self.reconcileBeforeBackgroundRunAsync(config: config)
                        await self.fillBatchAsync(config: config, generation: gen)
                    }
                }
            }
        }
    }

    // MARK: - JS Bridge Config & Ledger Sync

    func syncConfig(from call: CAPPluginCall) {
        let enabled = call.getBool("enabled") ?? false
        let serverOrigin = (call.getString("serverOrigin") ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let targetSpaceId = call.getString("targetSpaceId") ?? ""
        let targetParentId = call.getString("targetParentId") ?? "0"
        let albums = call.getArray("albums", String.self) ?? []
        let order = call.getString("order") == "OLDEST" ? "OLDEST" : "NEWEST"
        let conflictPolicy = call.getString("conflictPolicy") ?? "KEEP_BOTH"
        let wifiOnly = call.getBool("wifiOnly") ?? true
        let chargingOnly = call.getBool("chargingOnly") ?? false
        let includeLocation = call.getBool("includeLocation") ?? false
        let notificationsEnabled = call.getBool("notificationsEnabled") ?? false
        let ledgerScope = call.getString("ledgerScope") ?? ""
        let accessToken = call.getString("accessToken") ?? ""
        let refreshToken = call.getString("refreshToken") ?? ""
        let backedUpKeys = call.getArray("backedUpKeys", String.self)

        workQueue.async {
            let previousScope = self.loadConfig()?.ledgerScope
            let config = NativeBackupConfig(
                enabled: enabled,
                serverOrigin: serverOrigin,
                targetSpaceId: targetSpaceId,
                targetParentId: targetParentId.isEmpty ? "0" : targetParentId,
                albums: albums,
                order: order,
                conflictPolicy: conflictPolicy,
                wifiOnly: wifiOnly,
                chargingOnly: chargingOnly,
                includeLocation: includeLocation,
                notificationsEnabled: notificationsEnabled,
                ledgerScope: ledgerScope
            )
            self.saveConfig(config)
            // Do not let a stale JS config sync clobber fresher tokens rotated in the background
            // before JS has drained them via drainCompleted().
            if !UserDefaults.standard.bool(forKey: Self.tokenRefreshedKey) {
                if !accessToken.isEmpty { self.storeSecret(accessToken, account: "accessToken") }
                if !refreshToken.isEmpty { self.storeSecret(refreshToken, account: "refreshToken") }
            }
            if let keys = backedUpKeys, !ledgerScope.isEmpty {
                self.saveKnownLedger(scope: ledgerScope, keys: keys)
            }
            if enabled && !serverOrigin.isEmpty && !targetSpaceId.isEmpty && !albums.isEmpty {
                if let prev = previousScope, !prev.isEmpty, prev != ledgerScope {
                    self.purgeAllPendingAndGarbageLocked(config: config)
                }
                self.scheduleBackgroundTasks(for: config)
                // 若 syncConfig 在切后台之后才到达，且当前尚无排队任务，立刻补发后台填装
                if !self.isAppActive && self.canConfigureBackgroundTasks(config) && self.loadPendingQueue().isEmpty && !self.isFillingBatch {
                    let gen = self.bgGeneration
                    self.recordDiag("配置已更新，继续后台备份")
                    self.beginBackgroundWorkLocked()
                    Task { [weak self] in
                        guard let self = self else { return }
                        defer { self.workQueue.async { self.endBackgroundWorkLocked() } }
                        await self.reconcileBeforeBackgroundRunAsync(config: config)
                        await self.fillBatchAsync(config: config, generation: gen)
                    }
                }
            } else {
                if !enabled { self.clearDiag() }
                self.cancelScheduledBGTasks()
                self.purgeAllPendingAndGarbageLocked(config: config)
            }
        }
    }

    private let refreshGroup = DispatchGroup()

    private func readLatestSecret(account: String) -> String? {
        if let mirrored = UserDefaults.standard.string(forKey: "CapacitorStorage.cloudlane.\(account)"), !mirrored.isEmpty {
            return mirrored
        }
        return readSecret(account: account)
    }

    func drainCompleted() -> [String: Any] {
        // Wait briefly if a background refreshAccessToken() is currently in-flight so JS
        // receives the rotated tokens instead of racing with the old refreshToken.
        _ = refreshGroup.wait(timeout: .now() + 1.0)
        return workQueue.sync {
            let store = loadCompletedStore()
            let refreshed = UserDefaults.standard.bool(forKey: Self.tokenRefreshedKey)
            let activeScope = loadConfig()?.ledgerScope ?? ""
            let inFlightKeys = loadPendingQueue()
                .filter {
                    $0.activeTaskId != nil
                    && shouldKeepRunningOnForeground($0)
                    && (activeScope.isEmpty || $0.ledgerScope == activeScope)
                }
                .map { $0.assetKey }
            var result: [String: Any] = [
                "ledgerScope": store?.ledgerScope ?? "",
                "configScope": loadConfig()?.ledgerScope ?? "",
                "completedKeys": store?.completedKeys ?? [],
                "skippedKeys": store?.skippedKeys ?? [],
                "inFlightKeys": inFlightKeys,
                "uploadedCount": store?.uploadedCount ?? 0,
                "lastDiagnostic": readDiag()
            ]
            if refreshed {
                if let access = readLatestSecret(account: "accessToken"), !access.isEmpty { result["accessToken"] = access }
                if let refresh = readLatestSecret(account: "refreshToken"), !refresh.isEmpty { result["refreshToken"] = refresh }
                UserDefaults.standard.set(false, forKey: Self.tokenRefreshedKey)
            }
            if let store = store, !store.completedKeys.isEmpty || !store.skippedKeys.isEmpty || store.uploadedCount > 0 {
                // Merge into knownLedger before clearing completed buffer.
                var merged = loadKnownLedger(scope: store.ledgerScope)
                for key in store.completedKeys { merged.insert(key) }
                for key in store.skippedKeys { merged.insert("skip:" + key) }
                saveKnownLedger(scope: store.ledgerScope, keys: Array(merged))
                clearCompletedStore()
            }
            return result
        }
    }

    func clearConfig() {
        workQueue.async {
            let oldConfig = self.loadConfig()
            UserDefaults.standard.removeObject(forKey: Self.configKey)
            UserDefaults.standard.removeObject(forKey: Self.tokenRefreshedKey)
            self.clearDiag()
            self.deleteSecret(account: "accessToken")
            self.deleteSecret(account: "refreshToken")
            self.cancelScheduledBGTasks()
            self.purgeAllPendingAndGarbageLocked(config: oldConfig)
            self.clearCompletedStore()
            if let url = self.ledgerFileURL() { try? FileManager.default.removeItem(at: url) }
            self.endLease()
        }
    }

    // MARK: - BGTaskScheduler

    private func scheduleBackgroundTasks(for config: NativeBackupConfig) {
        guard config.enabled, !config.serverOrigin.isEmpty, !config.targetSpaceId.isEmpty, !config.albums.isEmpty else { return }
        let processing = BGProcessingTaskRequest(identifier: Self.processingTaskId)
        processing.requiresNetworkConnectivity = true
        processing.requiresExternalPower = config.chargingOnly
        processing.earliestBeginDate = Date(timeIntervalSinceNow: 60)
        try? BGTaskScheduler.shared.submit(processing)

        let refresh = BGAppRefreshTaskRequest(identifier: Self.refreshTaskId)
        refresh.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(refresh)
    }

    private func cancelScheduledBGTasks() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.processingTaskId)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskId)
    }

    private func handleBGTask(_ task: BGTask) {
        workQueue.async {
            self.isAppActive = false
            self.activeBGTask = task
            self.consecutiveFailures = 0
            task.expirationHandler = { [weak self] in
                self?.workQueue.async {
                    self?.needsRefill = false
                    self?.finishBGTaskLocked(success: true)
                }
            }
            guard let config = self.loadConfig(), self.canRun(config) else {
                self.finishBGTaskLocked(success: true)
                return
            }
            self.scheduleBackgroundTasks(for: config)
            self.beginBackgroundWorkLocked()
            Task { [weak self] in
                guard let self = self else { return }
                defer {
                    self.workQueue.async {
                        self.endBackgroundWorkLocked()
                        let hasActive = self.loadPendingQueue().contains { $0.activeTaskId != nil }
                        if !hasActive {
                            self.finishBGTaskLocked(success: self.consecutiveFailures == 0)
                        }
                    }
                }
                await self.reconcileBeforeBackgroundRunAsync(config: config)
                await self.fillBatchAsync(config: config)
            }
        }
    }

    private func finishBGTaskLocked(success: Bool) {
        if let task = activeBGTask {
            activeBGTask = nil
            task.setTaskCompleted(success: success)
        }
        if activeAsyncOps == 0 && !isFillingBatch {
            flushBgSessionCompletionIfReadyLocked()
            endLease()
        }
    }

    private func beginLease() {
        let startLease = {
            guard self.bgLease == .invalid else { return }
            self.bgLease = UIApplication.shared.beginBackgroundTask(withName: "Cloudlane native backup handoff") { [weak self] in
                self?.endLease()
            }
        }
        if Thread.isMainThread {
            startLease()
        } else {
            DispatchQueue.main.async(execute: startLease)
        }
    }

    private func endLease() {
        DispatchQueue.main.async {
            if self.bgLease != .invalid {
                UIApplication.shared.endBackgroundTask(self.bgLease)
                self.bgLease = .invalid
            }
        }
    }

    // MARK: - Eligibility & Environment Guards

    private func photoAuthorized() -> Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    private var cachedIsCharging: Bool = false
    private var assetBackoffUntil: [String: TimeInterval] = [:]
    private var batteryObserverInstalled: Bool = false

    private func ensureBatteryMonitoringOnMain() {
        DispatchQueue.main.async {
            if !self.batteryObserverInstalled {
                self.batteryObserverInstalled = true
                UIDevice.current.isBatteryMonitoringEnabled = true
                NotificationCenter.default.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                    let st = UIDevice.current.batteryState
                    self?.workQueue.async {
                        self?.cachedIsCharging = (st == .charging || st == .full)
                    }
                }
            }
            let st = UIDevice.current.batteryState
            self.workQueue.async {
                self.cachedIsCharging = (st == .charging || st == .full)
            }
        }
    }

    private func isCharging() -> Bool {
        // 严禁在 workQueue 上同步等待主线程，避免与 drainCompleted 发生 AB-BA 死锁
        ensureBatteryMonitoringOnMain()
        return cachedIsCharging
    }

    private func checkNetwork(wifiOnly: Bool, completion: @escaping (Bool) -> Void) {
        let monitor = NWPathMonitor()
        var resolved = false
        let lock = NSLock()
        monitor.pathUpdateHandler = { path in
            lock.lock()
            let already = resolved
            resolved = true
            lock.unlock()
            guard !already else { return }
            monitor.cancel()
            let ok = path.status == .satisfied && (!wifiOnly || path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
            completion(ok)
        }
        monitor.start(queue: workQueue)
        workQueue.asyncAfter(deadline: .now() + 1.5) {
            lock.lock()
            let already = resolved
            resolved = true
            lock.unlock()
            guard !already else { return }
            monitor.cancel()
            // 仅 Wi-Fi 模式下探测超时时保守拒绝，避免蜂窝网络偷跑 iCloud 流量
            completion(!wifiOnly)
        }
    }

    private func ineligibleReason(_ config: NativeBackupConfig) -> String? {
        if !config.enabled { return "未开启自动备份" }
        if config.serverOrigin.isEmpty { return "服务器地址为空" }
        if config.targetSpaceId.isEmpty { return "未选择目标空间" }
        if config.albums.isEmpty { return "未选择备份相册" }
        if !photoAuthorized() { return "无相册权限" }
        if (readLatestSecret(account: "accessToken") ?? "").isEmpty { return "缺少登录凭证" }
        return nil
    }

    private func canConfigureBackgroundTasks(_ config: NativeBackupConfig) -> Bool {
        ineligibleReason(config) == nil
    }

    private func checkChargingIfNeeded(config: NativeBackupConfig, completion: @escaping (Bool) -> Void) {
        if !config.chargingOnly {
            completion(true)
            return
        }
        DispatchQueue.main.async {
            if !self.batteryObserverInstalled {
                self.batteryObserverInstalled = true
                UIDevice.current.isBatteryMonitoringEnabled = true
                NotificationCenter.default.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                    let st = UIDevice.current.batteryState
                    self?.workQueue.async {
                        self?.cachedIsCharging = (st == .charging || st == .full)
                    }
                }
            }
            let st = UIDevice.current.batteryState
            let ok = (st == .charging || st == .full)
            self.workQueue.async {
                self.cachedIsCharging = ok
                completion(ok)
            }
        }
    }

    private func canRun(_ config: NativeBackupConfig) -> Bool {
        guard canConfigureBackgroundTasks(config) else { return false }
        if config.chargingOnly && !isCharging() { return false }
        return true
    }

    // MARK: - Reconciliation, Garbage Sweeping & Resource Budgets

    private func uploadSessionAllTasks() async -> [URLSessionTask] {
        await withCheckedContinuation { cont in
            uploadSession.getAllTasks { tasks in
                cont.resume(returning: tasks)
            }
        }
    }

    private func checkNetworkAsync(wifiOnly: Bool) async -> Bool {
        await withCheckedContinuation { cont in
            checkNetwork(wifiOnly: wifiOnly) { ok in
                cont.resume(returning: ok)
            }
        }
    }

    private func checkChargingAsync(config: NativeBackupConfig) async -> Bool {
        await withCheckedContinuation { cont in
            checkChargingIfNeeded(config: config) { ok in
                cont.resume(returning: ok)
            }
        }
    }

    private func readBackgroundTimeRemainingAsync() async -> TimeInterval {
        await MainActor.run {
            UIApplication.shared.backgroundTimeRemaining
        }
    }

    private func hasSystemBackgroundHandlerAsync() async -> Bool {
        await withCheckedContinuation { cont in
            self.workQueue.async {
                cont.resume(returning: self.bgSessionCompletion != nil || self.activeBGTask != nil)
            }
        }
    }

    private func hasEnoughBackgroundTime(fillStart: Date) async -> Bool {
        if Date().timeIntervalSince(fillStart) >= Self.maxFillDurationSeconds {
            return false
        }
        // 锁屏状态下通过 handleEventsForBackgroundURLSession 或 BGTask 唤醒时，
        // UIApplication.backgroundTimeRemaining 可能返回 0，不能据此误判中断填装。
        if await hasSystemBackgroundHandlerAsync() {
            return true
        }
        let remaining = await readBackgroundTimeRemainingAsync()
        return remaining == .greatestFiniteMagnitude || remaining <= 0 || remaining > Self.minRemainingBgSeconds
    }

    private func isTransientNetworkError(_ error: Error) -> Bool {
        if error is URLError { return true }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return true }
        return ns.code == 401 || ns.code == 403 || ns.code == 408 || ns.code == 429 || (500..<600).contains(ns.code)
    }

    private func directorySizeBytes(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private func currentDiskUsageBytes() -> Int64 {
        let stagingSize = (try? stagingDirectory()).map { directorySizeBytes($0) } ?? 0
        let partsSize = (try? partDirectory()).map { directorySizeBytes($0) } ?? 0
        return stagingSize + partsSize
    }

    private func sweepOrphanFilesLocked(activeEntries: [NativePendingUpload], liveTaskDescriptions: Set<String>) {
        let fm = FileManager.default
        let keepSessionDirs = Set(activeEntries.map { URL(fileURLWithPath: $0.sessionDir).standardizedFileURL.path })
            .union(inFlightSessionDirs.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        if let sDir = try? stagingDirectory(),
           let items = try? fm.contentsOfDirectory(at: sDir, includingPropertiesForKeys: nil) {
            for item in items {
                let path = item.standardizedFileURL.path
                if !keepSessionDirs.contains(path) {
                    try? fm.removeItem(at: item)
                }
            }
        }
        var keepPartFiles = Set<String>()
        for entry in activeEntries {
            if let tid = entry.activeTaskId, liveTaskDescriptions.contains(tid),
               let temp = entry.tempUploadFile, !temp.isEmpty {
                keepPartFiles.insert(URL(fileURLWithPath: temp).standardizedFileURL.path)
            }
        }
        if let pDir = try? partDirectory(),
           let items = try? fm.contentsOfDirectory(at: pDir, includingPropertiesForKeys: nil) {
            for item in items {
                let path = item.standardizedFileURL.path
                if !keepPartFiles.contains(path) {
                    try? fm.removeItem(at: item)
                }
            }
        }
        if let legacy = legacyPendingFileURL(), fm.fileExists(atPath: legacy.path) {
            try? fm.removeItem(at: legacy)
        }
    }

    private func purgeAllPendingAndGarbageLocked(config: NativeBackupConfig?) {
        let existing = loadPendingQueue()
        for entry in existing {
            if let cfg = config, !entry.uploadId.isEmpty {
                cancelRemoteUpload(uploadId: entry.uploadId, config: cfg)
            }
            if let temp = entry.tempUploadFile { try? FileManager.default.removeItem(atPath: temp) }
            cleanupSessionDir(entry.sessionDir)
        }
        savePendingQueue([])
        uploadSession.getAllTasks { [weak self] tasks in
            tasks.forEach { $0.cancel() }
            self?.workQueue.async {
                self?.sweepOrphanFilesLocked(activeEntries: [], liveTaskDescriptions: [])
            }
        }
    }

    private func reconcileOnForegroundLocked() {
        uploadSession.getAllTasks { [weak self] tasks in
            guard let self = self else { return }
            self.workQueue.async {
                guard self.isAppActive else { return }
                let config = self.loadConfig()
                var liveByDesc: [String: URLSessionTask] = [:]
                for t in tasks where t.state == .running || t.state == .suspended {
                    if let d = t.taskDescription, !d.isEmpty { liveByDesc[d] = t }
                }
                let queue = self.loadPendingQueue()
                var surviving: [NativePendingUpload] = []
                var survivingDescs = Set<String>()
                for entry in queue {
                    let liveTask = entry.activeTaskId.flatMap { liveByDesc[$0] }
                    // 保留已有分片进度的多片大视频与已传完照片轨的实况照片继续收尾，避免浪费流量或在云端留下孤立实况原件；
                    // 其余单张排队图或暂停项在切回前台时立即取消并清理临时文件，避免反复切前后台时堆积 nsurlsessiond 任务。
                    if let live = liveTask, live.state == .running, self.shouldKeepRunningOnForeground(entry) {
                        surviving.append(entry)
                        if let d = live.taskDescription { survivingDescs.insert(d) }
                    } else {
                        liveTask?.cancel()
                        if let cfg = config, !entry.uploadId.isEmpty, entry.received.isEmpty {
                            self.cancelRemoteUpload(uploadId: entry.uploadId, config: cfg)
                        }
                        if let temp = entry.tempUploadFile { try? FileManager.default.removeItem(atPath: temp) }
                        self.cleanupSessionDir(entry.sessionDir)
                    }
                }
                // 取消任何无主游离任务
                for (desc, task) in liveByDesc where !survivingDescs.contains(desc) {
                    task.cancel()
                }
                self.savePendingQueue(surviving)
                self.sweepOrphanFilesLocked(activeEntries: surviving, liveTaskDescriptions: survivingDescs)
            }
        }
    }

    private func reconcileBeforeBackgroundRunAsync(config: NativeBackupConfig) async {
        let tasks = await uploadSessionAllTasks()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.workQueue.async {
                let now = Date().timeIntervalSince1970
                var liveByDesc: [String: URLSessionTask] = [:]
                for t in tasks where t.state == .running || t.state == .suspended {
                    if let d = t.taskDescription, !d.isEmpty { liveByDesc[d] = t }
                }
                let queue = self.loadPendingQueue()
                var surviving: [NativePendingUpload] = []
                var survivingDescs = Set<String>()
                for var entry in queue {
                    let expired = (now - entry.updatedAt) > Self.pendingTTLSeconds
                    let wrongScope = entry.ledgerScope != config.ledgerScope
                    let allUploaded = !entry.uploadId.isEmpty && entry.received.count >= entry.chunkCount
                    let fileMissing = !allUploaded && !FileManager.default.fileExists(atPath: entry.filePath)
                    if expired || wrongScope || fileMissing {
                        if let tid = entry.activeTaskId { liveByDesc[tid]?.cancel() }
                        if !entry.uploadId.isEmpty && !allUploaded {
                            self.cancelRemoteUpload(uploadId: entry.uploadId, config: config)
                        }
                        if let temp = entry.tempUploadFile { try? FileManager.default.removeItem(atPath: temp) }
                        self.cleanupSessionDir(entry.sessionDir)
                        continue
                    }
                    if let tid = entry.activeTaskId {
                        if liveByDesc[tid] != nil {
                            survivingDescs.insert(tid)
                        } else {
                            // 系统重启或进程被杀导致 URLSession 任务丢失：保留已上传分片进度，清除失效任务句柄与残片
                            entry.activeTaskId = nil
                            if let temp = entry.tempUploadFile {
                                try? FileManager.default.removeItem(atPath: temp)
                                entry.tempUploadFile = nil
                            }
                            entry.updatedAt = now
                        }
                    }
                    surviving.append(entry)
                }
                for (desc, task) in liveByDesc where !survivingDescs.contains(desc) {
                    task.cancel()
                }
                self.savePendingQueue(surviving)
                if !self.isFillingBatch && self.inFlightExportKeys.isEmpty && self.inFlightSessionDirs.isEmpty {
                    self.sweepOrphanFilesLocked(activeEntries: surviving, liveTaskDescriptions: survivingDescs)
                }
                cont.resume()
            }
        }
    }

    // MARK: - Native Batch Upload Pipeline

    private func fillBatchAsync(config: NativeBackupConfig, generation: Int? = nil) async {
        let (shouldStart, activeGen): (Bool, Int) = await withCheckedContinuation { cont in
            self.workQueue.async {
                let targetGen = generation ?? self.bgGeneration
                guard !self.isAppActive, self.bgGeneration == targetGen, self.consecutiveFailures < 3, self.canConfigureBackgroundTasks(config) else {
                    cont.resume(returning: (false, targetGen))
                    return
                }
                if self.isFillingBatch {
                    self.needsRefill = true
                    cont.resume(returning: (false, targetGen))
                    return
                }
                self.isFillingBatch = true
                self.needsRefill = false
                self.beginBackgroundWorkLocked()
                cont.resume(returning: (true, targetGen))
            }
        }
        guard shouldStart else { return }

        defer {
            self.workQueue.async {
                if self.bgGeneration == activeGen {
                    self.isFillingBatch = false
                    self.needsRefill = false
                }
                self.endBackgroundWorkLocked()
            }
        }

        let fillStart = Date()
        var keepLooping = true
        while keepLooping {
            keepLooping = false

            let canProceed: Bool = await withCheckedContinuation { cont in
                self.workQueue.async {
                    cont.resume(returning: !self.isAppActive && self.bgGeneration == activeGen && self.consecutiveFailures < 3 && self.canConfigureBackgroundTasks(config))
                }
            }
            guard canProceed else { break }
            guard await hasEnoughBackgroundTime(fillStart: fillStart) else {
                self.recordDiag("已暂停，等待系统再次唤醒继续")
                break
            }
            guard await checkChargingAsync(config: config) else {
                self.recordDiag("等待接入电源后继续")
                break
            }
            guard await checkNetworkAsync(wifiOnly: config.wifiOnly) else {
                self.recordDiag(config.wifiOnly ? "等待 Wi-Fi 连接后继续" : "当前无网络，等待恢复后继续")
                self.workQueue.async { self.scheduleBackgroundTasks(for: config) }
                break
            }

            // 1) 优先恢复因瞬时断网、重启或合并超时而暂停的既有会话（复用已传分片，零流量浪费）
            let pausedEntries: [NativePendingUpload] = await withCheckedContinuation { cont in
                self.workQueue.async {
                    let all = self.loadPendingQueue()
                    let paused = all.filter { $0.activeTaskId == nil }.sorted { $0.createdAt < $1.createdAt }
                    cont.resume(returning: paused)
                }
            }
            var hitTransientOffline = false
            for var entry in pausedEntries {
                let stillBg: Bool = await withCheckedContinuation { cont in
                    self.workQueue.async { cont.resume(returning: !self.isAppActive && self.bgGeneration == activeGen && self.consecutiveFailures < 3) }
                }
                guard stillBg, await hasEnoughBackgroundTime(fillStart: fillStart) else { break }
                do {
                    try await self.scheduleNextChunk(state: &entry, config: config)
                } catch let err as NSError where err.code == Self.finalizeTimeoutCode {
                    // 服务端仍在合并：保留记录，留待下次唤醒继续查询，避免重传
                    entry.activeTaskId = nil
                    entry.updatedAt = Date().timeIntervalSince1970
                    await self.upsertPendingUploadAsync(entry)
                } catch {
                    if self.isTransientNetworkError(error) {
                        self.workQueue.async { self.consecutiveFailures += 1 }
                        hitTransientOffline = true
                        break
                    }
                    await self.dropFailedPendingAsync(state: entry, config: config, backoff: true)
                }
            }
            if hitTransientOffline { break }

            // 2) 批量预装新资产到 URLSession.background，受最大并发数(6)、磁盘上限(150MB)与剩余后台时间三重约束
            let (currentActiveCount, excludingKeys): (Int, Set<String>) = await withCheckedContinuation { cont in
                self.workQueue.async {
                    let all = self.loadPendingQueue()
                    let keys = Set(all.map { $0.assetKey }).union(self.inFlightExportKeys)
                    cont.resume(returning: (all.count + self.inFlightExportKeys.count, keys))
                }
            }
            let slots = Self.maxBatchAssets - currentActiveCount
            if slots <= 0 { break }
            if currentActiveCount > 0 && currentDiskUsageBytes() >= Self.maxStagingBytes { break }

            let candidates: [PHAsset] = await withCheckedContinuation { cont in
                self.workQueue.async {
                    guard let latest = self.loadConfig(), latest.ledgerScope == config.ledgerScope, self.canConfigureBackgroundTasks(latest) else {
                        cont.resume(returning: [])
                        return
                    }
                    cont.resume(returning: self.findNextUnbackedAssets(config: latest, limit: slots, excluding: excludingKeys))
                }
            }
            if candidates.isEmpty {
                let noPending: Bool = await withCheckedContinuation { cont in
                    self.workQueue.async {
                        let empty = self.loadPendingQueue().isEmpty && self.inFlightExportKeys.isEmpty
                        if empty {
                            self.recordDiag(self.runUploadedCount > 0 ? "已完成 \(self.runUploadedCount) 项，已是最新" : "已是最新，暂无待备份项")
                        }
                        if empty && self.runUploadedCount > 0 {
                            self.notifyCompleted(config: config, count: self.runUploadedCount)
                            self.runUploadedCount = 0
                        }
                        if empty { self.finishBGTaskLocked(success: true) }
                        cont.resume(returning: empty)
                    }
                }
                if noPending { break }
                break
            }

            var scheduledInLoop = 0
            for asset in candidates {
                let stillEligible: Bool = await withCheckedContinuation { cont in
                    self.workQueue.async {
                        guard let latest = self.loadConfig(), latest.ledgerScope == config.ledgerScope, self.canConfigureBackgroundTasks(latest) else {
                            cont.resume(returning: false)
                            return
                        }
                        let count = self.loadPendingQueue().count + self.inFlightExportKeys.count
                        cont.resume(returning: !self.isAppActive && self.bgGeneration == activeGen && self.consecutiveFailures < 3 && count < Self.maxBatchAssets)
                    }
                }
                guard stillEligible, await hasEnoughBackgroundTime(fillStart: fillStart) else { break }
                let existingCount: Int = await withCheckedContinuation { cont in
                    self.workQueue.async { cont.resume(returning: self.loadPendingQueue().count) }
                }
                if existingCount > 0 && currentDiskUsageBytes() >= Self.maxStagingBytes { break }
                guard await checkNetworkAsync(wifiOnly: config.wifiOnly) else { break }

                let key = self.assetKey(asset)
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    self.workQueue.async {
                        self.inFlightExportKeys.insert(key)
                        cont.resume()
                    }
                }
                do {
                    try await self.exportAndSchedule(asset: asset, key: key, config: config)
                    scheduledInLoop += 1
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        self.workQueue.async {
                            self.inFlightExportKeys.remove(key)
                            let totalInFlight = max(scheduledInLoop, self.loadPendingQueue().count)
                            self.recordDiag("正在后台传输 \(totalInFlight) 项")
                            cont.resume()
                        }
                    }
                } catch {
                    let isTransient = self.isTransientNetworkError(error)
                    let msg = error.localizedDescription
                    let isQuotaError = msg.contains("413") || msg.contains("容量不足") || msg.contains("超出")
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        self.workQueue.async {
                            self.inFlightExportKeys.remove(key)
                            self.recordDiag("准备文件失败：\(String(msg.prefix(48)))")
                            if !isTransient {
                                // 对单张硬错资产加入 1 小时退避，避免坏图或超限视频卡死后续照片
                                self.assetBackoffUntil[key] = Date().timeIntervalSince1970 + 3600
                            }
                            self.consecutiveFailures += 1
                            cont.resume()
                        }
                    }
                    if isTransient || isQuotaError { break }
                }
            }

            let shouldRefillAgain: Bool = await withCheckedContinuation { cont in
                self.workQueue.async {
                    let again = self.needsRefill && !self.isAppActive && self.bgGeneration == activeGen && self.consecutiveFailures < 3
                    self.needsRefill = false
                    cont.resume(returning: again)
                }
            }
            if shouldRefillAgain, await hasEnoughBackgroundTime(fillStart: fillStart) {
                keepLooping = true
            }
        }
    }

    private func upsertPendingUploadAsync(_ state: NativePendingUpload) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.workQueue.async {
                self.upsertPendingUploadLocked(state)
                cont.resume()
            }
        }
    }

    private func dropFailedPendingAsync(state: NativePendingUpload, config: NativeBackupConfig, backoff: Bool) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.workQueue.async {
                if !state.uploadId.isEmpty {
                    self.cancelRemoteUpload(uploadId: state.uploadId, config: config)
                }
                if let temp = state.tempUploadFile { try? FileManager.default.removeItem(atPath: temp) }
                self.cleanupSessionDir(state.sessionDir)
                self.removePendingUploadLocked(assetKey: state.assetKey)
                if backoff {
                    self.assetBackoffUntil[state.assetKey] = Date().timeIntervalSince1970 + 3600
                }
                self.consecutiveFailures += 1
                cont.resume()
            }
        }
    }

    private func assetKey(_ asset: PHAsset) -> String {
        asset.localIdentifier + "::" + String(asset.modificationDate?.timeIntervalSince1970 ?? 0)
    }

    private func findNextUnbackedAssets(config: NativeBackupConfig, limit: Int, excluding: Set<String>) -> [PHAsset] {
        guard limit > 0 else { return [] }
        var ledger = loadKnownLedger(scope: config.ledgerScope)
        if let completed = loadCompletedStore(), completed.ledgerScope == config.ledgerScope {
            for k in completed.completedKeys { ledger.insert(k) }
            for k in completed.skippedKeys { ledger.insert("skip:" + k) }
        }
        let nowTs = Date().timeIntervalSince1970
        let isSkipped = { (key: String) -> Bool in
            if excluding.contains(key) { return true }
            if let until = self.assetBackoffUntil[key], until > nowTs { return true }
            return ledger.contains(key) || (config.conflictPolicy == "SKIP" && ledger.contains("skip:" + key))
        }

        let newest = config.order != "OLDEST"
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: !newest)]

        if config.albums.contains("Camera") {
            let result = PHAsset.fetchAssets(with: options)
            var picked: [PHAsset] = []
            picked.reserveCapacity(limit)
            result.enumerateObjects { asset, _, stop in
                let key = self.assetKey(asset)
                if !isSkipped(key) {
                    picked.append(asset)
                    if picked.count >= limit {
                        stop.pointee = true
                    }
                }
            }
            return picked
        }

        var found: [String: PHAsset] = [:]
        for type: PHAssetCollectionType in [.smartAlbum, .album] {
            let result = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil)
            for idx in 0..<result.count {
                let col = result.object(at: idx)
                if col.assetCollectionSubtype == .smartAlbumAllHidden { continue }
                let id = "album:" + col.localIdentifier
                let legacy = col.assetCollectionSubtype == .smartAlbumScreenshots ? "Screenshots"
                    : col.assetCollectionType == .album ? col.localizedTitle : nil
                if config.albums.contains(id) || (legacy.map { config.albums.contains($0) } ?? false) {
                    var pickedFromAlbum = 0
                    PHAsset.fetchAssets(in: col, options: options).enumerateObjects { asset, _, stop in
                        let key = self.assetKey(asset)
                        if !isSkipped(key) {
                            found[asset.localIdentifier] = asset
                            pickedFromAlbum += 1
                            if pickedFromAlbum >= limit {
                                stop.pointee = true
                            }
                        }
                    }
                }
            }
        }
        guard !found.isEmpty else { return [] }
        let sorted = found.values.sorted { lhs, rhs in
            let l = lhs.creationDate?.timeIntervalSince1970
            let r = rhs.creationDate?.timeIntervalSince1970
            switch (l, r) {
            case let (lv?, rv?) where lv != rv: return newest ? lv > rv : lv < rv
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.localIdentifier < rhs.localIdentifier
            }
        }
        return Array(sorted.prefix(limit))
    }

    private func exportResource(_ resource: PHAssetResource, to url: URL) async throws {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                if let error = error { cont.resume(throwing: error) }
                else {
                    try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
                    cont.resume(returning: ())
                }
            }
        }
    }

    private func sha256File(_ url: URL) throws -> (String, Int) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total = 0
        while true {
            let chunk = try handle.read(upToCount: 512 * 1024) ?? Data()
            if chunk.isEmpty { break }
            total += chunk.count
            hasher.update(data: chunk)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (hex, total)
    }

    private func buildMetadata(_ asset: PHAsset, filename: String, includeLocation: Bool) -> [String: Any] {
        let deviceKey = "cloudlane.native.mediaSourceDevice"
        let deviceId = UserDefaults.standard.string(forKey: deviceKey) ?? UUID().uuidString.lowercased()
        UserDefaults.standard.set(deviceId, forKey: deviceKey)
        func hashed(_ value: String) -> String {
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        var subtype = asset.mediaType == .video ? "VIDEO" : "PHOTO"
        if asset.mediaSubtypes.contains(.photoLive) { subtype = "LIVE" }
        else if asset.mediaSubtypes.contains(.photoScreenshot) { subtype = "SCREENSHOT" }
        else if asset.mediaSubtypes.contains(.photoPanorama) { subtype = "PANORAMA" }
        var metadata: [String: Any] = [
            "platform": "IOS", "deviceId": deviceId, "assetId": hashed(asset.localIdentifier),
            "originalFilename": String(filename.prefix(200)), "favorite": asset.isFavorite,
            "mediaSubtype": subtype, "nativeFlags": Int64(asset.mediaSubtypes.rawValue)
        ]
        if asset.pixelWidth > 0 { metadata["width"] = asset.pixelWidth }
        if asset.pixelHeight > 0 { metadata["height"] = asset.pixelHeight }
        if let date = asset.creationDate { metadata["takenAtMs"] = Int64(date.timeIntervalSince1970 * 1000) }
        if let date = asset.modificationDate { metadata["modifiedAtMs"] = Int64(date.timeIntervalSince1970 * 1000) }
        if asset.duration.isFinite && asset.duration >= 0 { metadata["durationMs"] = Int64(asset.duration * 1000) }
        if includeLocation, let loc = asset.location, loc.coordinate.latitude.isFinite, loc.coordinate.longitude.isFinite,
           abs(loc.coordinate.latitude) <= 90, abs(loc.coordinate.longitude) <= 180 {
            metadata["latitude"] = loc.coordinate.latitude
            metadata["longitude"] = loc.coordinate.longitude
            if loc.verticalAccuracy >= 0 && loc.altitude.isFinite && abs(loc.altitude) <= 100000 {
                metadata["altitude"] = loc.altitude
            }
        }
        let collections = PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
        var albums: [[String: String]] = []
        for i in 0..<min(collections.count, 200) {
            let col = collections.object(at: i)
            if let title = col.localizedTitle, !title.isEmpty {
                albums.append(["id": hashed(col.localIdentifier), "title": String(title.prefix(120))])
            }
        }
        metadata["albums"] = albums
        return metadata
    }

    private func exportAndSchedule(asset: PHAsset, key: String, config: NativeBackupConfig) async throws {
        let sessionDir = try stagingDirectory().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.workQueue.async {
                self.inFlightSessionDirs.insert(sessionDir.path)
                cont.resume()
            }
        }
        defer {
            self.workQueue.async {
                self.inFlightSessionDirs.remove(sessionDir.path)
            }
        }
        do {
            let resources = PHAssetResource.assetResources(for: asset)
            let isLive = asset.mediaSubtypes.contains(.photoLive)
            let now = Date().timeIntervalSince1970
            var state: NativePendingUpload
            var metadata: [String: Any]

            if isLive,
               let photo = resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto }),
               let video = resources.first(where: { $0.type == .pairedVideo || $0.type == .fullSizePairedVideo }) {
                let photoType = UTType(photo.uniformTypeIdentifier)
                let ext = photoType?.preferredFilenameExtension ?? "heic"
                let photoURL = sessionDir.appendingPathComponent("photo." + ext)
                let videoURL = sessionDir.appendingPathComponent("paired.mov")
                let posterURL = sessionDir.appendingPathComponent("poster.jpg")
                try await exportResource(photo, to: photoURL)
                try await exportResource(video, to: videoURL)
                try LivePhotoComposer.writePhoto(source: photoURL, destination: posterURL, identifier: nil, maxPixels: 2048)
                try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: posterURL.path)
                let stemHash = SHA256.hash(data: Data((config.ledgerScope + "|" + key).utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
                let stem = "Live-" + stemHash
                metadata = buildMetadata(asset, filename: photo.originalFilename, includeLocation: config.includeLocation)
                let (sha, size) = try sha256File(photoURL)
                state = NativePendingUpload(
                    assetId: asset.localIdentifier, assetKey: key, ledgerScope: config.ledgerScope, isLive: true, sessionDir: sessionDir.path,
                    stem: stem, currentRole: "photo", filePath: photoURL.path, fileName: "\(stem).\(ext)",
                    mimeType: photoType?.preferredMIMEType ?? "image/heic", fileSize: size, sha256: sha,
                    uploadId: "", uploadMode: "CHUNKED", chunkSize: 5 * 1024 * 1024, chunkCount: 1,
                    currentChunk: 0, received: [], photoNodeId: nil, photoVersionId: nil, photoSha256: sha,
                    videoNodeId: nil, photoPath: photoURL.path, photoName: "\(stem).\(ext)",
                    photoMime: photoType?.preferredMIMEType ?? "image/heic",
                    videoPath: videoURL.path, posterPath: posterURL.path,
                    uploadedInRun: 0, tempUploadFile: nil, activeTaskId: nil, createdAt: now, updatedAt: now
                )
            } else {
                guard let original = resources.first(where: { asset.mediaType == .video
                    ? ($0.type == .video || $0.type == .fullSizeVideo)
                    : ($0.type == .photo || $0.type == .fullSizePhoto) }) else {
                    throw NSError(domain: "CloudlaneBackup", code: 1, userInfo: [NSLocalizedDescriptionKey: "找不到原件"])
                }
                let type = UTType(original.uniformTypeIdentifier)
                let isVideo = asset.mediaType == .video
                let fileName = (original.originalFilename as NSString).lastPathComponent
                let ext = LivePhotoPlugin.resolveMediaExtension(type: type, originalFilename: fileName, isVideo: isVideo)
                let url = sessionDir.appendingPathComponent("media." + ext)
                try await exportResource(original, to: url)
                let mime = LivePhotoPlugin.resolveMediaMimeType(type: type, ext: ext, isVideo: isVideo)
                metadata = buildMetadata(asset, filename: original.originalFilename, includeLocation: config.includeLocation)
                let (sha, size) = try sha256File(url)
                state = NativePendingUpload(
                    assetId: asset.localIdentifier, assetKey: key, ledgerScope: config.ledgerScope, isLive: false, sessionDir: sessionDir.path,
                    stem: "", currentRole: "file", filePath: url.path, fileName: fileName,
                    mimeType: mime, fileSize: size, sha256: sha,
                    uploadId: "", uploadMode: "CHUNKED", chunkSize: 5 * 1024 * 1024, chunkCount: 1,
                    currentChunk: 0, received: [], photoNodeId: nil, photoVersionId: nil, photoSha256: nil,
                    videoNodeId: nil, photoPath: nil, photoName: nil, photoMime: nil,
                    videoPath: nil, posterPath: nil,
                    uploadedInRun: 0, tempUploadFile: nil, activeTaskId: nil, createdAt: now, updatedAt: now
                )
            }

            let metaData = try JSONSerialization.data(withJSONObject: metadata)
            let metaURL = sessionDir.appendingPathComponent("metadata.json")
            try metaData.write(to: metaURL, options: .completeFileProtectionUntilFirstUserAuthentication)
            try await prepareAndScheduleTrack(state: &state, config: config)
        } catch {
            try? FileManager.default.removeItem(at: sessionDir)
            throw error
        }
    }

    private func deterministicRequestId(config: NativeBackupConfig, state: NativePendingUpload) -> String {
        let seed = "\(config.targetSpaceId)|\(config.targetParentId)|\(state.assetKey)|\(state.currentRole)|\(state.fileName)|\(state.fileSize)|\(state.sha256)"
        let hex = SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02x", $0) }.joined()
        let chars = Array(hex)
        return "\(String(chars[0..<8]))-\(String(chars[8..<12]))-\(String(chars[12..<16]))-\(String(chars[16..<20]))-\(String(chars[20..<32]))"
    }

    private func cancelRemoteUpload(uploadId: String, config: NativeBackupConfig) {
        guard !uploadId.isEmpty else { return }
        Task { [weak self] in
            guard let self = self else { return }
            _ = try? await self.apiRequest(config: config, method: "DELETE", path: "/v1/uploads/\(uploadId)")
        }
    }

    private func prepareAndScheduleTrack(state: inout NativePendingUpload, config: NativeBackupConfig) async throws {
        let conflict = state.isLive ? "LIVE" : config.conflictPolicy
        let reqBody: [String: Any] = [
            "spaceId": config.targetSpaceId,
            "parentId": config.targetParentId,
            "name": state.fileName,
            "size": state.fileSize,
            "mimeType": state.mimeType,
            "expectedSha256": state.sha256
        ]
        let reqId = deterministicRequestId(config: config, state: state)
        let session: [String: Any]
        do {
            session = try await apiRequest(
                config: config,
                method: "POST",
                path: "/v1/uploads",
                query: ["backupConflict": conflict, "requestId": reqId],
                jsonBody: reqBody
            )
        } catch let err as NSError where err.code == 404 || err.code == 410 {
            session = try await apiRequest(
                config: config,
                method: "POST",
                path: "/v1/uploads",
                query: ["backupConflict": conflict, "requestId": UUID().uuidString.lowercased()],
                jsonBody: reqBody
            )
        }
        let status = (session["status"] as? String) ?? ""
        if status == "SKIPPED" && !state.isLive {
            let skippedAssetKey = state.assetKey
            let skippedSessionDir = state.sessionDir
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                self.workQueue.async {
                    self.recordAssetResult(scope: config.ledgerScope, key: skippedAssetKey, skipped: true)
                    self.cleanupSessionDir(skippedSessionDir)
                    self.removePendingUploadLocked(assetKey: skippedAssetKey)
                    self.consecutiveFailures = 0
                    cont.resume()
                }
            }
            return
        }
        if status == "COMPLETED", let fileId = stringId(session["fileId"]) {
            try await handleTrackCompleted(fileId: fileId, state: &state, config: config, triggerRefill: false)
            return
        }
        guard let uploadId = stringId(session["id"]) else {
            throw NSError(domain: "CloudlaneBackup", code: 2, userInfo: [NSLocalizedDescriptionKey: "缺少上传会话 ID"])
        }
        state.uploadId = uploadId
        state.uploadMode = (session["uploadMode"] as? String) ?? "CHUNKED"
        state.chunkSize = max(1, (session["chunkSize"] as? Int) ?? (5 * 1024 * 1024))
        state.chunkCount = max(1, (session["chunkCount"] as? Int) ?? 1)
        state.received = (session["received"] as? [Int]) ?? []
        state.updatedAt = Date().timeIntervalSince1970

        if status == "QUEUED" || status == "PROCESSING" {
            let fileId = try await finalizeUpload(uploadId: uploadId, sha256: state.sha256, conflict: conflict, config: config)
            try await handleTrackCompleted(fileId: fileId, state: &state, config: config, triggerRefill: false)
            return
        }

        if state.uploadMode == "DIRECT" {
            do {
                let info = try await apiRequest(config: config, method: "POST", path: "/v1/uploads/\(uploadId)/direct")
                if let rec = info["received"] as? [Int] { state.received = rec }
            } catch {
                // Fallback to chunked proxy upload if direct init fails.
                if let fb = try? await apiRequest(config: config, method: "POST", path: "/v1/uploads/\(uploadId)/fallback") {
                    state.uploadMode = (fb["uploadMode"] as? String) ?? "CHUNKED"
                    if let cs = fb["chunkSize"] as? Int, cs > 0 { state.chunkSize = cs }
                    if let cc = fb["chunkCount"] as? Int, cc > 0 { state.chunkCount = cc }
                    state.received = (fb["received"] as? [Int]) ?? []
                }
            }
        }

        try await scheduleNextChunk(state: &state, config: config, triggerRefillOnComplete: false)
    }

    private func scheduleNextChunk(state: inout NativePendingUpload, config: NativeBackupConfig, triggerRefillOnComplete: Bool = true) async throws {
        let receivedSet = Set(state.received)
        guard let nextIndex = (0..<state.chunkCount).first(where: { !receivedSet.contains($0) }) else {
            let conflict = state.isLive ? "LIVE" : config.conflictPolicy
            let fileId = try await finalizeUpload(uploadId: state.uploadId, sha256: state.sha256, conflict: conflict, config: config)
            try await handleTrackCompleted(fileId: fileId, state: &state, config: config, triggerRefill: triggerRefillOnComplete)
            return
        }

        state.currentChunk = nextIndex
        let start = nextIndex * state.chunkSize
        let end = min(state.fileSize, (nextIndex + 1) * state.chunkSize)
        let sourceURL = URL(fileURLWithPath: state.filePath)
        let partDir = try partDirectory()
        let tempFile = partDir.appendingPathComponent("bg-\(state.uploadId)-\(nextIndex)-\(UUID().uuidString.prefix(6))")

        var request: URLRequest
        do {
            if state.uploadMode == "DIRECT" {
                let signed = try await apiRequest(config: config, method: "GET", path: "/v1/uploads/\(state.uploadId)/direct/parts/\(nextIndex)")
                guard let rawUrl = signed["uploadUrl"] as? String, let url = URL(string: rawUrl) else {
                    throw NSError(domain: "CloudlaneBackup", code: 3, userInfo: [NSLocalizedDescriptionKey: "直传签名 URL 无效"])
                }
                try writeSlice(from: sourceURL, start: start, end: end, to: tempFile)
                request = URLRequest(url: url)
                request.httpMethod = "PUT"
                request.httpShouldHandleCookies = false
            } else {
                let boundary = "CloudlaneBG-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
                try writeMultipartChunk(from: sourceURL, start: start, end: end, fileName: state.fileName, mimeType: state.mimeType, boundary: boundary, to: tempFile)
                guard let url = buildApiURL(config: config, path: "/v1/uploads/\(state.uploadId)/chunks/\(nextIndex)") else {
                    throw NSError(domain: "CloudlaneBackup", code: 4, userInfo: [NSLocalizedDescriptionKey: "分片上传地址无效"])
                }
                request = URLRequest(url: url)
                request.httpMethod = "PUT"
                request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
                request.setValue("IOS", forHTTPHeaderField: "X-Client-Type")
                if let token = readLatestSecret(account: "accessToken"), !token.isEmpty {
                    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                }
                request.httpShouldHandleCookies = false
            }
        } catch {
            try? FileManager.default.removeItem(at: tempFile)
            throw error
        }
        request.allowsCellularAccess = !config.wifiOnly

        let keepOnForeground = shouldKeepRunningOnForeground(state)
        let allowResume: Bool = await withCheckedContinuation { cont in
            self.workQueue.async { cont.resume(returning: !self.isAppActive || keepOnForeground) }
        }
        guard allowResume else {
            try? FileManager.default.removeItem(at: tempFile)
            return
        }

        let taskDesc = "\(state.uploadId):\(nextIndex):\(UUID().uuidString.prefix(6))"
        state.tempUploadFile = tempFile.path
        state.activeTaskId = taskDesc
        state.updatedAt = Date().timeIntervalSince1970
        await upsertPendingUploadAsync(state)

        let task = uploadSession.uploadTask(with: request, fromFile: tempFile)
        task.taskDescription = taskDesc
        task.resume()
    }

    private func handleTrackCompleted(fileId: String, state: inout NativePendingUpload, config: NativeBackupConfig, triggerRefill: Bool) async throws {
        if fileId.isEmpty && !state.isLive {
            let skippedAssetKey = state.assetKey
            let skippedSessionDir = state.sessionDir
            let shouldRefill: Bool = await withCheckedContinuation { cont in
                self.workQueue.async {
                    self.recordAssetResult(scope: config.ledgerScope, key: skippedAssetKey, skipped: true)
                    self.cleanupSessionDir(skippedSessionDir)
                    self.removePendingUploadLocked(assetKey: skippedAssetKey)
                    self.consecutiveFailures = 0
                    cont.resume(returning: triggerRefill && !self.isAppActive)
                }
            }
            if shouldRefill {
                await self.fillBatchAsync(config: config)
            }
            return
        }

        if state.isLive {
            if state.currentRole == "photo" {
                state.photoNodeId = fileId
                let versionsArr = try await apiArrayRequest(config: config, method: "GET", path: "/v1/spaces/\(config.targetSpaceId)/nodes/\(fileId)/versions")
                guard let first = versionsArr.first, let verId = stringId(first["id"]) else {
                    throw NSError(domain: "CloudlaneBackup", code: 5, userInfo: [NSLocalizedDescriptionKey: "缺少照片版本"])
                }
                state.photoVersionId = verId
                guard let videoPath = state.videoPath else {
                    throw NSError(domain: "CloudlaneBackup", code: 6, userInfo: [NSLocalizedDescriptionKey: "缺少实况视频"])
                }
                let (sha, size) = try sha256File(URL(fileURLWithPath: videoPath))
                state.currentRole = "video"
                state.filePath = videoPath
                state.fileName = "\(state.stem).MOV"
                state.mimeType = "video/quicktime"
                state.fileSize = size
                state.sha256 = sha
                state.uploadId = ""
                state.received = []
                state.activeTaskId = nil
                try await prepareAndScheduleTrack(state: &state, config: config)
                return
            } else if state.currentRole == "video" {
                state.videoNodeId = fileId
                guard let posterPath = state.posterPath else {
                    throw NSError(domain: "CloudlaneBackup", code: 7, userInfo: [NSLocalizedDescriptionKey: "缺少实况封面"])
                }
                let (sha, size) = try sha256File(URL(fileURLWithPath: posterPath))
                state.currentRole = "poster"
                state.filePath = posterPath
                state.fileName = "\(state.stem).preview.jpg"
                state.mimeType = "image/jpeg"
                state.fileSize = size
                state.sha256 = sha
                state.uploadId = ""
                state.received = []
                state.activeTaskId = nil
                try await prepareAndScheduleTrack(state: &state, config: config)
                return
            } else if state.currentRole == "poster" {
                guard let photoId = state.photoNodeId, let verId = state.photoVersionId, let videoId = state.videoNodeId else {
                    throw NSError(domain: "CloudlaneBackup", code: 8, userInfo: [NSLocalizedDescriptionKey: "实况绑定参数不完整"])
                }
                try? await saveMediaSource(sessionDir: state.sessionDir, spaceId: config.targetSpaceId, nodeId: photoId, versionId: verId, sha256: state.photoSha256 ?? "", config: config)
                _ = try await apiRequest(
                    config: config,
                    method: "POST",
                    path: "/v1/spaces/\(config.targetSpaceId)/nodes/\(photoId)/live-photo",
                    jsonBody: ["versionId": verId, "videoNodeId": videoId, "posterNodeId": fileId]
                )
            }
        } else {
            try? await saveMediaSource(sessionDir: state.sessionDir, spaceId: config.targetSpaceId, nodeId: fileId, versionId: nil, sha256: state.sha256, config: config)
        }

        let completedAssetKey = state.assetKey
        let completedSessionDir = state.sessionDir
        let shouldRefill: Bool = await withCheckedContinuation { cont in
            self.workQueue.async {
                self.recordAssetResult(scope: config.ledgerScope, key: completedAssetKey, skipped: false)
                self.cleanupSessionDir(completedSessionDir)
                self.removePendingUploadLocked(assetKey: completedAssetKey)
                self.runUploadedCount += 1
                self.consecutiveFailures = 0
                self.recordDiag("已完成 \(self.runUploadedCount) 项")
                if self.isAppActive {
                    self.notifyForegroundBackupUpdated()
                    if self.loadPendingQueue().isEmpty {
                        self.finishBGTaskLocked(success: true)
                    }
                    cont.resume(returning: false)
                } else {
                    cont.resume(returning: triggerRefill)
                }
            }
        }
        if shouldRefill {
            await self.fillBatchAsync(config: config)
        }
    }

    private func saveMediaSource(sessionDir: String, spaceId: String, nodeId: String, versionId: String?, sha256: String, config: NativeBackupConfig) async throws {
        let metaURL = URL(fileURLWithPath: sessionDir).appendingPathComponent("metadata.json")
        guard let data = try? Data(contentsOf: metaURL),
              var payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        payload["spaceId"] = spaceId
        payload["nodeId"] = nodeId
        if let versionId = versionId { payload["versionId"] = versionId }
        if !sha256.isEmpty { payload["sha256"] = sha256 }
        if !config.includeLocation {
            payload.removeValue(forKey: "latitude")
            payload.removeValue(forKey: "longitude")
            payload.removeValue(forKey: "altitude")
        }
        var lastError: Error?
        for attempt in 0..<3 {
            do {
                _ = try await apiRequest(config: config, method: "POST", path: "/v1/media/source", jsonBody: payload)
                return
            } catch {
                lastError = error
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: UInt64((attempt + 1) * 800_000_000))
                }
            }
        }
        if let err = lastError { throw err }
    }

    private func finalizeUpload(uploadId: String, sha256: String, conflict: String, config: NativeBackupConfig) async throws -> String {
        var session = try await apiRequest(
            config: config,
            method: "POST",
            path: "/v1/uploads/\(uploadId)/finalize",
            query: ["expectedSha256": sha256, "backupConflict": conflict]
        )
        for _ in 0..<10 {
            let status = (session["status"] as? String) ?? ""
            if status == "COMPLETED" { return stringId(session["fileId"]) ?? "" }
            if status == "SKIPPED" { return "" }
            if status == "FAILED" || status == "CANCELLED" || status == "EXPIRED" {
                throw NSError(domain: "CloudlaneBackup", code: 9, userInfo: [NSLocalizedDescriptionKey: "服务端合并失败"])
            }
            if !(await hasSystemBackgroundHandlerAsync()) {
                let remaining = await readBackgroundTimeRemainingAsync()
                if remaining != .greatestFiniteMagnitude && remaining > 0 && remaining < Self.minRemainingBgSeconds {
                    break
                }
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
            session = try await apiRequest(config: config, method: "GET", path: "/v1/uploads/\(uploadId)")
        }
        if let fid = stringId(session["fileId"]), !fid.isEmpty {
            return fid
        }
        throw NSError(domain: "CloudlaneBackup", code: Self.finalizeTimeoutCode, userInfo: [NSLocalizedDescriptionKey: "文件处理超时，稍后将自动重试"])
    }

    // MARK: - URLSessionTaskDelegate (Runs Even While Screen Locked)

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        workQueue.async {
            self.beginBackgroundWorkLocked()
            let desc = task.taskDescription ?? ""
            guard let config = self.loadConfig(),
                  var state = self.findPendingUploadLocked(taskDescription: desc) else {
                self.endBackgroundWorkLocked()
                return
            }
            if let temp = state.tempUploadFile {
                try? FileManager.default.removeItem(atPath: temp)
                state.tempUploadFile = nil
            }
            state.activeTaskId = nil
            state.updatedAt = Date().timeIntervalSince1970

            // 主动取消（如切回前台接管、关闭备份或退出登录）不计失败、不触发续传
            if let urlErr = error as? URLError, urlErr.code == .cancelled {
                self.endBackgroundWorkLocked()
                return
            }

            let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            let ok = error == nil && (200..<300).contains(code)
            guard ok else {
                self.consecutiveFailures += 1
                self.recordDiag(self.friendlyTransferFailure(error: error, statusCode: code))
                // 瞬时网络抖动（无 HTTP 响应码、5xx、401/403/408/429）保留 pendingQueue 以便下次唤醒断点续传；
                // 仅明确 4xx 客户端硬错才取消远端会话并删除本地临时目录
                let isHardClientError = (400..<500).contains(code) && code != 401 && code != 403 && code != 408 && code != 429
                if isHardClientError {
                    let failedUploadId = state.uploadId
                    self.cancelRemoteUpload(uploadId: failedUploadId, config: config)
                    self.cleanupSessionDir(state.sessionDir)
                    self.removePendingUploadLocked(assetKey: state.assetKey)
                    self.assetBackoffUntil[state.assetKey] = Date().timeIntervalSince1970 + 3600
                    if code != 413 && !self.isAppActive && self.consecutiveFailures < 3 && self.canRun(config) {
                        Task { [weak self] in
                            guard let self = self else { return }
                            defer { self.workQueue.async { self.endBackgroundWorkLocked() } }
                            await self.fillBatchAsync(config: config)
                        }
                        return
                    }
                } else {
                    self.upsertPendingUploadLocked(state)
                    self.scheduleBackgroundTasks(for: config)
                }
                if self.runUploadedCount > 0 {
                    self.notifyCompleted(config: config, count: self.runUploadedCount)
                    self.runUploadedCount = 0
                }
                self.finishBGTaskLocked(success: false)
                self.endBackgroundWorkLocked()
                return
            }

            if !state.received.contains(state.currentChunk) {
                state.received.append(state.currentChunk)
            }
            self.upsertPendingUploadLocked(state)
            let stateSnapshot = state

            Task { [weak self] in
                guard let self = self else { return }
                defer {
                    self.workQueue.async {
                        self.endBackgroundWorkLocked()
                    }
                }
                var nextState = stateSnapshot
                do {
                    try await self.scheduleNextChunk(state: &nextState, config: config, triggerRefillOnComplete: true)
                } catch let err as NSError where err.code == Self.finalizeTimeoutCode {
                    // 所有分片已传完但服务端合并尚未完成：保留记录（不重传分片），非实况文件可释放已传完的大媒体文件仅留 metadata.json
                    if !nextState.isLive && !nextState.filePath.isEmpty {
                        try? FileManager.default.removeItem(atPath: nextState.filePath)
                    }
                    nextState.activeTaskId = nil
                    nextState.updatedAt = Date().timeIntervalSince1970
                    await self.upsertPendingUploadAsync(nextState)
                    let shouldFill: Bool = await withCheckedContinuation { cont in
                        self.workQueue.async { cont.resume(returning: !self.isAppActive && self.consecutiveFailures < 3) }
                    }
                    if shouldFill {
                        await self.fillBatchAsync(config: config)
                    }
                } catch {
                    if self.isTransientNetworkError(error) {
                        nextState.activeTaskId = nil
                        nextState.updatedAt = Date().timeIntervalSince1970
                        await self.upsertPendingUploadAsync(nextState)
                        self.workQueue.async {
                            self.consecutiveFailures += 1
                            self.finishBGTaskLocked(success: false)
                        }
                        return
                    }
                    await self.dropFailedPendingAsync(state: nextState, config: config, backoff: true)
                    let shouldFill: Bool = await withCheckedContinuation { cont in
                        self.workQueue.async {
                            if !self.isAppActive && self.consecutiveFailures < 3 && self.canRun(config) {
                                cont.resume(returning: true)
                            } else {
                                if self.runUploadedCount > 0 {
                                    self.notifyCompleted(config: config, count: self.runUploadedCount)
                                    self.runUploadedCount = 0
                                }
                                self.finishBGTaskLocked(success: false)
                                cont.resume(returning: false)
                            }
                        }
                    }
                    if shouldFill {
                        await self.fillBatchAsync(config: config)
                    }
                }
            }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        workQueue.async {
            self.bgEventsFinished = true
            self.flushBgSessionCompletionIfReadyLocked()
        }
    }

    // MARK: - HTTP Helpers & Automatic Token Refresh

    private func buildApiURL(config: NativeBackupConfig, path: String, query: [String: String] = [:]) -> URL? {
        guard var comps = URLComponents(string: config.serverOrigin + "/api" + path) else { return nil }
        if !query.isEmpty {
            comps.queryItems = query.compactMap { $0.value.isEmpty ? nil : URLQueryItem(name: $0.key, value: $0.value) }
        }
        return comps.url
    }

    private func rawApiData(config: NativeBackupConfig, method: String, path: String, query: [String: String] = [:], jsonBody: [String: Any]? = nil, allowRefresh: Bool = true) async throws -> Any {
        guard let url = buildApiURL(config: config, path: path, query: query) else {
            throw NSError(domain: "CloudlaneBackup", code: 10, userInfo: [NSLocalizedDescriptionKey: "服务器地址无效"])
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.allowsCellularAccess = !config.wifiOnly
        req.setValue("IOS", forHTTPHeaderField: "X-Client-Type")
        if let token = readLatestSecret(account: "accessToken"), !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body = jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await apiSession.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && allowRefresh {
            if await refreshAccessToken(config: config) {
                return try await rawApiData(config: config, method: method, path: path, query: query, jsonBody: jsonBody, allowRefresh: false)
            }
            throw NSError(domain: "CloudlaneBackup", code: 401, userInfo: [NSLocalizedDescriptionKey: "登录已过期"])
        }
        guard (200..<300).contains(status) else {
            throw NSError(domain: "CloudlaneBackup", code: status, userInfo: [NSLocalizedDescriptionKey: "HTTP \(status)"])
        }
        if data.isEmpty { return [String: Any]() }
        let obj = try JSONSerialization.jsonObject(with: data)
        if let dict = obj as? [String: Any], let code = dict["code"] as? Int {
            guard code == 0 else {
                throw NSError(domain: "CloudlaneBackup", code: code, userInfo: [NSLocalizedDescriptionKey: (dict["msg"] as? String) ?? "接口失败"])
            }
            return dict["data"] ?? [String: Any]()
        }
        return obj
    }

    private func apiRequest(config: NativeBackupConfig, method: String, path: String, query: [String: String] = [:], jsonBody: [String: Any]? = nil) async throws -> [String: Any] {
        let data = try await rawApiData(config: config, method: method, path: path, query: query, jsonBody: jsonBody)
        return (data as? [String: Any]) ?? [:]
    }

    private func apiArrayRequest(config: NativeBackupConfig, method: String, path: String, query: [String: String] = [:]) async throws -> [[String: Any]] {
        let data = try await rawApiData(config: config, method: method, path: path, query: query)
        return (data as? [[String: Any]]) ?? []
    }

    private func refreshAccessToken(config: NativeBackupConfig) async -> Bool {
        refreshLock.lock()
        if let existing = inFlightRefreshTask {
            refreshLock.unlock()
            return await existing.value
        }
        let task = Task<Bool, Never> { [weak self] in
            guard let self = self else { return false }
            self.refreshGroup.enter()
            defer { self.refreshGroup.leave() }
            guard let refresh = self.readLatestSecret(account: "refreshToken"), !refresh.isEmpty,
                  let url = self.buildApiURL(config: config, path: "/v1/auth/refresh") else { return false }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.allowsCellularAccess = !config.wifiOnly
            req.setValue("Cloudlane", forHTTPHeaderField: "X-Requested-With")
            req.setValue("IOS", forHTTPHeaderField: "X-Client-Type")
            req.setValue(refresh, forHTTPHeaderField: "X-Refresh-Token")
            guard let (data, response) = try? await self.apiSession.data(for: req),
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (json["code"] as? Int) == 0,
                  let payload = json["data"] as? [String: Any],
                  let newAccess = payload["accessToken"] as? String, !newAccess.isEmpty else {
                return false
            }
            self.storeSecret(newAccess, account: "accessToken")
            // Mirror rotated tokens + monotonic timestamp into Capacitor Preferences
            // (UserDefaults "CapacitorStorage.*") immediately so cold starts always pick the newest pair.
            let nowMs = String(Int64(Date().timeIntervalSince1970 * 1000))
            UserDefaults.standard.set(newAccess, forKey: "CapacitorStorage.cloudlane.accessToken")
            if let newRefresh = payload["refreshToken"] as? String, !newRefresh.isEmpty {
                self.storeSecret(newRefresh, account: "refreshToken")
                UserDefaults.standard.set(newRefresh, forKey: "CapacitorStorage.cloudlane.refreshToken")
            }
            UserDefaults.standard.set(nowMs, forKey: "CapacitorStorage.cloudlane.tokenUpdatedAt")
            UserDefaults.standard.set(true, forKey: Self.tokenRefreshedKey)
            return true
        }
        inFlightRefreshTask = task
        refreshLock.unlock()

        let result = await task.value
        refreshLock.lock()
        inFlightRefreshTask = nil
        refreshLock.unlock()
        return result
    }

    private func stringId(_ value: Any?) -> String? {
        if let s = value as? String, !s.isEmpty { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    // MARK: - File Slicing & Multipart Builder

    private func writeSlice(from source: URL, start: Int, end: Int, to destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
            throw NSError(domain: "CloudlaneBackup", code: 11, userInfo: [NSLocalizedDescriptionKey: "无法创建分片文件"])
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try input.seek(toOffset: UInt64(start))
        var remaining = end - start
        while remaining > 0 {
            let data = try input.read(upToCount: min(remaining, 256 * 1024)) ?? Data()
            if data.isEmpty { break }
            try output.write(contentsOf: data)
            remaining -= data.count
        }
    }

    private func writeMultipartChunk(from source: URL, start: Int, end: Int, fileName: String, mimeType: String, boundary: String, to destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
            throw NSError(domain: "CloudlaneBackup", code: 12, userInfo: [NSLocalizedDescriptionKey: "无法创建上传分片"])
        }
        let safeName = fileName.replacingOccurrences(of: "\"", with: "_")
        let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\nContent-Type: \(mimeType)\r\n\r\n"
        let footer = "\r\n--\(boundary)--\r\n"
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try output.write(contentsOf: Data(header.utf8))
        try input.seek(toOffset: UInt64(start))
        var remaining = end - start
        while remaining > 0 {
            let data = try input.read(upToCount: min(remaining, 256 * 1024)) ?? Data()
            if data.isEmpty { break }
            try output.write(contentsOf: data)
            remaining -= data.count
        }
        try output.write(contentsOf: Data(footer.utf8))
    }

    // MARK: - Persistence & Keychain (Readable While Locked After First Unlock)

    private func baseDirectory() throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var dir = root.appendingPathComponent("cloudlane-native-backup", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    private func stagingDirectory() throws -> URL {
        let dir = try baseDirectory().appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return dir
    }

    private func partDirectory() throws -> URL {
        let dir = try baseDirectory().appendingPathComponent("parts", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return dir
    }

    private func cleanupSessionDir(_ path: String) {
        guard !path.isEmpty else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    private func saveConfig(_ config: NativeBackupConfig) {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.configKey)
        }
    }

    private func loadConfig() -> NativeBackupConfig? {
        guard let data = UserDefaults.standard.data(forKey: Self.configKey) else { return nil }
        return try? JSONDecoder().decode(NativeBackupConfig.self, from: data)
    }

    private func ledgerFileURL() -> URL? {
        try? baseDirectory().appendingPathComponent("ledger.json")
    }

    private func saveKnownLedger(scope: String, keys: [String]) {
        guard let url = ledgerFileURL() else { return }
        // 非空同步与同 scope 旧账本做并集，防止旧的 JS 快照覆盖刚在后台完成的记录；
        // 若传入空数组（如用户手动重置账本），则允许清空。
        let mergedKeys: [String]
        if keys.isEmpty {
            mergedKeys = []
        } else {
            var existing = loadKnownLedger(scope: scope)
            for k in keys { existing.insert(k) }
            mergedKeys = Array(existing)
        }
        let payload: [String: Any] = ["scope": scope, "keys": mergedKeys]
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            try? data.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
        }
    }

    private func loadKnownLedger(scope: String) -> Set<String> {
        guard let url = ledgerFileURL(),
              let data = try? Data(contentsOf: url),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (dict["scope"] as? String) == scope,
              let arr = dict["keys"] as? [String] else {
            return []
        }
        return Set(arr)
    }

    private func completedFileURL() -> URL? {
        try? baseDirectory().appendingPathComponent("completed.json")
    }

    private func loadCompletedStore() -> NativeCompletedStore? {
        guard let url = completedFileURL(), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(NativeCompletedStore.self, from: data)
    }

    private func clearCompletedStore() {
        if let url = completedFileURL() { try? FileManager.default.removeItem(at: url) }
    }

    private func recordAssetResult(scope: String, key: String, skipped: Bool) {
        guard let url = completedFileURL() else { return }
        var store = loadCompletedStore()
        if store?.ledgerScope != scope {
            store = NativeCompletedStore(ledgerScope: scope, completedKeys: [], skippedKeys: [], uploadedCount: 0)
        }
        if var current = store {
            if skipped {
                if !current.skippedKeys.contains(key) { current.skippedKeys.append(key) }
            } else {
                if !current.completedKeys.contains(key) { current.completedKeys.append(key) }
                current.uploadedCount += 1
            }
            if let data = try? JSONEncoder().encode(current) {
                try? data.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
            }
        }
    }

    private func legacyPendingFileURL() -> URL? {
        try? baseDirectory().appendingPathComponent("pending.json")
    }

    private func pendingQueueFileURL() -> URL? {
        try? baseDirectory().appendingPathComponent("pending-queue.json")
    }

    private func loadPendingQueue() -> [NativePendingUpload] {
        guard let url = pendingQueueFileURL(), let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([NativePendingUpload].self, from: data)) ?? []
    }

    private func savePendingQueue(_ items: [NativePendingUpload]) {
        guard let url = pendingQueueFileURL() else { return }
        if items.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
        }
    }

    private func upsertPendingUploadLocked(_ state: NativePendingUpload) {
        var items = loadPendingQueue()
        if let idx = items.firstIndex(where: { $0.assetKey == state.assetKey }) {
            items[idx] = state
        } else {
            items.append(state)
        }
        savePendingQueue(items)
    }

    private func removePendingUploadLocked(assetKey: String) {
        var items = loadPendingQueue()
        let before = items.count
        items.removeAll { $0.assetKey == assetKey }
        if items.count != before {
            savePendingQueue(items)
        }
    }

    private func findPendingUploadLocked(taskDescription: String) -> NativePendingUpload? {
        guard !taskDescription.isEmpty else { return nil }
        let items = loadPendingQueue()
        if let exact = items.first(where: { $0.activeTaskId == taskDescription }) {
            return exact
        }
        return items.first(where: { "\($0.uploadId):\($0.currentChunk)" == taskDescription })
    }

    private func storeSecret(_ value: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }

    private func readSecret(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deleteSecret(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    private func notifyCompleted(config: NativeBackupConfig, count: Int) {
        guard config.notificationsEnabled, count > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "挽月云盘 · 后台备份完成"
        content.body = "已在后台自动备份 \(count) 项照片或视频。"
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ["cloudlane-backup-state"])
        center.add(UNNotificationRequest(identifier: "cloudlane-backup-state", content: content, trigger: nil))
    }
}

// MARK: - Persistent Background Manual Upload Manager (No 30s Limit, Survives App Kill)

private struct ManualUploadRecord: Codable {
    let id: String
    let spaceId: String
    let parentId: String
    let name: String
    let mimeType: String
    let size: Int64
    let serverOrigin: String
    let isPrivate: Bool
    var status: String        // staging | queued | uploading | paused | completed | error | cancelled
    var percent: Int
    var message: String
    var error: String
    var uploadSessionId: String?
    var uploadMode: String?
    var chunkSize: Int
    var chunkCount: Int
    var nextChunkIndex: Int
    var sha256: String?
    var conflictPolicy: String? // nil | "KEEP_BOTH" | "REPLACE"
    var attempts: Int
    var createdAt: Double

    func toDict() -> [String: Any] {
        return [
            "id": id,
            "spaceId": spaceId,
            "parentId": parentId,
            "name": name,
            "mimeType": mimeType,
            "size": size,
            "isPrivate": isPrivate,
            "status": status,
            "percent": percent,
            "message": message,
            "error": error,
            "attempts": attempts
        ]
    }
}

final class NativeManualUploadManager: NSObject, URLSessionTaskDelegate {
    static let shared = NativeManualUploadManager()
    static let sessionIdentifier = "com.wanyue.cloudlane.manual-upload"

    private let workQueue = DispatchQueue(label: "com.wanyue.cloudlane.manual-upload.work")
    private weak var webView: WKWebView?
    private var records: [ManualUploadRecord] = []
    private var loaded = false
    private var pumping = false
    private var activeRecordId: String?
    private var activeRunId: Int = 0
    private var activeCompletedChunks: Set<Int> = []
    private var activeInFlightChunks: Set<Int> = []
    private var activeChunkProgress: [Int: Double] = [:]
    private var activeChunkRetries: [Int: Int] = [:]
    private var activeMaxConcurrency: Int = 4
    private var privateTokens: [String: String] = [:] // spaceId (or "*") -> transient in-memory token only
    private var bgSessionCompletion: (() -> Void)?
    private var pendingBgAsyncCount = 0
    private var bgEventsFinished = false

    private func flushBgSessionCompletionIfReadyLocked() {
        guard bgEventsFinished, pendingBgAsyncCount == 0, let handler = bgSessionCompletion else { return }
        bgSessionCompletion = nil
        bgEventsFinished = false
        DispatchQueue.main.async { handler() }
    }

    private lazy var apiSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 45
        cfg.timeoutIntervalForResource = 120
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        return URLSession(configuration: cfg)
    }()

    private lazy var uploadSession: URLSession = {
        let cfg = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        cfg.sessionSendsLaunchEvents = true
        cfg.isDiscretionary = false
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.timeoutIntervalForResource = 7200
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    func attachWebView(_ view: WKWebView?) {
        guard let view = view else { return }
        DispatchQueue.main.async { self.webView = view }
    }

    func reconnect(_ handler: @escaping () -> Void) {
        workQueue.async {
            self.ensureLoadedLocked()
            self.bgSessionCompletion = handler
            _ = self.uploadSession
        }
    }

    // MARK: - Persistence Helpers

    private func baseDir() throws -> URL {
        let appSupport = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var dir = appSupport.appendingPathComponent("manual-uploads", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    private func manifestURL() throws -> URL {
        try baseDir().appendingPathComponent("queue.json")
    }

    private func stagedFileURL(id: String) throws -> URL {
        try baseDir().appendingPathComponent("\(id).bin")
    }

    private func partFileURL(name: String) throws -> URL {
        try baseDir().appendingPathComponent(name)
    }

    private func ensureLoadedLocked() {
        guard !loaded else { return }
        loaded = true
        guard let url = try? manifestURL(),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([ManualUploadRecord].self, from: data) else {
            records = []
            return
        }
        // Drop incomplete staging entries left from a crash mid-copy and remove orphan disk files
        records = decoded.filter { $0.status != "staging" }
        saveManifestLocked()
        cleanupOrphanFilesLocked()
    }

    func orphanFilesStats() -> (bytes: Int64, count: Int) {
        workQueue.sync {
            ensureLoadedLocked()
            return orphanFilesStatsLocked()
        }
    }

    func cleanupOrphanFiles() {
        workQueue.async {
            self.ensureLoadedLocked()
            self.cleanupOrphanFilesLocked()
        }
    }

    private func isActiveManualUploadFile(_ filename: String, activeIds: Set<String>) -> Bool {
        if filename == "queue.json" { return true }
        for id in activeIds {
            if filename == "\(id).bin" || (filename.hasPrefix("\(id)-") && filename.hasSuffix(".tmp")) {
                return true
            }
        }
        return false
    }

    private func orphanFilesStatsLocked() -> (bytes: Int64, count: Int) {
        guard let dir = try? baseDir(),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else {
            return (0, 0)
        }
        let activeIds = Set(records.filter { $0.status == "queued" || $0.status == "uploading" || $0.status == "paused" || $0.status == "error" || $0.status == "staging" }.map { $0.id })
        var bytes: Int64 = 0
        var count = 0
        for file in files {
            if isActiveManualUploadFile(file.lastPathComponent, activeIds: activeIds) { continue }
            if let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true {
                bytes += Int64(values.fileSize ?? 0)
                count += 1
            }
        }
        return (bytes, count)
    }

    private func cleanupOrphanFilesLocked() {
        guard let dir = try? baseDir(),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return
        }
        let activeIds = Set(records.filter { $0.status == "queued" || $0.status == "uploading" || $0.status == "paused" || $0.status == "error" || $0.status == "staging" }.map { $0.id })
        for file in files {
            if !isActiveManualUploadFile(file.lastPathComponent, activeIds: activeIds) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func saveManifestLocked() {
        guard let url = try? manifestURL(),
              let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
    }

    private func cleanupRecordFiles(id: String) {
        if let staged = try? stagedFileURL(id: id) {
            try? FileManager.default.removeItem(at: staged)
        }
        if let dir = try? baseDir(),
           let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in files where f.lastPathComponent.hasPrefix("\(id)-") && f.lastPathComponent.hasSuffix(".tmp") {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    private func emitUpdateLocked() {
        let payload = records.filter { $0.status != "staging" }.map { $0.toDict() }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(
                "window.dispatchEvent(new CustomEvent('cloudlane-manual-upload-update',{detail:\(json)}))",
                completionHandler: nil
            )
        }
    }

    private func emitCompletedLocked(spaceId: String, parentId: String, name: String) {
        let dict: [String: String] = ["spaceId": spaceId, "parentId": parentId, "name": name]
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let json = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(
                "window.dispatchEvent(new CustomEvent('cloudlane-manual-upload-completed',{detail:\(json)}))",
                completionHandler: nil
            )
        }
    }

    // MARK: - Bridge API

    func stageBegin(_ call: CAPPluginCall) {
        guard let id = call.getString("id"), !id.isEmpty,
              let spaceId = call.getString("spaceId"), !spaceId.isEmpty,
              let name = call.getString("name"), !name.isEmpty,
              let serverOrigin = call.getString("serverOrigin"), !serverOrigin.isEmpty else {
            call.reject("上传任务参数无效"); return
        }
        let parentId = call.getString("parentId") ?? "0"
        let mimeType = call.getString("mimeType") ?? "application/octet-stream"
        let size = Int64(call.getDouble("size") ?? 0)
        let isPrivate = call.getBool("isPrivate") ?? false
        let sha256 = call.getString("sha256")
        let cleanOrigin = serverOrigin.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))

        workQueue.async {
            self.ensureLoadedLocked()
            do {
                let fileURL = try self.stagedFileURL(id: id)
                try? FileManager.default.removeItem(at: fileURL)
                guard FileManager.default.createFile(atPath: fileURL.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
                    call.reject("无法创建上传缓存文件"); return
                }
                let record = ManualUploadRecord(
                    id: id,
                    spaceId: spaceId,
                    parentId: parentId,
                    name: name,
                    mimeType: mimeType.isEmpty ? "application/octet-stream" : mimeType,
                    size: size,
                    serverOrigin: cleanOrigin,
                    isPrivate: isPrivate,
                    status: "staging",
                    percent: 0,
                    message: "准备上传…",
                    error: "",
                    uploadSessionId: nil,
                    uploadMode: nil,
                    chunkSize: 0,
                    chunkCount: 0,
                    nextChunkIndex: 0,
                    sha256: sha256,
                    conflictPolicy: nil,
                    attempts: 0,
                    createdAt: Date().timeIntervalSince1970
                )
                self.records.removeAll { $0.id == id }
                self.records.append(record)
                call.resolve()
            } catch {
                call.reject(error.localizedDescription)
            }
        }
    }

    func stageAppend(_ call: CAPPluginCall) {
        guard let id = call.getString("id"), !id.isEmpty,
              let b64 = call.getString("data"),
              let chunk = Data(base64Encoded: b64) else {
            call.reject("分块数据无效"); return
        }
        workQueue.async {
            do {
                let fileURL = try self.stagedFileURL(id: id)
                let handle = try FileHandle(forWritingTo: fileURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: chunk)
                call.resolve()
            } catch {
                call.reject(error.localizedDescription)
            }
        }
    }

    func stageCommit(_ call: CAPPluginCall) {
        guard let id = call.getString("id"), !id.isEmpty else {
            call.reject("任务 ID 无效"); return
        }
        let privateToken = call.getString("privateToken") ?? ""
        workQueue.async {
            self.ensureLoadedLocked()
            guard let idx = self.records.firstIndex(where: { $0.id == id }) else {
                call.reject("未找到待提交的上传任务"); return
            }
            if !privateToken.isEmpty {
                self.privateTokens[self.records[idx].spaceId] = privateToken
                self.privateTokens["*"] = privateToken
            }
            self.records[idx].status = "queued"
            self.records[idx].message = ""
            self.records[idx].error = ""
            self.saveManifestLocked()
            self.emitUpdateLocked()
            call.resolve(["items": self.records.filter { $0.status != "staging" }.map { $0.toDict() }])
            self.pumpLocked()
        }
    }

    func list(_ call: CAPPluginCall) {
        workQueue.async {
            self.ensureLoadedLocked()
            // Reconcile any interrupted non-private tasks after cold start / process kill
            self.uploadSession.getAllTasks { tasks in
                self.workQueue.async {
                    let liveRecordIds = Set(tasks.compactMap { $0.taskDescription?.split(separator: "|").first.map(String.init) })
                    var changed = false
                    for i in self.records.indices {
                        let rec = self.records[i]
                        if rec.status == "uploading" && !liveRecordIds.contains(rec.id) && self.activeRecordId != rec.id {
                            if rec.isPrivate {
                                self.records[i].status = "error"
                                self.records[i].error = "私密空间已锁定，请解锁后重试"
                                self.records[i].message = ""
                            } else {
                                self.records[i].status = "queued"
                                self.records[i].message = ""
                            }
                            changed = true
                        }
                    }
                    if changed { self.saveManifestLocked() }
                    let visible = self.records.filter { $0.status != "staging" }.map { $0.toDict() }
                    call.resolve(["items": visible])
                    if self.records.contains(where: { $0.status == "queued" }) {
                        self.pumpLocked()
                    }
                }
            }
        }
    }

    func pause(_ call: CAPPluginCall) {
        guard let id = call.getString("id") else { call.resolve(); return }
        workQueue.async {
            self.ensureLoadedLocked()
            if let idx = self.records.firstIndex(where: { $0.id == id }) {
                if self.records[idx].status == "uploading" || self.records[idx].status == "queued" {
                    let cancelRunId = self.activeRecordId == id ? self.activeRunId : nil
                    self.records[idx].status = "paused"
                    self.records[idx].message = ""
                    self.saveManifestLocked()
                    self.cancelBackgroundTasksLocked(forRecordId: id, runId: cancelRunId)
                    if self.activeRecordId == id {
                        self.activeRecordId = nil
                        self.pumping = false
                        self.activeRunId += 1
                        self.activeCompletedChunks.removeAll()
                        self.activeInFlightChunks.removeAll()
                        self.activeChunkProgress.removeAll()
                    }
                    self.emitUpdateLocked()
                    self.pumpLocked()
                }
            }
            call.resolve()
        }
    }

    func pauseAll(_ call: CAPPluginCall) {
        workQueue.async {
            self.ensureLoadedLocked()
            for i in self.records.indices where self.records[i].status == "uploading" || self.records[i].status == "queued" {
                let recId = self.records[i].id
                let cancelRunId = self.activeRecordId == recId ? self.activeRunId : nil
                self.records[i].status = "paused"
                self.records[i].message = ""
                self.cancelBackgroundTasksLocked(forRecordId: recId, runId: cancelRunId)
            }
            self.activeRecordId = nil
            self.pumping = false
            self.activeRunId += 1
            self.activeCompletedChunks.removeAll()
            self.activeInFlightChunks.removeAll()
            self.activeChunkProgress.removeAll()
            self.saveManifestLocked()
            self.emitUpdateLocked()
            call.resolve()
        }
    }

    func resume(_ call: CAPPluginCall) {
        guard let id = call.getString("id") else { call.resolve(); return }
        let privateToken = call.getString("privateToken") ?? ""
        let conflictPolicy = call.getString("conflictPolicy")
        workQueue.async {
            self.ensureLoadedLocked()
            if let idx = self.records.firstIndex(where: { $0.id == id }) {
                if !privateToken.isEmpty {
                    self.privateTokens[self.records[idx].spaceId] = privateToken
                    self.privateTokens["*"] = privateToken
                }
                if let cp = conflictPolicy, !cp.isEmpty {
                    if self.records[idx].conflictPolicy != cp {
                        self.records[idx].conflictPolicy = cp
                        self.records[idx].uploadSessionId = nil
                    }
                }
                if self.records[idx].status == "paused" || self.records[idx].status == "error" {
                    self.records[idx].status = "queued"
                    self.records[idx].error = ""
                    self.records[idx].message = ""
                    self.saveManifestLocked()
                    self.emitUpdateLocked()
                    self.pumpLocked()
                }
            }
            call.resolve()
        }
    }

    func retryAll(_ call: CAPPluginCall) {
        let privateToken = call.getString("privateToken") ?? ""
        let conflictPolicy = call.getString("conflictPolicy")
        let onlyConflicts = call.getBool("onlyConflicts") ?? false
        workQueue.async {
            self.ensureLoadedLocked()
            if !privateToken.isEmpty {
                self.privateTokens["*"] = privateToken
            }
            var retried = 0
            for i in self.records.indices where self.records[i].status == "paused" || self.records[i].status == "error" {
                if onlyConflicts && !self.records[i].error.contains("同名") {
                    continue
                }
                if self.records[i].isPrivate && privateToken.isEmpty && self.privateTokens[self.records[i].spaceId] == nil {
                    continue
                }
                if !privateToken.isEmpty && self.records[i].isPrivate {
                    self.privateTokens[self.records[i].spaceId] = privateToken
                }
                if let cp = conflictPolicy, !cp.isEmpty, self.records[i].conflictPolicy != cp {
                    self.records[i].conflictPolicy = cp
                    self.records[i].uploadSessionId = nil
                }
                self.records[i].status = "queued"
                self.records[i].error = ""
                self.records[i].message = ""
                retried += 1
            }
            self.saveManifestLocked()
            self.emitUpdateLocked()
            if retried > 0 { self.pumpLocked() }
            call.resolve(["retried": retried])
        }
    }

    func preview(_ call: CAPPluginCall) {
        guard let id = call.getString("id"), !id.isEmpty else {
            call.resolve(["dataUrl": ""]); return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let url = try? self.stagedFileURL(id: id), FileManager.default.fileExists(atPath: url.path) else {
                call.resolve(["dataUrl": ""]); return
            }
            // Try image thumbnail via ImageIO (supports HEIC/JPG/PNG/WEBP with low memory)
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 480,
                    kCGImageSourceCreateThumbnailWithTransform: true
                ]
                if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                    let ui = UIImage(cgImage: cg)
                    if let jpeg = ui.jpegData(compressionQuality: 0.78) {
                        call.resolve(["dataUrl": "data:image/jpeg;base64," + jpeg.base64EncodedString()])
                        return
                    }
                }
            }
            // Fallback: try video first-frame thumbnail
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 480)
            if let cg = try? gen.copyCGImage(at: .zero, actualTime: nil),
               let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.78) {
                call.resolve(["dataUrl": "data:image/jpeg;base64," + jpeg.base64EncodedString()])
                return
            }
            call.resolve(["dataUrl": ""])
        }
    }

    func cancel(_ call: CAPPluginCall) {
        guard let id = call.getString("id") else { call.resolve(); return }
        workQueue.async {
            self.ensureLoadedLocked()
            self.cancelBackgroundTasksLocked(forRecordId: id)
            self.cleanupRecordFiles(id: id)
            self.records.removeAll { $0.id == id }
            if self.activeRecordId == id { self.activeRecordId = nil; self.pumping = false }
            self.saveManifestLocked()
            self.emitUpdateLocked()
            self.pumpLocked()
            call.resolve()
        }
    }

    func clearFinished(_ call: CAPPluginCall) {
        workQueue.async {
            self.ensureLoadedLocked()
            let finishedIds = self.records.filter { $0.status == "completed" || $0.status == "cancelled" }.map { $0.id }
            for id in finishedIds { self.cleanupRecordFiles(id: id) }
            self.records.removeAll { $0.status == "completed" || $0.status == "cancelled" }
            self.saveManifestLocked()
            self.emitUpdateLocked()
            call.resolve()
        }
    }

    func clearAll() {
        workQueue.async {
            self.ensureLoadedLocked()
            self.privateTokens.removeAll()
            for rec in self.records {
                self.cancelBackgroundTasksLocked(forRecordId: rec.id)
                self.cleanupRecordFiles(id: rec.id)
            }
            self.records.removeAll()
            self.activeRecordId = nil
            self.pumping = false
            self.saveManifestLocked()
            self.emitUpdateLocked()
        }
    }

    func lockPrivate() {
        workQueue.async {
            self.ensureLoadedLocked()
            self.privateTokens.removeAll()
            var changed = false
            for i in self.records.indices where self.records[i].isPrivate && (self.records[i].status == "uploading" || self.records[i].status == "queued") {
                self.cancelBackgroundTasksLocked(forRecordId: self.records[i].id)
                self.records[i].status = "error"
                self.records[i].error = "私密空间已锁定，请解锁后重试"
                self.records[i].message = ""
                if self.activeRecordId == self.records[i].id {
                    self.activeRecordId = nil
                    self.pumping = false
                }
                changed = true
            }
            if changed {
                self.saveManifestLocked()
                self.emitUpdateLocked()
                self.pumpLocked()
            }
        }
    }

    private func cancelBackgroundTasksLocked(forRecordId id: String, runId: Int? = nil) {
        let prefix = runId.map { "\(id)|\($0)|" } ?? "\(id)|"
        uploadSession.getAllTasks { tasks in
            for t in tasks where t.taskDescription?.hasPrefix(prefix) == true {
                t.cancel()
            }
        }
    }

    private func isRunActive(recordId: String, runId: Int) -> Bool {
        workQueue.sync {
            self.activeRecordId == recordId && self.activeRunId == runId
        }
    }

    // MARK: - Pump & Background Upload State Machine

    private func pumpLocked() {
        guard !pumping, activeRecordId == nil else { return }
        guard let idx = records.firstIndex(where: { $0.status == "queued" }) else { return }
        pumping = true
        activeRunId += 1
        let runId = activeRunId
        activeRecordId = records[idx].id
        activeCompletedChunks.removeAll()
        activeInFlightChunks.removeAll()
        activeChunkProgress.removeAll()
        activeChunkRetries.removeAll()
        activeMaxConcurrency = 4
        records[idx].status = "uploading"
        records[idx].attempts += 1
        records[idx].error = ""
        records[idx].message = "准备传输…"
        let record = records[idx]
        saveManifestLocked()
        emitUpdateLocked()
        Task.detached(priority: .utility) {
            await self.startOrContinue(recordId: record.id, runId: runId)
        }
    }

    private func readToken(_ key: String) -> String? {
        if let v = UserDefaults.standard.string(forKey: "CapacitorStorage.cloudlane.\(key)"), !v.isEmpty { return v }
        return nil
    }

    private func refreshAccessToken(origin: String) async -> Bool {
        guard let refresh = readToken("refreshToken"),
              let url = URL(string: origin + "/api/v1/auth/refresh") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Cloudlane", forHTTPHeaderField: "X-Requested-With")
        req.setValue("IOS", forHTTPHeaderField: "X-Client-Type")
        req.setValue(refresh, forHTTPHeaderField: "X-Refresh-Token")
        guard let (data, resp) = try? await apiSession.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["code"] as? Int) == 0,
              let payload = json["data"] as? [String: Any],
              let newAccess = payload["accessToken"] as? String, !newAccess.isEmpty else { return false }
        let nowMs = String(Int64(Date().timeIntervalSince1970 * 1000))
        UserDefaults.standard.set(newAccess, forKey: "CapacitorStorage.cloudlane.accessToken")
        if let newRefresh = payload["refreshToken"] as? String, !newRefresh.isEmpty {
            UserDefaults.standard.set(newRefresh, forKey: "CapacitorStorage.cloudlane.refreshToken")
        }
        UserDefaults.standard.set(nowMs, forKey: "CapacitorStorage.cloudlane.tokenUpdatedAt")
        // Signal JS warm-resume drainCompleted() to pull rotated tokens into in-memory TokenStorage.
        UserDefaults.standard.set(true, forKey: "cloudlane.native.bgBackup.tokenRefreshed.v1")
        return true
    }

    private func apiJSON(origin: String, method: String, path: String, privateToken: String?, body: [String: Any]? = nil, allowRefresh: Bool = true) async throws -> [String: Any] {
        guard let url = URL(string: origin + "/api" + path) else {
            throw NSError(domain: "ManualUpload", code: 400, userInfo: [NSLocalizedDescriptionKey: "服务器地址无效"])
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("IOS", forHTTPHeaderField: "X-Client-Type")
        if let access = readToken("accessToken") {
            req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        }
        if let pt = privateToken, !pt.isEmpty {
            req.setValue(pt, forHTTPHeaderField: "X-Private-Token")
        }
        if let body = body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await apiSession.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && allowRefresh {
            if await refreshAccessToken(origin: origin) {
                return try await apiJSON(origin: origin, method: method, path: path, privateToken: privateToken, body: body, allowRefresh: false)
            }
            throw NSError(domain: "ManualUpload", code: 401, userInfo: [NSLocalizedDescriptionKey: "登录已失效，请重新登录"])
        }
        if status == 423 {
            throw NSError(domain: "ManualUpload", code: 423, userInfo: [NSLocalizedDescriptionKey: "私密空间已锁定，请解锁后重试"])
        }
        let parsed = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if let code = parsed["code"] as? Int, code != 0 {
            let msg = (parsed["msg"] as? String) ?? "上传失败（\(code)）"
            throw NSError(domain: "ManualUpload", code: code, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        guard (200..<300).contains(status) else {
            throw NSError(domain: "ManualUpload", code: status, userInfo: [NSLocalizedDescriptionKey: "上传失败（HTTP \(status)）"])
        }
        return (parsed["data"] as? [String: Any]) ?? [:]
    }

    private func getRecord(_ id: String) -> (ManualUploadRecord, String?)? {
        return workQueue.sync {
            guard let rec = records.first(where: { $0.id == id }) else { return nil }
            let pt = rec.isPrivate ? (privateTokens[rec.spaceId] ?? privateTokens["*"]) : nil
            return (rec, pt)
        }
    }

    private func failRecord(_ id: String, message: String) {
        workQueue.async {
            if let idx = self.records.firstIndex(where: { $0.id == id }) {
                if self.records[idx].status == "uploading" {
                    self.records[idx].status = "error"
                    self.records[idx].error = message
                    self.records[idx].message = ""
                }
            }
            if self.activeRecordId == id { self.activeRecordId = nil; self.pumping = false }
            self.saveManifestLocked()
            self.emitUpdateLocked()
            self.pumpLocked()
        }
    }

    private func isVideoFilename(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ["mov", "mp4", "m4v", "mkv", "avi", "webm", "ogv"].contains(ext)
    }

    private func completeRecord(_ id: String, fileId: String? = nil) {
        workQueue.async {
            var completedRec: ManualUploadRecord?
            var previewSourceURL: URL?
            if let idx = self.records.firstIndex(where: { $0.id == id }) {
                self.records[idx].status = "completed"
                self.records[idx].percent = 100
                self.records[idx].message = ""
                self.records[idx].error = ""
                completedRec = self.records[idx]
                // 非私密视频（2 MiB ~ 500 MiB）：在清理源文件前将其移出，后台硬件生成 720p faststart 预览副本直传 R2（零服务器带宽）
                if let rec = completedRec, !rec.isPrivate, let fid = fileId, !fid.isEmpty,
                   self.isVideoFilename(rec.name), rec.size >= 2 * 1024 * 1024, rec.size <= 500 * 1024 * 1024,
                   let staged = try? self.stagedFileURL(id: id), FileManager.default.fileExists(atPath: staged.path),
                   let dst = try? self.partFileURL(name: "preview-src-\(id).\((rec.name as NSString).pathExtension.isEmpty ? "mov" : (rec.name as NSString).pathExtension)") {
                    try? FileManager.default.removeItem(at: dst)
                    if (try? FileManager.default.moveItem(at: staged, to: dst)) != nil {
                        previewSourceURL = dst
                    }
                }
            }
            self.cleanupRecordFiles(id: id)
            if self.activeRecordId == id { self.activeRecordId = nil; self.pumping = false }
            self.saveManifestLocked()
            self.emitUpdateLocked()
            if let rec = completedRec {
                self.emitCompletedLocked(spaceId: rec.spaceId, parentId: rec.parentId, name: rec.name)
                if let src = previewSourceURL, let fid = fileId, !fid.isEmpty {
                    let origin = rec.serverOrigin
                    let spaceId = rec.spaceId
                    Task.detached(priority: .background) {
                        await self.generateAndUploadClientVideoPreview(sourceURL: src, origin: origin, spaceId: spaceId, fileId: fid)
                    }
                }
            }
            self.pumpLocked()
        }
    }

    /// 利用 iPhone 硬件编码器在本地生成 720p +faststart 轻量 MP4 预览副本并直传 R2，服务器零入站/出站带宽与 CPU 开销。
    private func generateAndUploadClientVideoPreview(sourceURL: URL, origin: String, spaceId: String, fileId: String) async {
        let outURL = sourceURL.deletingLastPathComponent().appendingPathComponent("preview-out-\(UUID().uuidString).mp4")
        defer {
            try? FileManager.default.removeItem(at: sourceURL)
            try? FileManager.default.removeItem(at: outURL)
        }
        do {
            // 1. 向服务端申请 R2 预签名 PUT 地址（若非远程 R2 存储会自动拒绝并静默退出）
            let ticket = try await apiJSON(origin: origin, method: "POST", path: "/v1/spaces/\(spaceId)/nodes/\(fileId)/preview/video/client-upload", privateToken: nil)
            guard let uploadUrlStr = ticket["uploadUrl"] as? String,
                  let uploadURL = URL(string: uploadUrlStr),
                  let storageKey = ticket["storageKey"] as? String, !storageKey.isEmpty else { return }
            let versionIdStr = String(describing: ticket["versionId"] ?? "")

            // 2. 硬件导出 720p H.264+AAC + moov-at-front faststart MP4
            let asset = AVURLAsset(url: sourceURL)
            guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else { return }
            exporter.outputURL = outURL
            exporter.outputFileType = .mp4
            exporter.shouldOptimizeForNetworkUse = true
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                exporter.exportAsynchronously { cont.resume() }
            }
            guard exporter.status == .completed,
                  let attrs = try? FileManager.default.attributesOfItem(atPath: outURL.path),
                  let outSize = attrs[.size] as? Int64, outSize > 0, outSize <= 120 * 1024 * 1024 else { return }

            // 3. 直传至 R2（完全不经过应用服务器）
            var putReq = URLRequest(url: uploadURL)
            putReq.httpMethod = "PUT"
            putReq.httpShouldHandleCookies = false
            putReq.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
            let (_, putResp) = try await apiSession.upload(for: putReq, fromFile: outURL)
            guard let http = putResp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }

            // 4. 通知服务端校验 R2 对象并登记 READY 预览副本
            var body: [String: Any] = ["storageKey": storageKey]
            if let vid = Int64(versionIdStr) { body["versionId"] = vid }
            _ = try await apiJSON(origin: origin, method: "POST", path: "/v1/spaces/\(spaceId)/nodes/\(fileId)/preview/video/client-complete", privateToken: nil, body: body)
        } catch {
            // 预览副本生成为尽力而为的后台增强，绝不影响原件上传结果
        }
    }

    private func startOrContinue(recordId: String, runId: Int) async {
        guard isRunActive(recordId: recordId, runId: runId),
              let (rec, pt) = getRecord(recordId), rec.status == "uploading" else { return }
        if rec.isPrivate && (pt == nil || pt!.isEmpty) {
            failRecord(recordId, message: "私密空间已锁定，请解锁后重试")
            return
        }
        guard let stagedURL = try? stagedFileURL(id: recordId), FileManager.default.fileExists(atPath: stagedURL.path) else {
            failRecord(recordId, message: "本地缓存文件已失效，请重新选择上传")
            return
        }
        do {
            var session: [String: Any]
            if let sid = rec.uploadSessionId, !sid.isEmpty {
                do {
                    session = try await apiJSON(origin: rec.serverOrigin, method: "GET", path: "/v1/uploads/\(sid)", privateToken: pt)
                } catch {
                    session = try await createServerSession(rec: rec, privateToken: pt)
                }
            } else {
                session = try await createServerSession(rec: rec, privateToken: pt)
            }
            guard isRunActive(recordId: recordId, runId: runId) else { return }
            let status = (session["status"] as? String) ?? "UPLOADING"
            if status == "COMPLETED" || status == "SKIPPED" {
                completeRecord(recordId)
                return
            }
            if status == "CANCELLED" || status == "EXPIRED" {
                session = try await createServerSession(rec: rec, privateToken: pt)
                let createdStatus = (session["status"] as? String) ?? ""
                if createdStatus == "COMPLETED" || createdStatus == "SKIPPED" {
                    completeRecord(recordId)
                    return
                }
            }
            let sid = String(describing: session["id"] ?? "")
            let chunkSize = (session["chunkSize"] as? Int) ?? (5 * 1024 * 1024)
            let chunkCount = max(1, (session["chunkCount"] as? Int) ?? 1)
            let uploadMode = (session["uploadMode"] as? String) ?? "PROXY"

            if status == "QUEUED" || status == "PROCESSING" {
                try await finalizeAndPoll(recordId: recordId, origin: rec.serverOrigin, sessionId: sid, privateToken: pt, alreadyQueued: true)
                return
            }

            // For S3 DIRECT mode, GET /v1/uploads/{id} does not query S3 ListParts;
            // POST /v1/uploads/{id}/direct initializes multipart and returns the authoritative `received` part list.
            var received = Set((session["received"] as? [Int]) ?? [])
            var serverConcurrency = 4
            if uploadMode == "DIRECT" {
                let directInfo = try await apiJSON(origin: rec.serverOrigin, method: "POST", path: "/v1/uploads/\(sid)/direct", privateToken: pt)
                received = Set((directInfo["received"] as? [Int]) ?? [])
                if let c = directInfo["concurrency"] as? Int {
                    serverConcurrency = max(2, min(4, c))
                }
            }
            guard isRunActive(recordId: recordId, runId: runId) else { return }

            workQueue.sync {
                guard self.activeRecordId == recordId && self.activeRunId == runId else { return }
                if let idx = self.records.firstIndex(where: { $0.id == recordId }) {
                    self.records[idx].uploadSessionId = sid
                    self.records[idx].chunkSize = chunkSize
                    self.records[idx].chunkCount = chunkCount
                    self.records[idx].uploadMode = uploadMode
                    self.activeMaxConcurrency = serverConcurrency
                    self.activeCompletedChunks = received
                    self.activeInFlightChunks.removeAll()
                    self.activeChunkProgress.removeAll()
                    self.records[idx].percent = min(99, Int(Double(received.count) / Double(chunkCount) * 95.0))
                    self.saveManifestLocked()
                    self.emitUpdateLocked()
                }
            }

            try await dispatchNextChunks(recordId: recordId, runId: runId)
        } catch {
            if isRunActive(recordId: recordId, runId: runId) {
                failRecord(recordId, message: error.localizedDescription)
            }
        }
    }

    private func dispatchNextChunks(recordId: String, runId: Int) async throws {
        guard isRunActive(recordId: recordId, runId: runId),
              let (rec, pt) = getRecord(recordId), rec.status == "uploading",
              let sid = rec.uploadSessionId, !sid.isEmpty,
              let stagedURL = try? stagedFileURL(id: recordId) else { return }
        let chunkCount = max(1, rec.chunkCount)
        let chunkSize = rec.chunkSize > 0 ? rec.chunkSize : (5 * 1024 * 1024)
        let uploadMode = rec.uploadMode ?? "PROXY"

        let toSchedule: [Int] = workQueue.sync {
            guard self.activeRecordId == recordId && self.activeRunId == runId else { return [] }
            var picked: [Int] = []
            while self.activeInFlightChunks.count + picked.count < self.activeMaxConcurrency {
                if let next = (0..<chunkCount).first(where: { !self.activeCompletedChunks.contains($0) && !self.activeInFlightChunks.contains($0) && !picked.contains($0) }) {
                    picked.append(next)
                } else {
                    break
                }
            }
            for c in picked { self.activeInFlightChunks.insert(c) }
            return picked
        }

        if !toSchedule.isEmpty {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for idx in toSchedule {
                    group.addTask {
                        try await self.scheduleBackgroundChunk(
                            recordId: recordId,
                            runId: runId,
                            rec: rec,
                            stagedURL: stagedURL,
                            sessionId: sid,
                            uploadMode: uploadMode,
                            chunkIndex: idx,
                            chunkSize: chunkSize,
                            chunkCount: chunkCount,
                            privateToken: pt
                        )
                    }
                }
                try await group.waitForAll()
            }
            return
        }

        let allDone: Bool = workQueue.sync {
            self.activeRecordId == recordId && self.activeRunId == runId && self.activeInFlightChunks.isEmpty && self.activeCompletedChunks.count >= chunkCount
        }
        if allDone {
            try await finalizeAndPoll(recordId: recordId, origin: rec.serverOrigin, sessionId: sid, privateToken: pt, alreadyQueued: false)
        }
    }

    private func createServerSession(rec: ManualUploadRecord, privateToken: String?) async throws -> [String: Any] {
        var body: [String: Any] = [
            "spaceId": rec.spaceId,
            "parentId": rec.parentId,
            "name": rec.name,
            "size": rec.size,
            "mimeType": rec.mimeType
        ]
        if let sha = rec.sha256, !sha.isEmpty {
            body["expectedSha256"] = sha
        }
        var path = "/v1/uploads"
        if let cp = rec.conflictPolicy, !cp.isEmpty {
            path += "?backupConflict=\(cp)"
        }
        return try await apiJSON(origin: rec.serverOrigin, method: "POST", path: path, privateToken: privateToken, body: body)
    }

    private func scheduleBackgroundChunk(
        recordId: String,
        runId: Int,
        rec: ManualUploadRecord,
        stagedURL: URL,
        sessionId: String,
        uploadMode: String,
        chunkIndex: Int,
        chunkSize: Int,
        chunkCount: Int,
        privateToken: String?
    ) async throws {
        let start = Int64(chunkIndex) * Int64(chunkSize)
        let end = min(rec.size, start + Int64(chunkSize))
        let partName = "\(recordId)-r\(runId)-part-\(chunkIndex).tmp"
        let partURL = try partFileURL(name: partName)
        try? FileManager.default.removeItem(at: partURL)

        var req: URLRequest
        if uploadMode == "DIRECT" {
            let presigned = try await apiJSON(origin: rec.serverOrigin, method: "GET", path: "/v1/uploads/\(sessionId)/direct/parts/\(chunkIndex)", privateToken: privateToken)
            guard isRunActive(recordId: recordId, runId: runId) else { return }
            guard let rawUrl = (presigned["uploadUrl"] as? String) ?? (presigned["url"] as? String),
                  let targetURL = URL(string: rawUrl) else {
                throw NSError(domain: "ManualUpload", code: 500, userInfo: [NSLocalizedDescriptionKey: "获取直传分片地址失败"])
            }
            try writeFileSlice(from: stagedURL, start: start, end: end, to: partURL)
            req = URLRequest(url: targetURL)
            req.httpMethod = "PUT"
            req.httpShouldHandleCookies = false
        } else {
            guard isRunActive(recordId: recordId, runId: runId) else { return }
            guard let targetURL = URL(string: rec.serverOrigin + "/api/v1/uploads/\(sessionId)/chunks/\(chunkIndex)") else {
                throw NSError(domain: "ManualUpload", code: 400, userInfo: [NSLocalizedDescriptionKey: "分片地址无效"])
            }
            let boundary = "----CloudlaneManual\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
            try writeMultipartSlice(from: stagedURL, start: start, end: end, filename: rec.name, boundary: boundary, to: partURL)
            req = URLRequest(url: targetURL)
            req.httpMethod = "PUT"
            req.httpShouldHandleCookies = false
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.setValue("IOS", forHTTPHeaderField: "X-Client-Type")
            if let access = readToken("accessToken") {
                req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            }
            if let pt = privateToken, !pt.isEmpty {
                req.setValue(pt, forHTTPHeaderField: "X-Private-Token")
            }
        }

        guard isRunActive(recordId: recordId, runId: runId) else {
            try? FileManager.default.removeItem(at: partURL)
            return
        }

        workQueue.sync {
            guard self.activeRecordId == recordId && self.activeRunId == runId else { return }
            if let idx = self.records.firstIndex(where: { $0.id == recordId }) {
                self.records[idx].nextChunkIndex = chunkIndex
                let isDirect = uploadMode == "DIRECT"
                self.records[idx].message = chunkCount > 1
                    ? (isDirect ? "直传分片 \(chunkIndex + 1)/\(chunkCount)" : "上传分片 \(chunkIndex + 1)/\(chunkCount)")
                    : (isDirect ? "正在直传对象存储…" : "正在上传…")
                self.saveManifestLocked()
                self.emitUpdateLocked()
            }
        }

        let task = uploadSession.uploadTask(with: req, fromFile: partURL)
        task.taskDescription = "\(recordId)|\(runId)|\(chunkIndex)|\(partName)"
        task.resume()
    }

    private func finalizeAndPoll(recordId: String, origin: String, sessionId: String, privateToken: String?, alreadyQueued: Bool) async throws {
        workQueue.sync {
            if let idx = self.records.firstIndex(where: { $0.id == recordId }) {
                self.records[idx].percent = 99
                self.records[idx].message = "正在合并与校验…"
                self.saveManifestLocked()
                self.emitUpdateLocked()
            }
        }
        let recSnap = getRecord(recordId)?.0
        let policy = recSnap?.conflictPolicy
        let sha = recSnap?.sha256
        var queryItems: [String] = []
        if let cp = policy, !cp.isEmpty { queryItems.append("backupConflict=\(cp)") }
        if let s = sha, !s.isEmpty { queryItems.append("expectedSha256=\(s)") }
        let finalizePath = "/v1/uploads/\(sessionId)/finalize" + (queryItems.isEmpty ? "" : "?" + queryItems.joined(separator: "&"))
        var state: [String: Any] = alreadyQueued
            ? try await apiJSON(origin: origin, method: "GET", path: "/v1/uploads/\(sessionId)", privateToken: privateToken)
            : try await apiJSON(origin: origin, method: "POST", path: finalizePath, privateToken: privateToken)
        for attempt in 0..<180 {
            let st = (state["status"] as? String) ?? ""
            if st == "COMPLETED" || st == "SKIPPED" {
                let fid = state["fileId"].map { String(describing: $0) }
                completeRecord(recordId, fileId: st == "COMPLETED" ? fid : nil)
                return
            }
            if st == "FAILED" {
                let msg = (state["errorMessage"] as? String) ?? "文件合并失败，请重试"
                throw NSError(domain: "ManualUpload", code: 500, userInfo: [NSLocalizedDescriptionKey: msg])
            }
            if st != "QUEUED" && st != "PROCESSING" {
                throw NSError(domain: "ManualUpload", code: 409, userInfo: [NSLocalizedDescriptionKey: "上传会话已取消或过期"])
            }
            let delayNs: UInt64 = attempt < 6 ? 500_000_000 : 1_500_000_000
            try await Task.sleep(nanoseconds: delayNs)
            state = try await apiJSON(origin: origin, method: "GET", path: "/v1/uploads/\(sessionId)", privateToken: privateToken)
        }
        throw NSError(domain: "ManualUpload", code: 504, userInfo: [NSLocalizedDescriptionKey: "服务端合并超时，请重试"])
    }

    private func writeFileSlice(from source: URL, start: Int64, end: Int64, to destination: URL) throws {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
            throw NSError(domain: "ManualUpload", code: 11, userInfo: [NSLocalizedDescriptionKey: "无法创建临时分片文件"])
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try input.seek(toOffset: UInt64(start))
        var remaining = max(0, end - start)
        while remaining > 0 {
            let data = try input.read(upToCount: Int(min(remaining, 256 * 1024))) ?? Data()
            if data.isEmpty { break }
            try output.write(contentsOf: data)
            remaining -= Int64(data.count)
        }
    }

    private func writeMultipartSlice(from source: URL, start: Int64, end: Int64, filename: String, boundary: String, to destination: URL) throws {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
            throw NSError(domain: "ManualUpload", code: 11, userInfo: [NSLocalizedDescriptionKey: "无法创建分片表单文件"])
        }
        let safeName = filename.replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        let head = "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\nContent-Type: application/octet-stream\r\n\r\n"
        let tail = "\r\n--\(boundary)--\r\n"
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try output.write(contentsOf: Data(head.utf8))
        try input.seek(toOffset: UInt64(start))
        var remaining = max(0, end - start)
        while remaining > 0 {
            let data = try input.read(upToCount: Int(min(remaining, 256 * 1024))) ?? Data()
            if data.isEmpty { break }
            try output.write(contentsOf: data)
            remaining -= Int64(data.count)
        }
        try output.write(contentsOf: Data(tail.utf8))
    }

    // MARK: - URLSessionTaskDelegate

    private func parseTaskDescription(_ desc: String) -> (recordId: String, runId: Int?, chunkIdx: Int, partName: String)? {
        let parts = desc.split(separator: "|")
        if parts.count >= 4 {
            return (String(parts[0]), Int(parts[1]), Int(parts[2]) ?? 0, String(parts[3]))
        }
        if parts.count == 3 {
            return (String(parts[0]), nil, Int(parts[1]) ?? 0, String(parts[2]))
        }
        return nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let desc = task.taskDescription, let parsed = parseTaskDescription(desc) else { return }
        let recordId = parsed.recordId
        let chunkIdx = parsed.chunkIdx
        let frac = totalBytesExpectedToSend > 0 ? min(1.0, Double(totalBytesSent) / Double(totalBytesExpectedToSend)) : 0
        workQueue.async {
            if let r = parsed.runId, self.activeRunId != 0, self.activeRunId != r { return }
            guard let idx = self.records.firstIndex(where: { $0.id == recordId }),
                  self.records[idx].status == "uploading" else { return }
            self.activeChunkProgress[chunkIdx] = frac
            let totalChunks = max(1, self.records[idx].chunkCount)
            let doneCount = Double(self.activeCompletedChunks.count)
            let inFlightFrac = self.activeInFlightChunks.reduce(0.0) { $0 + (self.activeChunkProgress[$1] ?? 0.0) }
            let pct = min(98, Int(((doneCount + inFlightFrac) / Double(totalChunks)) * 96.0))
            if pct > self.records[idx].percent {
                self.records[idx].percent = pct
                self.emitUpdateLocked()
            }
        }
    }

    private func isRetryableTransportError(_ error: Error?, statusCode: Int) -> Bool {
        if let err = error {
            let code = (err as NSError).code
            let retryableCodes: Set<Int> = [
                NSURLErrorSecureConnectionFailed,       // -1200 TLS handshake failure
                NSURLErrorNetworkConnectionLost,        // -1005 connection reset
                NSURLErrorTimedOut,                     // -1001 timeout
                NSURLErrorCannotConnectToHost,          // -1004
                NSURLErrorCannotFindHost,               // -1003
                NSURLErrorNotConnectedToInternet,       // -1009
                NSURLErrorDNSLookupFailed               // -1006
            ]
            return retryableCodes.contains(code)
        }
        return statusCode == 408 || statusCode == 429 || (500...599).contains(statusCode)
    }

    private func scheduleChunkRetryLocked(recordId: String, runId: Int, chunkIdx: Int, idx: Int) -> Bool {
        let attempts = self.activeChunkRetries[chunkIdx] ?? 0
        guard attempts < 3 else { return false }
        let nextAttempt = attempts + 1
        self.activeChunkRetries[chunkIdx] = nextAttempt
        self.activeInFlightChunks.remove(chunkIdx)
        self.activeChunkProgress.removeValue(forKey: chunkIdx)
        self.records[idx].message = "网络抖动，正在重试分片 \(chunkIdx + 1)（\(nextAttempt)/3）…"
        self.emitUpdateLocked()
        let delaySec = UInt64(1 << attempts) // 1s, 2s, 4s
        Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: delaySec * 1_000_000_000)
            guard self.isRunActive(recordId: recordId, runId: runId) else { return }
            do {
                try await self.dispatchNextChunks(recordId: recordId, runId: runId)
            } catch {
                if self.isRunActive(recordId: recordId, runId: runId) {
                    self.failRecord(recordId, message: error.localizedDescription)
                }
            }
        }
        return true
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let desc = task.taskDescription, let parsed = parseTaskDescription(desc) else { return }
        let recordId = parsed.recordId
        let chunkIdx = parsed.chunkIdx
        let partName = parsed.partName
        if let partURL = try? partFileURL(name: partName) {
            try? FileManager.default.removeItem(at: partURL)
        }
        let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        workQueue.async {
            self.ensureLoadedLocked()
            if let r = parsed.runId, self.activeRunId != 0, self.activeRunId != r { return }
            guard let idx = self.records.firstIndex(where: { $0.id == recordId }) else { return }
            guard self.records[idx].status == "uploading" else { return }
            let coldWake = self.activeRecordId != recordId
            if let err = error {
                if (err as NSError).code == NSURLErrorCancelled { return }
                if !coldWake && self.isRetryableTransportError(err, statusCode: 0)
                    && self.scheduleChunkRetryLocked(recordId: recordId, runId: self.activeRunId, chunkIdx: chunkIdx, idx: idx) {
                    return
                }
                self.cancelBackgroundTasksLocked(forRecordId: recordId, runId: parsed.runId)
                self.failRecord(recordId, message: err.localizedDescription)
                return
            }
            if code == 423 {
                self.cancelBackgroundTasksLocked(forRecordId: recordId, runId: parsed.runId)
                self.failRecord(recordId, message: "私密空间已锁定，请解锁后重试")
                return
            }
            if code == 401 {
                self.cancelBackgroundTasksLocked(forRecordId: recordId, runId: parsed.runId)
                let origin = self.records[idx].serverOrigin
                self.activeRunId += 1
                let nextRunId = self.activeRunId
                self.runTrackedBgAsyncLocked {
                    if await self.refreshAccessToken(origin: origin) {
                        await self.startOrContinue(recordId: recordId, runId: nextRunId)
                    } else {
                        self.failRecord(recordId, message: "登录已失效，请重新登录")
                    }
                }
                return
            }
            guard (200..<300).contains(code) else {
                if !coldWake && (code == 403 || self.isRetryableTransportError(nil, statusCode: code))
                    && self.scheduleChunkRetryLocked(recordId: recordId, runId: self.activeRunId, chunkIdx: chunkIdx, idx: idx) {
                    return
                }
                self.cancelBackgroundTasksLocked(forRecordId: recordId, runId: parsed.runId)
                self.failRecord(recordId, message: "文件上传失败，请重试")
                return
            }
            // Pin activeRecordId & pumping across background cold-start wakes so manualUploadList() never double-schedules.
            self.pumping = true
            self.activeRecordId = recordId
            if coldWake {
                self.activeRunId += 1
                let wakeRunId = self.activeRunId
                // Re-hydrate exact received list from server once after a process kill wake
                self.runTrackedBgAsyncLocked {
                    await self.startOrContinue(recordId: recordId, runId: wakeRunId)
                }
            } else {
                let currentRunId = self.activeRunId
                self.activeInFlightChunks.remove(chunkIdx)
                self.activeChunkProgress.removeValue(forKey: chunkIdx)
                self.activeCompletedChunks.insert(chunkIdx)
                let totalChunks = max(1, self.records[idx].chunkCount)
                let pct = min(98, Int((Double(self.activeCompletedChunks.count) / Double(totalChunks)) * 96.0))
                if pct > self.records[idx].percent {
                    self.records[idx].percent = pct
                    self.emitUpdateLocked()
                }
                self.runTrackedBgAsyncLocked {
                    do {
                        try await self.dispatchNextChunks(recordId: recordId, runId: currentRunId)
                    } catch {
                        if self.isRunActive(recordId: recordId, runId: currentRunId) {
                            self.failRecord(recordId, message: error.localizedDescription)
                        }
                    }
                }
            }
        }
    }

    private func runTrackedBgAsyncLocked(_ work: @escaping () async -> Void) {
        pendingBgAsyncCount += 1
        var lease: UIBackgroundTaskIdentifier = .invalid
        DispatchQueue.main.async {
            lease = UIApplication.shared.beginBackgroundTask(withName: "cloudlane.manualUpload.advance") {
                if lease != .invalid {
                    UIApplication.shared.endBackgroundTask(lease)
                    lease = .invalid
                }
            }
        }
        Task.detached(priority: .utility) { [weak self] in
            defer {
                self?.workQueue.async {
                    guard let self = self else { return }
                    self.pendingBgAsyncCount = max(0, self.pendingBgAsyncCount - 1)
                    self.flushBgSessionCompletionIfReadyLocked()
                }
                DispatchQueue.main.async {
                    if lease != .invalid {
                        UIApplication.shared.endBackgroundTask(lease)
                        lease = .invalid
                    }
                }
            }
            await work()
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        workQueue.async {
            self.bgEventsFinished = true
            self.flushBgSessionCompletionIfReadyLocked()
        }
    }
}
