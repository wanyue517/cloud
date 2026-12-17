import Foundation

/// 后端统一返回体 `R<T>`
public struct APIEnvelope<T: Decodable>: Decodable {
    public let code: Int
    public let msg: String?
    public let data: T?
    public let traceId: String?
}

/// 空响应占位（用于 `R<Void>` / `data: null`）
public struct EmptyData: Decodable, Sendable {
    public init() {}
}

/// 兼容后端 Long/String 序列化差异的 ID 解码扩展
public extension KeyedDecodingContainer {
    func decodeStringID(forKey key: Key) throws -> String {
        if let s = try? decode(String.self, forKey: key) { return s }
        if let n = try? decode(Int64.self, forKey: key) { return String(n) }
        if let n = try? decode(Int.self, forKey: key) { return String(n) }
        throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Expected String or Integer ID")
    }

    func decodeStringIDIfPresent(forKey key: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s }
        if let n = try? decodeIfPresent(Int64.self, forKey: key) { return String(n) }
        if let n = try? decodeIfPresent(Int.self, forKey: key) { return String(n) }
        return nil
    }
}

// MARK: - Auth & Account Models

public struct EmailLoginResponse: Codable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresIn: Int?
    public let tokenType: String?
}

public struct RefreshTokenResponse: Codable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
}

public struct UserProfile: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let displayName: String
    public let avatarUrl: String?
    public let admin: Bool
    public let usedBytes: Int64
    public let quotaBytes: Int64

    enum CodingKeys: String, CodingKey {
        case id, displayName, avatarUrl, admin, usedBytes, quotaBytes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        displayName = (try? c.decode(String.self, forKey: .displayName)) ?? ""
        avatarUrl = try? c.decodeIfPresent(String.self, forKey: .avatarUrl)
        admin = (try? c.decode(Bool.self, forKey: .admin)) ?? false
        usedBytes = (try? c.decode(Int64.self, forKey: .usedBytes)) ?? 0
        quotaBytes = (try? c.decode(Int64.self, forKey: .quotaBytes)) ?? 0
    }
}

public struct DeviceSessionItem: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let deviceName: String
    public let clientType: String
    public let ipAddress: String
    public let createdAt: String
    public let lastUsedAt: String
    public let expiresAt: String
    public let current: Bool

    enum CodingKeys: String, CodingKey {
        case id, deviceName, clientType, ipAddress, createdAt, lastUsedAt, expiresAt, current
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        deviceName = (try? c.decode(String.self, forKey: .deviceName)) ?? "未知设备"
        clientType = (try? c.decode(String.self, forKey: .clientType)) ?? "IOS"
        ipAddress = (try? c.decode(String.self, forKey: .ipAddress)) ?? ""
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
        lastUsedAt = (try? c.decode(String.self, forKey: .lastUsedAt)) ?? ""
        expiresAt = (try? c.decode(String.self, forKey: .expiresAt)) ?? ""
        current = (try? c.decode(Bool.self, forKey: .current)) ?? false
    }
}

public struct UserPreferences: Codable, Sendable, Hashable {
    public var theme: String
    public var density: String
    public var fileView: String
    public var fileSort: String
    public var defaultSpaceId: String

    enum CodingKeys: String, CodingKey {
        case theme, density, fileView, fileSort, defaultSpaceId
    }

    public init(theme: String = "system", density: String = "default", fileView: String = "list", fileSort: String = "updatedAt", defaultSpaceId: String = "") {
        self.theme = theme
        self.density = density
        self.fileView = fileView
        self.fileSort = fileSort
        self.defaultSpaceId = defaultSpaceId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        theme = (try? c.decode(String.self, forKey: .theme)) ?? "system"
        density = (try? c.decode(String.self, forKey: .density)) ?? "default"
        fileView = (try? c.decode(String.self, forKey: .fileView)) ?? "list"
        fileSort = (try? c.decode(String.self, forKey: .fileSort)) ?? "updatedAt"
        defaultSpaceId = c.decodeStringIDIfPresent(forKey: .defaultSpaceId) ?? ""
    }
}

public struct UserVersionPolicy: Codable, Sendable {
    public let maxVersions: Int
    public let systemMaxVersions: Int
}

// MARK: - Space & Drive Node Models

public enum SpaceKind: String, Codable, Sendable, Hashable {
    case personal = "PERSONAL"
    case shared = "SHARED"
    case `private` = "PRIVATE"
}

private enum LegacySpaceKeys: String, CodingKey { case role }

public struct Space: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let kind: SpaceKind
    public let description: String?
    public let color: String?
    public let icon: String?
    public let sortOrder: Int?
    public let privateEnabled: Bool?
    public let myRole: String?

    enum CodingKeys: String, CodingKey {
        case id, name, kind, description, color, icon, sortOrder, privateEnabled, myRole
    }

    public init(
        id: String,
        name: String,
        kind: SpaceKind = .personal,
        description: String? = nil,
        color: String? = nil,
        icon: String? = nil,
        sortOrder: Int? = nil,
        privateEnabled: Bool? = nil,
        myRole: String? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.description = description
        self.color = color
        self.icon = icon
        self.sortOrder = sortOrder
        self.privateEnabled = privateEnabled
        self.myRole = myRole
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        name = (try? c.decode(String.self, forKey: .name)) ?? "未命名空间"
        let kindStr = (try? c.decode(String.self, forKey: .kind)) ?? "PERSONAL"
        kind = SpaceKind(rawValue: kindStr) ?? .personal
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        color = try? c.decodeIfPresent(String.self, forKey: .color)
        icon = try? c.decodeIfPresent(String.self, forKey: .icon)
        sortOrder = try? c.decodeIfPresent(Int.self, forKey: .sortOrder)
        privateEnabled = try? c.decodeIfPresent(Bool.self, forKey: .privateEnabled)
        let legacy = try decoder.container(keyedBy: LegacySpaceKeys.self)
        myRole = (try? c.decode(String.self, forKey: .myRole)) ?? (try? legacy.decode(String.self, forKey: .role))
    }

    public var isPrivate: Bool {
        kind == .private || (privateEnabled ?? false)
    }
}

public enum NodeType: String, Codable, Sendable, Hashable {
    case file = "FILE"
    case folder = "FOLDER"
}

public struct DriveNode: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let spaceId: String
    public let parentId: String
    public let name: String
    public let nodeType: NodeType
    public let size: Int64
    public let mimeType: String
    public let revision: Int
    public let currentVersionId: String?
    public let updatedAt: String
    public let createdAt: String?
    public let favorite: Bool
    public let pinned: Bool
    public let hidden: Bool
    public let trashed: Bool
    public let hasContent: Bool?
    public let livePhoto: Bool
    public let spaceName: String?

    enum CodingKeys: String, CodingKey {
        case id, spaceId, parentId, name, nodeType, size, mimeType, revision
        case currentVersionId, updatedAt, createdAt, favorite, pinned, hidden, trashed
        case hasContent, livePhoto, spaceName
    }

    public init(
        id: String,
        spaceId: String,
        parentId: String = "0",
        name: String,
        nodeType: NodeType,
        size: Int64 = 0,
        mimeType: String = "application/octet-stream",
        revision: Int = 1,
        currentVersionId: String? = nil,
        updatedAt: String = "",
        createdAt: String? = nil,
        favorite: Bool = false,
        pinned: Bool = false,
        hidden: Bool = false,
        trashed: Bool = false,
        hasContent: Bool? = nil,
        livePhoto: Bool = false,
        spaceName: String? = nil
    ) {
        self.id = id
        self.spaceId = spaceId
        self.parentId = parentId
        self.name = name
        self.nodeType = nodeType
        self.size = size
        self.mimeType = mimeType
        self.revision = revision
        self.currentVersionId = currentVersionId
        self.updatedAt = updatedAt
        self.createdAt = createdAt
        self.favorite = favorite
        self.pinned = pinned
        self.hidden = hidden
        self.trashed = trashed
        self.hasContent = hasContent
        self.livePhoto = livePhoto
        self.spaceName = spaceName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        spaceId = c.decodeStringIDIfPresent(forKey: .spaceId) ?? "0"
        parentId = c.decodeStringIDIfPresent(forKey: .parentId) ?? "0"
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        let typeStr = (try? c.decode(String.self, forKey: .nodeType)) ?? "FILE"
        nodeType = NodeType(rawValue: typeStr) ?? .file
        size = (try? c.decode(Int64.self, forKey: .size)) ?? 0
        mimeType = (try? c.decode(String.self, forKey: .mimeType)) ?? "application/octet-stream"
        revision = (try? c.decode(Int.self, forKey: .revision)) ?? 1
        currentVersionId = c.decodeStringIDIfPresent(forKey: .currentVersionId)
        updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? ""
        createdAt = try? c.decodeIfPresent(String.self, forKey: .createdAt)
        favorite = (try? c.decode(Bool.self, forKey: .favorite)) ?? false
        pinned = (try? c.decode(Bool.self, forKey: .pinned)) ?? false
        hidden = (try? c.decode(Bool.self, forKey: .hidden)) ?? false
        trashed = (try? c.decode(Bool.self, forKey: .trashed)) ?? false
        hasContent = try? c.decodeIfPresent(Bool.self, forKey: .hasContent)
        livePhoto = (try? c.decode(Bool.self, forKey: .livePhoto)) ?? false
        spaceName = try? c.decodeIfPresent(String.self, forKey: .spaceName)
    }

    public var isFolder: Bool { nodeType == .folder }

    public var fileExtension: String {
        (name as NSString).pathExtension.lowercased()
    }
}

public struct NodePage: Decodable, Sendable {
    public let items: [DriveNode]
    public let total: Int
    public let page: Int
    public let pageSize: Int

    public var hasMore: Bool {
        page * pageSize < total
    }

    enum CodingKeys: String, CodingKey {
        case items, total, page, pageSize
    }

    public init(items: [DriveNode] = [], total: Int = 0, page: Int = 1, pageSize: Int = 50) {
        self.items = items
        self.total = total
        self.page = page
        self.pageSize = pageSize
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decode([DriveNode].self, forKey: .items)) ?? []
        total = (try? c.decode(Int.self, forKey: .total)) ?? items.count
        page = (try? c.decode(Int.self, forKey: .page)) ?? 1
        pageSize = (try? c.decode(Int.self, forKey: .pageSize)) ?? 50
    }
}

public struct DirectoryStats: Decodable, Sendable {
    public let folders: Int
    public let files: Int
    public let categories: [String: Int]
}

public struct FileVersion: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let versionNo: Int
    public let size: Int64
    public let sha256: String?
    public let createdAt: String
    public let current: Bool?

    enum CodingKeys: String, CodingKey {
        case id, versionNo, size, sha256, createdAt, current
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        versionNo = (try? c.decode(Int.self, forKey: .versionNo)) ?? 1
        size = (try? c.decode(Int64.self, forKey: .size)) ?? 0
        sha256 = try? c.decodeIfPresent(String.self, forKey: .sha256)
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
        current = try? c.decodeIfPresent(Bool.self, forKey: .current)
    }
}

public struct SearchHit: Decodable, Sendable, Identifiable, Hashable {
    public let id: String
    public let spaceId: String
    public let spaceName: String
    public let parentId: String
    public let name: String
    public let nodeType: NodeType
    public let category: String
    public let size: Int64
    public let mimeType: String
    public let updatedAt: String
    public let matchSource: String
    public let snippet: String
    public let livePhoto: Bool

    enum CodingKeys: String, CodingKey {
        case id, spaceId, spaceName, parentId, name, nodeType, category, size, mimeType, updatedAt, matchSource, snippet, livePhoto
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        spaceId = c.decodeStringIDIfPresent(forKey: .spaceId) ?? "0"
        spaceName = (try? c.decode(String.self, forKey: .spaceName)) ?? ""
        parentId = c.decodeStringIDIfPresent(forKey: .parentId) ?? "0"
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        let t = (try? c.decode(String.self, forKey: .nodeType)) ?? "FILE"
        nodeType = NodeType(rawValue: t) ?? .file
        category = (try? c.decode(String.self, forKey: .category)) ?? ""
        size = (try? c.decode(Int64.self, forKey: .size)) ?? 0
        mimeType = (try? c.decode(String.self, forKey: .mimeType)) ?? "application/octet-stream"
        updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? ""
        matchSource = (try? c.decode(String.self, forKey: .matchSource)) ?? "NAME"
        snippet = (try? c.decode(String.self, forKey: .snippet)) ?? ""
        livePhoto = (try? c.decode(Bool.self, forKey: .livePhoto)) ?? false
    }

    public func toDriveNode() -> DriveNode {
        DriveNode(
            id: id,
            spaceId: spaceId,
            parentId: parentId,
            name: name,
            nodeType: nodeType,
            size: size,
            mimeType: mimeType,
            updatedAt: updatedAt,
            livePhoto: livePhoto,
            spaceName: spaceName
        )
    }
}

public struct SearchResponse: Decodable, Sendable {
    public let items: [SearchHit]
    public let total: Int
    public let page: Int
    public let pageSize: Int
    public let hasMore: Bool
}

public struct QuickAccessItem: Decodable, Sendable, Identifiable, Hashable {
    public let id: String
    public let spaceId: String
    public let spaceName: String
    public let nodeId: String
    public let name: String
    public let nodeType: NodeType
    public let size: Int64
    public let updatedAt: String
    public let parentId: String?
    public let currentVersionId: String?
    public let revision: Int?
    public let mimeType: String?

    enum CodingKeys: String, CodingKey {
        case id, spaceId, spaceName, nodeId, name, nodeType, size, updatedAt, parentId, currentVersionId, revision, mimeType
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        spaceId = c.decodeStringIDIfPresent(forKey: .spaceId) ?? "0"
        spaceName = (try? c.decode(String.self, forKey: .spaceName)) ?? ""
        nodeId = c.decodeStringIDIfPresent(forKey: .nodeId) ?? id
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        let t = (try? c.decode(String.self, forKey: .nodeType)) ?? "FILE"
        nodeType = NodeType(rawValue: t) ?? .file
        size = (try? c.decode(Int64.self, forKey: .size)) ?? 0
        updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? ""
        parentId = c.decodeStringIDIfPresent(forKey: .parentId)
        currentVersionId = c.decodeStringIDIfPresent(forKey: .currentVersionId)
        revision = try? c.decodeIfPresent(Int.self, forKey: .revision)
        mimeType = try? c.decodeIfPresent(String.self, forKey: .mimeType)
    }

    public func toDriveNode() -> DriveNode {
        DriveNode(
            id: nodeId,
            spaceId: spaceId,
            parentId: parentId ?? "0",
            name: name,
            nodeType: nodeType,
            size: size,
            mimeType: mimeType ?? "application/octet-stream",
            revision: revision ?? 1,
            currentVersionId: currentVersionId,
            updatedAt: updatedAt,
            spaceName: spaceName
        )
    }
}

public struct RecentAccessItem: Decodable, Sendable, Identifiable, Hashable {
    public let id: String
    public let spaceId: String
    public let spaceName: String
    public let parentId: String
    public let name: String
    public let nodeType: NodeType
    public let size: Int64
    public let mimeType: String
    public let accessedAt: String

    enum CodingKeys: String, CodingKey {
        case id, spaceId, spaceName, parentId, name, nodeType, size, mimeType, accessedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        spaceId = c.decodeStringIDIfPresent(forKey: .spaceId) ?? "0"
        spaceName = (try? c.decode(String.self, forKey: .spaceName)) ?? ""
        parentId = c.decodeStringIDIfPresent(forKey: .parentId) ?? "0"
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        let t = (try? c.decode(String.self, forKey: .nodeType)) ?? "FILE"
        nodeType = NodeType(rawValue: t) ?? .file
        size = (try? c.decode(Int64.self, forKey: .size)) ?? 0
        mimeType = (try? c.decode(String.self, forKey: .mimeType)) ?? "application/octet-stream"
        accessedAt = (try? c.decode(String.self, forKey: .accessedAt)) ?? ""
    }

    public func toDriveNode() -> DriveNode {
        DriveNode(
            id: id,
            spaceId: spaceId,
            parentId: parentId,
            name: name,
            nodeType: nodeType,
            size: size,
            mimeType: mimeType,
            updatedAt: accessedAt,
            spaceName: spaceName
        )
    }
}

// MARK: - Upload, Preview, Media & Vault Models

public struct UploadSession: Decodable, Sendable, Identifiable {
    public let id: String
    public let backupOutcome: String?
    public let uploadMode: String?
    public let spaceId: String
    public let parentId: String?
    public let name: String
    public let size: Int64?
    public let sizeBytes: Int64?
    public let chunkSize: Int
    public let chunkCount: Int
    public let received: [Int]?
    public let receivedCount: Int?
    public let status: String
    public let fileId: String?
    public let errorMessage: String?
    public let completionError: String?

    enum CodingKeys: String, CodingKey {
        case id, backupOutcome, uploadMode, spaceId, parentId, name, size, sizeBytes, chunkSize, chunkCount
        case received, receivedCount, status, fileId, errorMessage, completionError
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        backupOutcome = try? c.decodeIfPresent(String.self, forKey: .backupOutcome)
        uploadMode = try? c.decodeIfPresent(String.self, forKey: .uploadMode)
        spaceId = c.decodeStringIDIfPresent(forKey: .spaceId) ?? "0"
        parentId = c.decodeStringIDIfPresent(forKey: .parentId)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        size = try? c.decodeIfPresent(Int64.self, forKey: .size)
        sizeBytes = try? c.decodeIfPresent(Int64.self, forKey: .sizeBytes)
        chunkSize = (try? c.decode(Int.self, forKey: .chunkSize)) ?? (5 * 1024 * 1024)
        chunkCount = (try? c.decode(Int.self, forKey: .chunkCount)) ?? 1
        received = try? c.decodeIfPresent([Int].self, forKey: .received)
        receivedCount = try? c.decodeIfPresent(Int.self, forKey: .receivedCount)
        status = (try? c.decode(String.self, forKey: .status)) ?? "INIT"
        fileId = c.decodeStringIDIfPresent(forKey: .fileId)
        errorMessage = try? c.decodeIfPresent(String.self, forKey: .errorMessage)
        completionError = try? c.decodeIfPresent(String.self, forKey: .completionError)
    }
}

public struct DirectUploadInfo: Decodable, Sendable {
    public let received: [Int]?
    public let concurrency: Int?
    public let fallbackAllowed: Bool?
}

public struct PresignedPartURL: Decodable, Sendable {
    public let uploadUrl: String
    public let headers: [String: String]?
    public let method: String?

    enum CodingKeys: String, CodingKey { case uploadUrl, url, headers, method }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uploadUrl = (try? c.decode(String.self, forKey: .uploadUrl))
            ?? (try? c.decode(String.self, forKey: .url))
            ?? ""
        headers = try? c.decodeIfPresent([String: String].self, forKey: .headers)
        method = try? c.decodeIfPresent(String.self, forKey: .method)
    }
}

public struct DownloadURLReceipt: Decodable, Sendable {
    public let mode: String
    public let url: String
    public let filename: String
    public let size: Int64
    public let expiresInSeconds: Int
}

public struct StreamTicket: Decodable, Sendable {
    public let assetType: String?
    public let ticket: String?
    public let streamUrl: String
    public let expiresInSeconds: Int?
    public let mode: String?
    public let proxyFallbackAllowed: Bool?
}

public struct VideoProbe: Decodable, Sendable {
    public let container: String?
    public let videoCodec: String?
    public let audioCodec: String?
    public let durationSeconds: Double?
    public let width: Int?
    public let height: Int?
    public let bitrate: Int64?
    public let strategy: String
    public let status: String?
    public let reason: String?
}

public struct PreviewAsset: Decodable, Sendable {
    public let id: String?
    public let assetType: String?
    public let status: String
    public let mimeType: String?
    public let sizeBytes: Int64?
    public let errorMessage: String?
}

public struct TextChunk: Decodable, Sendable {
    public let content: String
    public let offset: Int
    public let bytesRead: Int
    public let totalBytes: Int
    public let hasMore: Bool
    public let binaryDetected: Bool
}

public struct ArchiveEntry: Decodable, Sendable, Identifiable, Hashable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let directory: Bool
    public let size: Int64
    public let compressedSize: Int64
    public let modifiedAt: String?
}

public struct ArchiveListing: Decodable, Sendable {
    public let format: String
    public let totalEntries: Int
    public let truncated: Bool
    public let entries: [ArchiveEntry]
}

public struct ExcelSheetInfo: Decodable, Sendable, Identifiable, Hashable {
    public var id: Int { index }
    public let index: Int
    public let name: String
    public let rowCount: Int
    public let colCount: Int
}

public struct ExcelMetadata: Decodable, Sendable {
    public let sheets: [ExcelSheetInfo]
}

public struct ExcelRowsPage: Decodable, Sendable {
    public let sheetIndex: Int
    public let sheetName: String
    public let rowOffset: Int
    public let rowLimit: Int
    public let totalRows: Int
    public let colCount: Int
    public let hasMore: Bool
    public let rows: [[String]]
}

public struct PlaybackProgress: Decodable, Sendable {
    public let nodeId: String
    public let progressType: String
    public let positionValue: Double
    public let updatedAt: String?

    enum CodingKeys: String, CodingKey { case nodeId, progressType, positionValue, updatedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nodeId = c.decodeStringIDIfPresent(forKey: .nodeId) ?? ""
        progressType = (try? c.decode(String.self, forKey: .progressType)) ?? "VIDEO"
        positionValue = (try? c.decode(Double.self, forKey: .positionValue)) ?? 0
        updatedAt = try? c.decodeIfPresent(String.self, forKey: .updatedAt)
    }
}

public struct MediaTimelineItem: Decodable, Sendable, Identifiable, Hashable {
    public let id: String
    public let spaceId: String
    public let spaceName: String
    public let parentId: String
    public let name: String
    public let size: Int64
    public let mimeType: String
    public let mediaType: String
    public let takenAt: String
    public let dateGroup: String
    public let width: Int?
    public let height: Int?
    public let durationSeconds: Double?
    public let currentVersionId: String?
    public let revision: Int
    public let livePhoto: Bool

    enum CodingKeys: String, CodingKey {
        case id, spaceId, spaceName, parentId, name, size, mimeType, mediaType
        case takenAt, dateGroup, width, height, durationSeconds, currentVersionId, revision, livePhoto
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        spaceId = c.decodeStringIDIfPresent(forKey: .spaceId) ?? "0"
        spaceName = (try? c.decode(String.self, forKey: .spaceName)) ?? ""
        parentId = c.decodeStringIDIfPresent(forKey: .parentId) ?? "0"
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        size = (try? c.decode(Int64.self, forKey: .size)) ?? 0
        mimeType = (try? c.decode(String.self, forKey: .mimeType)) ?? "image/jpeg"
        mediaType = (try? c.decode(String.self, forKey: .mediaType)) ?? "IMAGE"
        takenAt = (try? c.decode(String.self, forKey: .takenAt)) ?? ""
        dateGroup = (try? c.decode(String.self, forKey: .dateGroup)) ?? ""
        width = try? c.decodeIfPresent(Int.self, forKey: .width)
        height = try? c.decodeIfPresent(Int.self, forKey: .height)
        durationSeconds = try? c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        currentVersionId = c.decodeStringIDIfPresent(forKey: .currentVersionId)
        revision = (try? c.decode(Int.self, forKey: .revision)) ?? 1
        livePhoto = (try? c.decode(Bool.self, forKey: .livePhoto)) ?? false
    }

    public func toDriveNode() -> DriveNode {
        DriveNode(
            id: id,
            spaceId: spaceId,
            parentId: parentId,
            name: name,
            nodeType: .file,
            size: size,
            mimeType: mimeType,
            revision: revision,
            currentVersionId: currentVersionId,
            updatedAt: takenAt,
            livePhoto: livePhoto,
            spaceName: spaceName
        )
    }
}

public struct MediaTimelineResponse: Decodable, Sendable {
    public let items: [MediaTimelineItem]
    public let total: Int
    public let page: Int
    public let pageSize: Int
    public let hasMore: Bool
}

public struct UndoTokenReceipt: Decodable, Sendable {
    public let tokenId: String
    public let actionType: String
    public let summary: String
    public let expiresAt: String?
}

public struct BatchExecuteResult: Decodable, Sendable {
    public let id: String
    public let jobType: String
    public let status: String
    public let totalCount: Int
    public let successCount: Int
    public let failedCount: Int
    public let errorMessage: String?

    enum CodingKeys: String, CodingKey {
        case id, jobType, status, totalCount, successCount, failedCount, errorMessage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeStringIDIfPresent(forKey: .id) ?? ""
        jobType = (try? c.decode(String.self, forKey: .jobType)) ?? ""
        status = (try? c.decode(String.self, forKey: .status)) ?? ""
        totalCount = (try? c.decode(Int.self, forKey: .totalCount)) ?? 0
        successCount = (try? c.decode(Int.self, forKey: .successCount)) ?? 0
        failedCount = (try? c.decode(Int.self, forKey: .failedCount)) ?? 0
        errorMessage = try? c.decodeIfPresent(String.self, forKey: .errorMessage)
    }
}

// MARK: - Vault & Share & Inbox Models

public struct UnlockPrivateResult: Decodable, Sendable {
    public let privateToken: String
    public let expiresAt: String?
    public let idleMinutes: Int
}

public struct VaultBiometricEnrollResult: Decodable, Sendable {
    public let session: UnlockPrivateResult
    public let credential: String
}

public struct VaultPasswordStatus: Decodable, Sendable {
    public let configured: Bool
    public let failedAttempts: Int
    public let maxAttempts: Int
    public let locked: Bool
    public let lockedUntil: String?
}

public struct PrivateOverview: Decodable, Sendable {
    public let spaces: [Space]
    public let items: [DriveNode]

    /// 概览还包括可设置保护的普通空间，仅展示已启用的条目。旧接口只有 kind。
    public var protectedSpaces: [Space] {
        spaces.filter { $0.privateEnabled ?? ($0.kind == .private) }
    }
}

public struct ResourceShareItem: Decodable, Sendable, Identifiable, Hashable {
    public let id: String
    public let spaceId: String
    public let spaceName: String
    public let nodeId: String
    public let nodeName: String
    public let nodeType: String
    public let ownerName: String
    public let targetName: String
    public let permission: String
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, spaceId, spaceName, nodeId, nodeName, nodeType, ownerName, targetName, permission, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        spaceId = c.decodeStringIDIfPresent(forKey: .spaceId) ?? "0"
        spaceName = (try? c.decode(String.self, forKey: .spaceName)) ?? ""
        nodeId = c.decodeStringIDIfPresent(forKey: .nodeId) ?? "0"
        nodeName = (try? c.decode(String.self, forKey: .nodeName)) ?? ""
        nodeType = (try? c.decode(String.self, forKey: .nodeType)) ?? "FILE"
        ownerName = (try? c.decode(String.self, forKey: .ownerName)) ?? ""
        targetName = (try? c.decode(String.self, forKey: .targetName)) ?? ""
        permission = (try? c.decode(String.self, forKey: .permission)) ?? "VIEWER"
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
    }
}

public struct CreatedShareLink: Decodable, Sendable {
    public let id: String
    public let token: String
    public let urlPath: String
    public let hasPassword: Bool
    public let allowDownload: Bool
    public let maxDownloads: Int?
    public let expiresAt: String?

    enum CodingKeys: String, CodingKey {
        case id, token, urlPath, hasPassword, allowDownload, maxDownloads, expiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        token = (try? c.decode(String.self, forKey: .token)) ?? ""
        urlPath = (try? c.decode(String.self, forKey: .urlPath)) ?? ""
        hasPassword = (try? c.decode(Bool.self, forKey: .hasPassword)) ?? false
        allowDownload = (try? c.decode(Bool.self, forKey: .allowDownload)) ?? true
        maxDownloads = try? c.decodeIfPresent(Int.self, forKey: .maxDownloads)
        expiresAt = try? c.decodeIfPresent(String.self, forKey: .expiresAt)
    }
}

public struct ShareLinkItem: Decodable, Sendable, Identifiable, Hashable {
    public let id: String
    public let spaceId: String
    public let nodeId: String
    public let nodeName: String
    public let nodeType: String
    public let tokenPrefix: String
    public let hasPassword: Bool
    public let allowDownload: Bool
    public let downloadCount: Int
    public let viewCount: Int
    public let expiresAt: String?
    public let disabledAt: String?
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, spaceId, nodeId, nodeName, nodeType, tokenPrefix, hasPassword, allowDownload
        case downloadCount, viewCount, expiresAt, disabledAt, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        spaceId = c.decodeStringIDIfPresent(forKey: .spaceId) ?? "0"
        nodeId = c.decodeStringIDIfPresent(forKey: .nodeId) ?? "0"
        nodeName = (try? c.decode(String.self, forKey: .nodeName)) ?? ""
        nodeType = (try? c.decode(String.self, forKey: .nodeType)) ?? "FILE"
        tokenPrefix = (try? c.decode(String.self, forKey: .tokenPrefix)) ?? ""
        hasPassword = (try? c.decode(Bool.self, forKey: .hasPassword)) ?? false
        allowDownload = (try? c.decode(Bool.self, forKey: .allowDownload)) ?? true
        downloadCount = (try? c.decode(Int.self, forKey: .downloadCount)) ?? 0
        viewCount = (try? c.decode(Int.self, forKey: .viewCount)) ?? 0
        expiresAt = try? c.decodeIfPresent(String.self, forKey: .expiresAt)
        disabledAt = try? c.decodeIfPresent(String.self, forKey: .disabledAt)
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
    }
}

public struct InvitationItem: Decodable, Sendable, Identifiable, Hashable {
    public let id: String
    public let targetType: String
    public let spaceId: String
    public let spaceName: String
    public let nodeId: String?
    public let nodeName: String?
    public let inviterName: String
    public let role: String
    public let status: String
    public let message: String?
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, targetType, spaceId, spaceName, nodeId, nodeName, inviterName, role, status, message, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        targetType = (try? c.decode(String.self, forKey: .targetType)) ?? "SPACE"
        spaceId = c.decodeStringIDIfPresent(forKey: .spaceId) ?? "0"
        spaceName = (try? c.decode(String.self, forKey: .spaceName)) ?? ""
        nodeId = c.decodeStringIDIfPresent(forKey: .nodeId)
        nodeName = try? c.decodeIfPresent(String.self, forKey: .nodeName)
        inviterName = (try? c.decode(String.self, forKey: .inviterName)) ?? ""
        role = (try? c.decode(String.self, forKey: .role)) ?? "VIEWER"
        status = (try? c.decode(String.self, forKey: .status)) ?? "PENDING"
        message = try? c.decodeIfPresent(String.self, forKey: .message)
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
    }
}

public struct PublicShareMeta: Decodable, Sendable {
    public let nodeId: String
    public let nodeName: String
    public let nodeType: String
    public let size: Int64
    public let mimeType: String
    public let ownerName: String
    public let requiresPassword: Bool
    public let unlocked: Bool
    public let allowDownload: Bool
    public let expiresAt: String?
    public let livePhoto: Bool?

    enum CodingKeys: String, CodingKey {
        case nodeId, nodeName, nodeType, size, mimeType, ownerName, requiresPassword, unlocked, allowDownload, expiresAt, livePhoto
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nodeId = c.decodeStringIDIfPresent(forKey: .nodeId) ?? "0"
        nodeName = (try? c.decode(String.self, forKey: .nodeName)) ?? ""
        nodeType = (try? c.decode(String.self, forKey: .nodeType)) ?? "FILE"
        size = (try? c.decode(Int64.self, forKey: .size)) ?? 0
        mimeType = (try? c.decode(String.self, forKey: .mimeType)) ?? "application/octet-stream"
        ownerName = (try? c.decode(String.self, forKey: .ownerName)) ?? ""
        requiresPassword = (try? c.decode(Bool.self, forKey: .requiresPassword)) ?? false
        unlocked = (try? c.decode(Bool.self, forKey: .unlocked)) ?? false
        allowDownload = (try? c.decode(Bool.self, forKey: .allowDownload)) ?? true
        expiresAt = try? c.decodeIfPresent(String.self, forKey: .expiresAt)
        livePhoto = try? c.decodeIfPresent(Bool.self, forKey: .livePhoto)
    }
}

public struct MessageItem: Decodable, Sendable, Identifiable, Hashable {
    public let id: String
    public let category: String
    public let scope: String
    public let title: String
    public let content: String
    public let actionUrl: String?
    public let read: Bool
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, category, scope, title, content, actionUrl, read, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeStringID(forKey: .id)
        category = (try? c.decode(String.self, forKey: .category)) ?? ""
        scope = (try? c.decode(String.self, forKey: .scope)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        content = (try? c.decode(String.self, forKey: .content)) ?? ""
        actionUrl = try? c.decodeIfPresent(String.self, forKey: .actionUrl)
        read = (try? c.decode(Bool.self, forKey: .read)) ?? false
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
    }
}

public struct InboxResponse: Decodable, Sendable {
    public let unreadCount: Int
    public let items: [MessageItem]
}
