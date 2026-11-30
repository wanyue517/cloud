import Capacitor
import UIKit
import Photos
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import LocalAuthentication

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
        CAPPluginMethod(name: "backupExport", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "setPrivacyProtection", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "privacyReady", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "isAvailable", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "verifyIdentity", returnType: CAPPluginReturnPromise)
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

    @objc func backupList(_ call: CAPPluginCall) {
        guard backupAuthorized() else { call.reject("请在设置中授权相册访问"); return }
        let albums = call.getArray("albums", String.self) ?? []
        let offset = max(0, call.getInt("offset") ?? 0)
        let limit = max(1, min(500, call.getInt("limit") ?? 100))
        DispatchQueue.global(qos: .utility).async {
            var found: [String: PHAsset] = [:]
            func collect(_ result: PHFetchResult<PHAsset>) {
                result.enumerateObjects { asset, _, _ in
                    if asset.mediaType == .image || asset.mediaType == .video { found[asset.localIdentifier] = asset }
                }
            }
            if albums.contains("Camera") {
                collect(PHAsset.fetchAssets(with: nil))
            } else {
                if albums.contains("Screenshots") {
                    PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumScreenshots, options: nil)
                        .enumerateObjects { collection, _, _ in collect(PHAsset.fetchAssets(in: collection, options: nil)) }
                }
                PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
                    .enumerateObjects { collection, _, _ in
                        if let title = collection.localizedTitle, albums.contains(title) {
                            collect(PHAsset.fetchAssets(in: collection, options: nil))
                        }
                    }
            }
            let sorted = found.values.sorted { $0.localIdentifier < $1.localIdentifier }
            let page = sorted.dropFirst(offset).prefix(limit).map { ["id": $0.localIdentifier, "key": self.backupKey($0)] }
            call.resolve(["items": page, "more": offset + page.count < sorted.count])
        }
    }

    @objc func backupExport(_ call: CAPPluginCall) {
        guard backupAuthorized(), let id = call.getString("id"), let key = call.getString("key"),
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
              backupKey(asset) == key else { call.reject("照片已变更或无访问权限，请重新扫描"); return }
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
                    call.resolve(["kind": "file", "sessionId": session, "file": file])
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
