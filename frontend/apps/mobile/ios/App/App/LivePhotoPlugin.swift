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

@objc(LivePhotoPlugin)
public final class LivePhotoPlugin: CAPPlugin, CAPBridgedPlugin, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
    public let identifier = "LivePhotoPlugin"
    public let jsName = "LivePhoto"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "pick", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "pickMedia", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "save", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "cleanup", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "exportFile", returnType: CAPPluginReturnPromise),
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
        context.localizedFallbackTitle = ""
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            call.reject("设备生物识别不可用"); return
        }
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: call.getString("reason") ?? "验证 Cloudlane 身份") { success, error in
            DispatchQueue.main.async {
                if success { call.resolve() }
                else { call.reject(error?.localizedDescription ?? "生物识别验证失败") }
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
        let startPosition = max(0.0, call.getDouble("startPosition") ?? 0.0)
        let requestedRate = call.getFloat("playbackRate") ?? 1.0
        let safeRate: Float = (requestedRate.isFinite && requestedRate > 0 && requestedRate <= 4.0) ? requestedRate : 1.0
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
            let asset = AVURLAsset(url: url)
            let item = AVPlayerItem(asset: asset)
            let player = AVPlayer(playerItem: item)
            player.automaticallyWaitsToMinimizeStalling = true
            let playerVC = CloudlaneVideoPlayerController()
            playerVC.player = player
            playerVC.allowsPictureInPicturePlayback = true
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
                if startPosition > 0.5 {
                    let target = CMTime(seconds: startPosition, preferredTimescale: 600)
                    player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                        player.playImmediately(atRate: safeRate)
                    }
                } else {
                    player.playImmediately(atRate: safeRate)
                }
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
                return ["id": asset.localIdentifier, "key": self.backupKey(asset), "time": time]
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
                    let url = directory.appendingPathComponent("media." + (type?.preferredFilenameExtension ?? "bin"))
                    try await export(original, to: url)
                    var file = resource(url, type?.preferredMIMEType ?? "application/octet-stream")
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
            guard self.pickerCall == nil, !self.saving else { call.reject("正在处理另一张实况照片", "BUSY"); return }
            guard let controller = self.bridge?.viewController, controller.presentedViewController == nil else {
                call.reject("相册暂时无法打开，请关闭当前弹窗后重试"); return
            }
            self.pickerCall = call
            self.mixedSelection = mixed
            var configuration = PHPickerConfiguration()
            configuration.filter = mixed ? .any(of: [.images, .videos]) : .livePhotos
            configuration.selectionLimit = mixed ? 20 : 1
            configuration.preferredAssetRepresentationMode = .current
            let picker = PHPickerViewController(configuration: configuration)
            picker.delegate = self
            controller.present(picker, animated: true)
        }
    }

    public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let call = pickerCall else { return }
        guard let result = results.first else { pickerCall = nil; call.reject("已取消选择", "CANCELLED"); return }
        if mixedSelection {
            Task {
                var items = [[String: Any]]()
                var errors = [String]()
                for item in results {
                    do { items.append(try await self.exportPickedItem(item)) }
                    catch { errors.append(error.localizedDescription) }
                }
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

    private func export(_ resource: PHAssetResource, to url: URL) async throws {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                if let error = error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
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
                    guard status == .authorized || status == .limited else { throw Self.failure("请在系统设置中允许 Cloudlane 添加照片") }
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
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.timeoutIntervalForResource = 1800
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
        notify("Cloudlane · 后台备份进行中", "系统将继续已开始的传输。")
        acquireLease()
    }
    private func acquireLease() {
        guard running, lease == .invalid else { return }
        lease = UIApplication.shared.beginBackgroundTask(withName: "Cloudlane photo backup") { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.expiration?()
                self.running = false
                self.notify("Cloudlane · 后台备份已暂停", "已调度分片可能继续传输，打开 App 后自动恢复。")
                self.releaseLease()
            }
        }
    }
    private func releaseLease() {
        if lease != .invalid { UIApplication.shared.endBackgroundTask(lease); lease = .invalid }
    }
    func end(state: String) {
        let wasRunning = running
        running = false
        expiration = nil
        releaseLease()
        if UIApplication.shared.applicationState != .active && wasRunning {
            notify(state == "finished" ? "Cloudlane · 本轮备份结束" : "Cloudlane · 后台备份已中断",
                   state == "finished" ? "打开 App 可继续扫描剩余相册。" : "打开 App 后将从原上传会话继续。")
        }
    }
    func cancel() {
        cancelledGeneration += 1
        session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
        end(state: "interrupted")
    }
    func reconnect(_ handler: @escaping () -> Void) {
        completion = handler
        _ = session
    }
    func put(_ call: CAPPluginCall) {
        guard let raw = call.getString("url"), let url = URL(string: raw), url.scheme == "https",
              let path = call.getString("path"), let source = URL(string: path), source.isFileURL,
              let key = call.getString("key"), key.range(of: "^[0-9]+-[0-9]+$", options: .regularExpression) != nil,
              let start = call.getInt("start"), let end = call.getInt("end"), start >= 0, end > start,
              end - start <= 128 * 1024 * 1024 else { call.reject("后台分片参数无效"); return }
        let generation = cancelledGeneration
        session.getAllTasks { tasks in
            DispatchQueue.main.async {
                guard self.cancelledGeneration == generation else { call.reject("备份已暂停"); return }
                if tasks.contains(where: { $0.taskDescription == key && $0.state != .completed }) {
                    self.calls[key] = call
                    return
                }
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
                            let data = try input.read(upToCount: min(remaining, 256 * 1024)) ?? Data()
                            guard !data.isEmpty else { throw LivePhotoPlugin.failure("后台分片读取不完整") }
                            try output.write(contentsOf: data)
                            remaining -= data.count
                        }
                    } catch { try? FileManager.default.removeItem(at: file); throw error }
                    var request = URLRequest(url: url)
                    request.httpMethod = "PUT"
                    request.allowsCellularAccess = !(call.getBool("wifiOnly") ?? true)
                    request.httpShouldHandleCookies = false
                    self.calls[key] = call
                    let task = self.session.uploadTask(with: request, fromFile: file)
                    task.taskDescription = key
                    task.resume()
                } catch { call.reject(error.localizedDescription) }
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
        if UIApplication.shared.applicationState != .active && (!running || !ok) {
            notify(ok ? "Cloudlane · 后台分片已上传" : "Cloudlane · 后台备份已中断",
                   "打开 App 后继续剩余分片及入库处理。")
        }
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = completion
        completion = nil
        handler?()
    }
}

private final class CloudlaneVideoPlayerController: AVPlayerViewController {
    var onFinish: (([String: Any]) -> Void)?
    private var finished = false
    private var didReachEnd = false
    private var playbackErrorMessage: String?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?

    override func viewDidLoad() {
        super.viewDidLoad()
        if let item = player?.currentItem {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                self?.didReachEnd = true
            }
            failObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] notification in
                if let err = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError {
                    self?.playbackErrorMessage = err.localizedDescription
                } else {
                    self?.playbackErrorMessage = "原生播放器播放中断"
                }
            }
            statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
                if observed.status == .failed {
                    DispatchQueue.main.async {
                        self?.playbackErrorMessage = observed.error?.localizedDescription ?? "原生播放器无法解码该视频"
                        if self?.presentingViewController != nil && self?.isBeingDismissed == false {
                            self?.dismiss(animated: true)
                        }
                    }
                }
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || isMovingFromParent {
            completeIfNeeded()
        }
    }

    private func completeIfNeeded() {
        guard !finished else { return }
        finished = true
        statusObservation?.invalidate()
        statusObservation = nil
        if let obs = endObserver { NotificationCenter.default.removeObserver(obs); endObserver = nil }
        if let obs = failObserver { NotificationCenter.default.removeObserver(obs); failObserver = nil }
        let current = player.map { CMTimeGetSeconds($0.currentTime()) } ?? 0
        let total = player?.currentItem.map { CMTimeGetSeconds($0.duration) } ?? 0
        let safeCurrent = current.isFinite && current >= 0 ? current : 0
        let safeTotal = total.isFinite && total > 0 ? total : 0
        let itemFailed = player?.currentItem?.status == .failed
        let errText = playbackErrorMessage ?? player?.currentItem?.error?.localizedDescription ?? ""
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        let callback = onFinish
        onFinish = nil
        callback?([
            "currentTime": safeCurrent,
            "duration": safeTotal,
            "ended": didReachEnd,
            "failed": itemFailed || !errText.isEmpty,
            "error": errText
        ])
    }

    deinit {
        if let obs = endObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = failObserver { NotificationCenter.default.removeObserver(obs) }
    }
}
