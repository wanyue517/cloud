import Foundation

// MARK: - Auth API

public enum AuthAPI {
    private static let publicOptions = APIRequestOptions(skipAuth: true, skipRefresh: true)

    public static func loginWithEmail(email: String, password: String) async throws -> EmailLoginResponse {
        struct Payload: Encodable { let email: String; let password: String }
        let body = Payload(email: email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), password: password)
        let resp: EmailLoginResponse = try await APIClient.shared.post("/admin/auth/login/email", body: body, options: publicOptions)
        try await TokenCoordinator.shared.saveTokens(accessToken: resp.accessToken, refreshToken: resp.refreshToken)
        return resp
    }

    public static func sendRegisterCode(email: String) async throws {
        var opts = publicOptions
        opts.query = ["email": email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
        let _: Bool = try await APIClient.shared.post("/admin/auth/register/send-email-code", options: opts)
    }

    public static func registerWithEmail(email: String, code: String, password: String) async throws {
        struct Payload: Encodable { let email: String; let code: String; let password: String }
        let body = Payload(
            email: email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            code: code.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password
        )
        let _: Bool = try await APIClient.shared.post("/admin/auth/email", body: body, options: publicOptions)
    }

    public static func sendPasswordResetCode(email: String) async throws {
        var opts = publicOptions
        opts.query = ["email": email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
        let _: Bool = try await APIClient.shared.post("/admin/auth/password/send-code", options: opts)
    }

    public static func resetPassword(email: String, code: String, newPassword: String) async throws {
        struct Payload: Encodable { let email: String; let code: String; let newPassword: String }
        let body = Payload(
            email: email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            code: code.trimmingCharacters(in: .whitespacesAndNewlines),
            newPassword: newPassword
        )
        let _: Bool = try await APIClient.shared.post("/admin/auth/password/reset", body: body, options: publicOptions)
    }

    public static func logout() async {
        let refresh = await TokenCoordinator.shared.refreshToken()
        var opts = APIRequestOptions(skipRefresh: true)
        if let refresh { opts.headers["X-Refresh-Token"] = refresh }
        try? await APIClient.shared.postVoid("/v1/auth/logout", options: opts)
        OfflineCacheStore.shared.clearPreviewAndThumbCaches()
        await ThumbnailPipeline.shared.clearMemory()
        await SessionManager.shared.markUnauthenticated()
    }

    public static func qrScan(qrId: String) async throws {
        try await APIClient.shared.postVoid("/v1/auth/qr/\(qrId)/scan")
    }

    public static func qrConfirm(qrId: String) async throws {
        try await APIClient.shared.postVoid("/v1/auth/qr/\(qrId)/confirm")
    }
}

// MARK: - Account API

public enum AccountAPI {
    public static func me() async throws -> UserProfile {
        try await APIClient.shared.get("/v1/me")
    }

    public static func updateMe(displayName: String, avatarUrl: String?) async throws {
        struct Payload: Encodable { let displayName: String; let avatarUrl: String? }
        try await APIClient.shared.putVoid("/v1/me", body: Payload(displayName: displayName, avatarUrl: avatarUrl))
    }

    public static func uploadAvatar(data: Data, filename: String = "avatar.jpg") async throws -> String {
        struct UploadedImage: Decodable { let id: String?; let url: String }
        let res: UploadedImage = try await APIClient.shared.uploadMultipart(
            method: "POST",
            path: "/v1/assets/images",
            filename: filename,
            mimeType: "image/jpeg",
            fileData: data,
            extraFields: ["category": "avatar"]
        )
        return res.url
    }

    public static func changePassword(currentPassword: String, newPassword: String) async throws {
        struct Payload: Encodable { let currentPassword: String; let newPassword: String }
        try await APIClient.shared.putVoid("/v1/me/password", body: Payload(currentPassword: currentPassword, newPassword: newPassword))
    }

    public static func listSessions() async throws -> [DeviceSessionItem] {
        try await APIClient.shared.get("/v1/auth/sessions")
    }

    public static func revokeSession(id: String) async throws {
        try await APIClient.shared.deleteVoid("/v1/auth/sessions/\(id)")
    }

    public static func preferences() async throws -> UserPreferences {
        try await APIClient.shared.get("/v1/me/preferences")
    }

    public static func updatePreferences(_ prefs: UserPreferences) async throws -> UserPreferences {
        try await APIClient.shared.put("/v1/me/preferences", body: prefs)
    }

    public static func versionPolicy() async throws -> UserVersionPolicy {
        try await APIClient.shared.get("/v1/me/version-policy")
    }

    public static func updateVersionPolicy(maxVersions: Int) async throws -> UserVersionPolicy {
        struct Payload: Encodable { let maxVersions: Int }
        return try await APIClient.shared.put("/v1/me/version-policy", body: Payload(maxVersions: maxVersions))
    }
}

// MARK: - Drive API

public enum DriveAPI {
    // Spaces
    public static func spaces() async throws -> [Space] {
        try await APIClient.shared.get("/v1/spaces")
    }

    public static func createSpace(name: String, kind: SpaceKind = .personal, description: String? = nil, color: String? = nil) async throws -> String {
        struct Payload: Encodable { let name: String; let kind: String; let description: String?; let color: String? }
        return try await APIClient.shared.post("/v1/spaces", body: Payload(name: name, kind: kind.rawValue, description: description, color: color))
    }

    public static func updateSpace(id: String, name: String, description: String? = nil, color: String? = nil) async throws {
        struct Payload: Encodable { let name: String; let description: String?; let color: String? }
        try await APIClient.shared.putVoid("/v1/spaces/\(id)", body: Payload(name: name, description: description, color: color))
    }

    public static func deleteSpace(id: String, confirmation: String) async throws {
        try await APIClient.shared.deleteVoid("/v1/spaces/\(id)", options: APIRequestOptions(query: ["confirmation": confirmation]))
    }

    // Nodes
    public static func nodes(
        spaceId: String,
        parentId: String = "0",
        page: Int = 1,
        pageSize: Int = 60,
        sort: String = "updatedAt",
        order: String = "desc",
        hidden: Bool = false,
        trashed: Bool = false,
        favorites: Bool = false,
        query: String? = nil
    ) async throws -> NodePage {
        var q: [String: String?] = [
            "parentId": trashed || favorites ? nil : parentId,
            "page": String(page),
            "pageSize": String(pageSize),
            "sort": sort,
            "order": order
        ]
        if hidden { q["hidden"] = "true" }
        if trashed { q["trashed"] = "true" }
        if favorites { q["favorites"] = "true" }
        if let query, !query.isEmpty { q["query"] = query }
        return try await APIClient.shared.get("/v1/spaces/\(spaceId)/nodes", options: APIRequestOptions(query: q))
    }

    public static func nodes(
        spaceId: String,
        parentId: String = "0",
        category: String?,
        page: Int = 1,
        pageSize: Int = 60,
        sort: String = "updatedAt",
        order: String = "desc",
        hidden: Bool = false
    ) async throws -> NodePage {
        var q: [String: String?] = [
            "parentId": parentId,
            "page": String(page),
            "pageSize": String(pageSize),
            "sort": sort,
            "order": order
        ]
        if let category, !category.isEmpty, category != "ALL" { q["category"] = category }
        if hidden { q["hidden"] = "true" }
        return try await APIClient.shared.get("/v1/spaces/\(spaceId)/nodes", options: APIRequestOptions(query: q))
    }

    public static func directoryStats(spaceId: String, parentId: String = "0", hidden: Bool = false) async throws -> DirectoryStats {
        try await APIClient.shared.get("/v1/spaces/\(spaceId)/stats", options: APIRequestOptions(query: [
            "parentId": parentId,
            "hidden": hidden ? "true" : "false"
        ]))
    }

    public static func executeBatch(spaceId: String, action: String, nodeIds: [String], targetSpaceId: String? = nil, targetParentId: String? = nil) async throws -> BatchExecuteResult {
        struct Payload: Encodable { let action: String; let nodeIds: [String]; let targetSpaceId: String?; let targetParentId: String? }
        return try await APIClient.shared.post(
            "/v1/spaces/\(spaceId)/batch/execute",
            body: Payload(action: action, nodeIds: nodeIds, targetSpaceId: targetSpaceId, targetParentId: targetParentId)
        )
    }

    public static func ancestors(spaceId: String, nodeId: String) async throws -> [DriveNode] {
        try await APIClient.shared.get("/v1/spaces/\(spaceId)/nodes/\(nodeId)/ancestors")
    }

    public static func createFolder(spaceId: String, parentId: String, name: String) async throws -> DriveNode {
        struct Payload: Encodable { let parentId: String; let name: String }
        return try await APIClient.shared.post("/v1/spaces/\(spaceId)/folders", body: Payload(parentId: parentId, name: name))
    }

    public static func renameNode(_ node: DriveNode, newName: String) async throws -> DriveNode {
        struct Payload: Encodable { let name: String; let parentId: String; let revision: Int }
        return try await APIClient.shared.patch(
            "/v1/spaces/\(node.spaceId)/nodes/\(node.id)",
            body: Payload(name: newName, parentId: node.parentId, revision: node.revision)
        )
    }

    public static func transferNode(_ node: DriveNode, targetSpaceId: String, targetParentId: String, mode: String, privacyMode: String = "PRESERVE") async throws -> DriveNode {
        struct Payload: Encodable { let targetSpaceId: String; let targetParentId: String; let mode: String; let privacyMode: String; let revision: Int }
        return try await APIClient.shared.post(
            "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/transfer",
            body: Payload(targetSpaceId: targetSpaceId, targetParentId: targetParentId, mode: mode, privacyMode: privacyMode, revision: node.revision)
        )
    }

    public static func trashNode(_ node: DriveNode) async throws {
        try await APIClient.shared.deleteVoid(
            "/v1/spaces/\(node.spaceId)/nodes/\(node.id)",
            options: APIRequestOptions(query: ["revision": String(node.revision)])
        )
    }

    public static func restoreNode(_ node: DriveNode) async throws {
        try await APIClient.shared.postVoid("/v1/spaces/\(node.spaceId)/nodes/\(node.id)/restore")
    }

    public static func purgeTrashNode(spaceId: String, nodeId: String) async throws {
        let _: Int = try await APIClient.shared.delete("/v1/spaces/\(spaceId)/trash/\(nodeId)")
    }

    public static func emptyTrash(spaceId: String) async throws {
        let _: Int = try await APIClient.shared.delete("/v1/spaces/\(spaceId)/trash")
    }

    // Flags, Favorites, Recent, Quick Access, Undo
    public static func allFavorites(page: Int = 1, pageSize: Int = 60, query: String? = nil) async throws -> NodePage {
        try await APIClient.shared.get("/v1/favorites", options: APIRequestOptions(query: [
            "page": String(page), "pageSize": String(pageSize), "query": query
        ]))
    }

    public static func setFavorite(spaceId: String, nodeId: String, enabled: Bool) async throws {
        try await APIClient.shared.putVoid("/v1/spaces/\(spaceId)/nodes/\(nodeId)/favorite", options: APIRequestOptions(query: ["enabled": enabled ? "true" : "false"]))
    }

    public static func setPin(spaceId: String, nodeId: String, enabled: Bool) async throws {
        try await APIClient.shared.putVoid("/v1/spaces/\(spaceId)/nodes/\(nodeId)/pin", options: APIRequestOptions(query: ["enabled": enabled ? "true" : "false"]))
    }

    public static func setHidden(spaceId: String, nodeId: String, enabled: Bool) async throws {
        try await APIClient.shared.putVoid("/v1/spaces/\(spaceId)/nodes/\(nodeId)/hidden", options: APIRequestOptions(query: ["enabled": enabled ? "true" : "false"]))
    }

    public static func quickAccess() async throws -> [QuickAccessItem] {
        try await APIClient.shared.get("/v1/quick-access")
    }

    public static func recentAccess() async throws -> [RecentAccessItem] {
        try await APIClient.shared.get("/v1/recent")
    }

    public static func recordAccess(spaceId: String, nodeId: String) async {
        try? await APIClient.shared.postVoid("/v1/spaces/\(spaceId)/nodes/\(nodeId)/access")
    }

    public static func issueUndo(spaceId: String, actionType: String, summary: String, nodeId: String, oldName: String? = nil, oldParentId: String? = nil) async throws -> UndoTokenReceipt {
        struct Payload: Encodable { let spaceId: String; let actionType: String; let summary: String; let nodeId: String; let oldName: String?; let oldParentId: String? }
        return try await APIClient.shared.post("/v1/undo/issue", body: Payload(spaceId: spaceId, actionType: actionType, summary: summary, nodeId: nodeId, oldName: oldName, oldParentId: oldParentId))
    }

    public static func executeUndo(tokenId: String) async throws {
        try await APIClient.shared.postVoid("/v1/undo/\(tokenId)")
    }

    // Search & Versions & Progress
    public static func search(query: String, spaceId: String? = nil, category: String? = nil, includeContent: Bool = true, page: Int = 1, pageSize: Int = 40) async throws -> SearchResponse {
        try await APIClient.shared.get("/v1/search", options: APIRequestOptions(query: [
            "query": query,
            "spaceId": spaceId,
            "category": category,
            "includeContent": includeContent ? "true" : "false",
            "page": String(page),
            "pageSize": String(pageSize)
        ]))
    }

    public static func versions(spaceId: String, nodeId: String) async throws -> [FileVersion] {
        try await APIClient.shared.get("/v1/spaces/\(spaceId)/nodes/\(nodeId)/versions")
    }

    public static func restoreVersion(spaceId: String, nodeId: String, versionId: String, revision: Int) async throws {
        try await APIClient.shared.postVoid(
            "/v1/spaces/\(spaceId)/nodes/\(nodeId)/versions/\(versionId)/restore",
            options: APIRequestOptions(query: ["revision": String(revision)])
        )
    }

    public static func replaceFile(_ node: DriveNode, fileData: Data, filename: String? = nil) async throws -> DriveNode {
        try await APIClient.shared.uploadMultipart(
            method: "POST",
            path: "/v1/spaces/\(node.spaceId)/files",
            filename: filename ?? node.name,
            mimeType: node.mimeType,
            fileData: fileData,
            extraFields: [
                "parentId": node.parentId,
                "replaceId": node.id,
                "revision": String(node.revision)
            ]
        )
    }

    public static func getProgress(spaceId: String, nodeId: String) async -> PlaybackProgress? {
        try? await APIClient.shared.get("/v1/spaces/\(spaceId)/nodes/\(nodeId)/progress")
    }

    public static func saveProgress(spaceId: String, nodeId: String, type: String, position: Double) async {
        struct Payload: Encodable { let progressType: String; let positionValue: Double }
        let _: PlaybackProgress? = try? await APIClient.shared.put(
            "/v1/spaces/\(spaceId)/nodes/\(nodeId)/progress",
            body: Payload(progressType: type, positionValue: position)
        )
    }

    // Preview & Media
    public static func downloadURL(spaceId: String, nodeId: String, versionId: String? = nil) async throws -> DownloadURLReceipt {
        try await APIClient.shared.post("/v1/spaces/\(spaceId)/nodes/\(nodeId)/preview/download-url", options: APIRequestOptions(query: ["versionId": versionId]))
    }

    public static func streamTicket(spaceId: String, nodeId: String, versionId: String? = nil, assetType: String = "ORIGINAL", quality: String = "AUTO") async throws -> StreamTicket {
        try await APIClient.shared.post(
            "/v1/spaces/\(spaceId)/nodes/\(nodeId)/preview/stream-ticket",
            options: APIRequestOptions(query: ["versionId": versionId, "assetType": assetType, "quality": quality])
        )
    }

    public static func videoProbe(spaceId: String, nodeId: String, versionId: String? = nil) async throws -> VideoProbe {
        try await APIClient.shared.get("/v1/spaces/\(spaceId)/nodes/\(nodeId)/preview/video/probe", options: APIRequestOptions(query: ["versionId": versionId]))
    }

    public static func textChunk(spaceId: String, nodeId: String, versionId: String? = nil, offset: Int = 0, limit: Int = 131_072) async throws -> TextChunk {
        try await APIClient.shared.get("/v1/spaces/\(spaceId)/nodes/\(nodeId)/text", options: APIRequestOptions(query: [
            "versionId": versionId, "offset": String(offset), "limit": String(limit)
        ]))
    }

    public static func archiveEntries(spaceId: String, nodeId: String, versionId: String? = nil) async throws -> ArchiveListing {
        try await APIClient.shared.get("/v1/spaces/\(spaceId)/nodes/\(nodeId)/preview/archive/entries", options: APIRequestOptions(query: ["versionId": versionId], timeout: 120))
    }

    public static func archiveExtract(spaceId: String, nodeId: String, entryPath: String, versionId: String? = nil) async throws -> Data {
        let (data, _) = try await APIClient.shared.downloadData(
            "/v1/spaces/\(spaceId)/nodes/\(nodeId)/preview/archive/extract",
            options: APIRequestOptions(query: ["entryPath": entryPath, "versionId": versionId], timeout: 120)
        )
        return data
    }

    public static func createZipBatch(spaceId: String, nodeIds: [String]) async throws -> BatchExecuteResult {
        struct Payload: Encodable { let nodeIds: [String] }
        return try await APIClient.shared.post("/v1/spaces/\(spaceId)/batch/zip", body: Payload(nodeIds: nodeIds))
    }

    public static func downloadZipBatch(jobId: String) async throws -> URL {
        let (temp, _) = try await APIClient.shared.downloadToFile("/v1/batch/jobs/\(jobId)/download", options: APIRequestOptions(timeout: 300))
        return temp
    }

    public static func listUploads() async throws -> [UploadSession] {
        try await APIClient.shared.get("/v1/uploads")
    }

    public static func excelSheets(spaceId: String, nodeId: String, versionId: String? = nil) async throws -> ExcelMetadata {
        try await APIClient.shared.get("/v1/spaces/\(spaceId)/nodes/\(nodeId)/preview/excel/sheets", options: APIRequestOptions(query: ["versionId": versionId], timeout: 120))
    }

    public static func excelRows(spaceId: String, nodeId: String, sheetIndex: Int = 0, rowOffset: Int = 0, rowLimit: Int = 100, versionId: String? = nil) async throws -> ExcelRowsPage {
        try await APIClient.shared.get("/v1/spaces/\(spaceId)/nodes/\(nodeId)/preview/excel/rows", options: APIRequestOptions(query: [
            "versionId": versionId, "sheetIndex": String(sheetIndex), "rowOffset": String(rowOffset), "rowLimit": String(rowLimit)
        ], timeout: 120))
    }

    public static func mediaTimeline(spaceId: String? = nil, mediaType: String = "ALL", sortBy: String = "TAKEN", page: Int = 1, pageSize: Int = 60) async throws -> MediaTimelineResponse {
        try await APIClient.shared.get("/v1/media/timeline", options: APIRequestOptions(query: [
            "spaceId": spaceId, "mediaType": mediaType, "sortBy": sortBy, "page": String(page), "pageSize": String(pageSize)
        ]))
    }

    // Upload Sessions
    public static func createUploadSession(
        spaceId: String,
        parentId: String,
        name: String,
        size: Int64,
        mimeType: String,
        expectedSha256: String? = nil,
        backupConflict: String? = nil, requestId: String? = nil, backupProtocol: String? = nil
    ) async throws -> UploadSession {
        struct Payload: Encodable { let spaceId: String; let parentId: String; let name: String; let size: Int64; let mimeType: String; let expectedSha256: String? }
        return try await APIClient.shared.post(
            "/v1/uploads",
            body: Payload(spaceId: spaceId, parentId: parentId, name: name, size: size, mimeType: mimeType, expectedSha256: expectedSha256),
            options: APIRequestOptions(query: ["backupConflict": backupConflict, "requestId": requestId, "backupProtocol": backupProtocol], privateSpaceId: spaceId)
        )
    }

    public static func directUploadInfo(uploadId: String) async throws -> DirectUploadInfo {
        try await APIClient.shared.post("/v1/uploads/\(uploadId)/direct")
    }

    public static func presignedPartURL(uploadId: String, partIndex: Int) async throws -> PresignedPartURL {
        try await APIClient.shared.get("/v1/uploads/\(uploadId)/direct/parts/\(partIndex)")
    }

    public static func fallbackUpload(uploadId: String) async throws -> UploadSession {
        try await APIClient.shared.post("/v1/uploads/\(uploadId)/fallback")
    }

    public static func uploadChunk(uploadId: String, index: Int, data: Data, filename: String) async throws {
        let _: EmptyData = try await APIClient.shared.uploadMultipart(
            method: "PUT",
            path: "/v1/uploads/\(uploadId)/chunks/\(index)",
            filename: filename,
            fileData: data,
            options: APIRequestOptions(timeout: 300)
        )
    }

    public static func finalizeUpload(uploadId: String, expectedSha256: String? = nil, backupConflict: String? = nil) async throws -> UploadSession {
        try await APIClient.shared.post("/v1/uploads/\(uploadId)/finalize", options: APIRequestOptions(query: [
            "expectedSha256": expectedSha256, "backupConflict": backupConflict
        ]))
    }

    public static func getUploadSession(uploadId: String) async throws -> UploadSession {
        try await APIClient.shared.get("/v1/uploads/\(uploadId)")
    }

    public static func cancelUploadSession(uploadId: String) async throws {
        try await APIClient.shared.deleteVoid("/v1/uploads/\(uploadId)")
    }

    // Live Photo Pairing & Parts
    public static func pairLivePhoto(spaceId: String, nodeId: String, versionId: String, videoNodeId: String, posterNodeId: String?, backupTicket: String? = nil) async throws {
        struct Payload: Encodable { let versionId: String; let videoNodeId: String; let posterNodeId: String? }
        let _: EmptyData = try await APIClient.shared.post(
            "/v1/spaces/\(spaceId)/nodes/\(nodeId)/live-photo",
            body: Payload(versionId: versionId, videoNodeId: videoNodeId, posterNodeId: posterNodeId),
            options: APIRequestOptions(query: ["backupTicket": backupTicket])
        )
    }

    public static func downloadLivePhotoPart(spaceId: String, nodeId: String, kind: String, versionId: String? = nil) async throws -> URL {
        let (tempURL, _) = try await APIClient.shared.downloadToFile(
            "/v1/spaces/\(spaceId)/nodes/\(nodeId)/live-photo/parts/\(kind)",
            options: APIRequestOptions(query: ["versionId": versionId], timeout: 300)
        )
        return tempURL
    }

    // Private Vault
    public static func vaultPasswordStatus() async throws -> VaultPasswordStatus {
        try await APIClient.shared.get("/v1/me/private/password/status")
    }

    public static func setupVaultPassword(_ password: String) async throws -> VaultPasswordStatus {
        struct Payload: Encodable { let password: String }
        return try await APIClient.shared.post("/v1/me/private/password/setup", body: Payload(password: password))
    }

    public static func changeVaultPassword(currentPassword: String, newPassword: String) async throws -> VaultPasswordStatus {
        struct Payload: Encodable { let currentPassword: String; let newPassword: String }
        return try await APIClient.shared.put("/v1/me/private/password", body: Payload(currentPassword: currentPassword, newPassword: newPassword))
    }

    public static func resetVaultPassword(loginPassword: String, newPassword: String) async throws -> VaultPasswordStatus {
        struct Payload: Encodable { let loginPassword: String; let newPassword: String }
        return try await APIClient.shared.post("/v1/me/private/password/reset", body: Payload(loginPassword: loginPassword, newPassword: newPassword))
    }

    public static func revokeVaultBiometric() async throws {
        struct Payload: Encodable { let deviceId: String }
        try await APIClient.shared.postVoid("/v1/me/private/biometric/revoke", body: Payload(deviceId: KeychainStore.shared.getOrCreateDeviceId()))
        KeychainStore.shared.remove(.vaultBiometricCredential)
    }

    public static func unlockVault(password: String, idleMinutes: Int) async throws -> UnlockPrivateResult {
        struct Payload: Encodable { let password: String; let idleMinutes: Int }
        let res: UnlockPrivateResult = try await APIClient.shared.post("/v1/me/private/unlock", body: Payload(password: password, idleMinutes: idleMinutes))
        await TokenCoordinator.shared.setVaultToken(res.privateToken, idleMinutes: res.idleMinutes)
        return res
    }

    public static func enrollVaultBiometric(password: String, idleMinutes: Int) async throws -> UnlockPrivateResult {
        struct Payload: Encodable { let password: String; let deviceId: String; let idleMinutes: Int }
        let deviceId = KeychainStore.shared.getOrCreateDeviceId()
        let res: VaultBiometricEnrollResult = try await APIClient.shared.post(
            "/v1/me/private/biometric/enroll",
            body: Payload(password: password, deviceId: deviceId, idleMinutes: idleMinutes)
        )
        try KeychainStore.shared.set(res.credential, for: .vaultBiometricCredential, requireBiometry: true)
        await TokenCoordinator.shared.setVaultToken(res.session.privateToken, idleMinutes: res.session.idleMinutes)
        return res.session
    }

    public static func unlockVaultBiometric(idleMinutes: Int) async throws -> UnlockPrivateResult {
        guard let credential = KeychainStore.shared.string(for: .vaultBiometricCredential) else {
            throw CloudlaneError.biometricUnavailable("尚未开启面容解锁，请先输入私密密码")
        }
        try await BiometricAuth.evaluate(reason: "验证身份以解锁私密空间", allowPasscodeFallback: false)
        struct Payload: Encodable { let credential: String; let deviceId: String; let idleMinutes: Int }
        let res: UnlockPrivateResult = try await APIClient.shared.post(
            "/v1/me/private/biometric/unlock",
            body: Payload(credential: credential, deviceId: KeychainStore.shared.getOrCreateDeviceId(), idleMinutes: idleMinutes)
        )
        await TokenCoordinator.shared.setVaultToken(res.privateToken, idleMinutes: res.idleMinutes)
        return res
    }

    public static func lockVault() async {
        try? await APIClient.shared.postVoid("/v1/me/private/lock")
        await TokenCoordinator.shared.clearPrivateTokens()
    }

    public static func setSpacePrivate(_ spaceId: String, enabled: Bool) async throws {
        try await APIClient.shared.putVoid("/v1/me/private/spaces/\(spaceId)",
            options: APIRequestOptions(query: ["enabled": enabled ? "true" : "false"]))
    }

    public static func privateOverview() async throws -> PrivateOverview {
        try await APIClient.shared.get("/v1/me/private/overview")
    }
}

// MARK: - Share & Inbox API

public enum ShareAPI {
    public static func sharedWithMe() async throws -> [ResourceShareItem] {
        try await APIClient.shared.get("/v1/shares/with-me")
    }

    public static func sharedByMe() async throws -> [ResourceShareItem] {
        try await APIClient.shared.get("/v1/shares/by-me")
    }

    public static func receivedInvitations() async throws -> [InvitationItem] {
        try await APIClient.shared.get("/v1/shares/invitations")
    }

    public static func acceptInvitation(id: String) async throws {
        try await APIClient.shared.postVoid("/v1/shares/invitations/\(id)/accept")
    }

    public static func rejectInvitation(id: String) async throws {
        try await APIClient.shared.postVoid("/v1/shares/invitations/\(id)/reject")
    }

    public static func createShareLink(spaceId: String, nodeId: String, password: String?, expireDays: Int?, allowDownload: Bool = true) async throws -> CreatedShareLink {
        struct Payload: Encodable { let password: String?; let expireDays: Int?; let allowDownload: Bool }
        return try await APIClient.shared.post(
            "/v1/spaces/\(spaceId)/nodes/\(nodeId)/share-links",
            body: Payload(password: password?.isEmpty == true ? nil : password, expireDays: expireDays, allowDownload: allowDownload)
        )
    }

    public static func myShareLinks() async throws -> [ShareLinkItem] {
        try await APIClient.shared.get("/v1/share-links")
    }

    public static func disableShareLink(id: String) async throws {
        try await APIClient.shared.postVoid("/v1/share-links/\(id)/disable")
    }

    public static func recoverShareLink(id: String) async throws -> CreatedShareLink {
        try await APIClient.shared.get("/v1/share-links/\(id)/recover")
    }

    public static func revokeResourceShare(id: String) async throws {
        try await APIClient.shared.deleteVoid("/v1/shares/resources/\(id)")
    }

    public static func shareFolder(spaceId: String, nodeId: String, target: String, permission: String) async throws -> String {
        struct Payload: Encodable { let target: String; let permission: String }
        return try await APIClient.shared.post("/v1/spaces/\(spaceId)/nodes/\(nodeId)/shares", body: Payload(target: target, permission: permission))
    }

    public static func publicShareMeta(token: String, password: String? = nil) async throws -> PublicShareMeta {
        let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? token
        return try await APIClient.shared.get(
            "/v1/public/shares/\(encoded)",
            options: APIRequestOptions(query: ["password": password], skipAuth: true, skipRefresh: true)
        )
    }

    public static func verifyPublicShare(token: String, password: String) async throws -> Bool {
        struct Payload: Encodable { let password: String }
        let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? token
        return try await APIClient.shared.post(
            "/v1/public/shares/\(encoded)/verify",
            body: Payload(password: password),
            options: APIRequestOptions(skipAuth: true, skipRefresh: true)
        )
    }

    public static func savePublicShare(token: String, targetSpaceId: String, targetParentId: String, nodeId: String? = nil, password: String? = nil) async throws {
        struct Payload: Encodable { let targetSpaceId: String; let targetParentId: String; let nodeId: String?; let password: String? }
        let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? token
        var opts = APIRequestOptions()
        if let password, !password.isEmpty { opts.headers["X-Share-Password"] = password }
        let _: EmptyData = try await APIClient.shared.post(
            "/v1/public/shares/\(encoded)/save",
            body: Payload(targetSpaceId: targetSpaceId, targetParentId: targetParentId, nodeId: nodeId, password: password),
            options: opts
        )
    }

    public static func inboxMessages() async throws -> InboxResponse {
        try await APIClient.shared.get("/v1/messages")
    }

    public static func markMessageRead(id: String) async throws {
        try await APIClient.shared.putVoid("/v1/messages/\(id)/read")
    }

    public static func markAllMessagesRead() async throws {
        try await APIClient.shared.postVoid("/v1/messages/read-all")
    }
}
