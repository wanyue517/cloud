import Foundation
import CryptoKit
import SQLite3

struct CloudAsset: Codable {
    let nodeId: String
    let assetId, platform, sha256, videoSha256: String?
    let size: Int64
    let videoSize, modifiedAtMs: Int64?
    let mediaType: String?
    let livePhoto, livePhotoComplete: Bool
}

struct SnapshotPage: Codable {
    let revision: String?
    let unchanged: Bool?
    let snapshotVersion: Int
    let items: [CloudAsset]
    let nextNodeId, nextSourceId: String?
}

extension SnapshotPage {
    func archive() throws -> Data {
        let body = try JSONEncoder().encode(self)
        return Data(SHA256.hash(data: body)) + body
    }

    static func restore(_ data: Data) -> Self? {
        let body = data.dropFirst(32)
        guard data.prefix(32).elementsEqual(SHA256.hash(data: body)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: body)
    }

    func resolve(_ cached: Self?) throws -> Self {
        guard snapshotVersion == 2, revision?.count == 64, let unchanged,
              (nextNodeId == nil) == (nextSourceId == nil) else {
            throw CloudlaneError.networkError("备份服务版本或分页信息异常")
        }
        if !unchanged { return self }
        guard let cached, cached.snapshotVersion == 2, cached.unchanged == false,
              cached.revision == revision, cached.nextNodeId == nextNodeId,
              cached.nextSourceId == nextSourceId else {
            throw CloudlaneError.networkError("备份缓存不匹配，已停止上传")
        }
        return cached
    }
}

struct BackupIndex {
    struct Identity: Hashable {
        let id: String
        let modified: Int64
        let kind: String
    }
    struct Content: Hashable {
        let hash: String
        let size: Int64
        let kind: String
        var videoHash: String? = nil
        var videoSize: Int64? = nil
    }
    private var identities = Set<Identity>()
    private var contents = Set<Content>()
    private var incomplete = Set<String>()

    mutating func add(_ row: CloudAsset) {
        guard let type = row.mediaType else { return }
        let kind = row.livePhoto ? "LIVE" : type
        if row.livePhoto && !row.livePhotoComplete {
            if let sha = row.sha256 { incomplete.insert(sha.lowercased()) }
            return
        }
        if row.platform == "IOS", let id = row.assetId, let time = row.modifiedAtMs {
            identities.insert(Identity(id: id, modified: time, kind: kind))
        }
        guard let hash = row.sha256, hash.count == 64 else { return }
        // 旧版可能只上传了静态原件，未创建实况关联。不能仅凭静图认定整组完成。
        if kind == "IMAGE" { incomplete.insert(hash.lowercased()) }
        var key = Content(hash: hash.lowercased(), size: row.size, kind: kind)
        if row.livePhoto {
            guard let video = row.videoSha256, video.count == 64, let bytes = row.videoSize else {
                incomplete.insert(key.hash)
                return
            }
            key.videoHash = video.lowercased()
            key.videoSize = bytes
        }
        contents.insert(key)
    }

    func matches(id: String, modified: Int64?, kind: String) -> Bool {
        guard let modified else { return false }
        return [id, Self.digest(id)].contains { value in
            (-1...1).contains { identities.contains(Identity(id: value, modified: modified + Int64($0), kind: kind)) }
        }
    }

    func contains(_ key: Content) -> Bool { contents.contains(key) }
    func needsReview(_ key: Content) -> Bool { key.kind == "LIVE" && incomplete.contains(key.hash) }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func fetch(space: String, parent: String, scope: String) async throws -> Self {
        var result = Self()
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("backup-" + digest(scope), isDirectory: true)
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        var node = "0", source = "0"
        var used = Set<String>()
        repeat {
            try Task.checkCancellation()
            let key = node + "-" + source
            used.insert(key)
            let url = folder?.appendingPathComponent(key)
            let cached = url.flatMap { try? Data(contentsOf: $0) }.flatMap(SnapshotPage.restore)
            let delta: SnapshotPage = try await APIClient.shared.get("/v1/media/backup/changes",
                options: APIRequestOptions(query: ["spaceId": space, "parentId": parent, "limit": "2000",
                    "afterNodeId": node, "afterSourceId": source, "revision": cached?.revision], timeout: 60))
            let page = try delta.resolve(cached)
            if delta.unchanged == false, let url { try? page.archive().write(to: url, options: .atomic) }
            for row in page.items { result.add(row) }
            guard let next = page.nextNodeId else {
                if let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                    for item in files where !used.contains(item.lastPathComponent) { try? FileManager.default.removeItem(at: item) }
                }
                return result
            }
            guard let sub = page.nextSourceId, let n = Int64(next), let s = Int64(sub),
                  (n, s) > (Int64(node) ?? 0, Int64(source) ?? 0), !page.items.isEmpty else {
                throw CloudlaneError.networkError("云端备份记录分页异常，已停止上传")
            }
            node = next
            source = sub
        } while true
    }
}

// 旧版按文件名推断的记录不作为完成凭据，保留在原位置供回退。
actor BackupStore {
    static let shared = BackupStore()
    struct Track: Codable {
        var requestId = UUID().uuidString
        var node: String?
        var version: String?
        var digest: String?
        var outcome: String?
        var protocolVersion: Int?
    }
    struct Entry: Codable {
        var state = "pending"
        var tracks: [String: Track] = [:]
        var policy: String?
        var ticket: String?
        var retryAt: Date?
        var failures = 0
    }
    private var db: OpaquePointer?
    private let url: URL
    init(url: URL = CloudlaneConfig.sharedContainerURL.appendingPathComponent("backup-v3.sqlite")) {
        self.url = url
    }
    deinit { if let db { sqlite3_close(db) } }

    private func statement(_ sql: String, _ args: [String]) throws -> OpaquePointer {
        let error = CloudlaneError.fileSystemError("无法读写备份记录，已停止任务")
        if db == nil {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var handle: OpaquePointer?
            guard sqlite3_open(url.path, &handle) == SQLITE_OK,
                  sqlite3_exec(handle, "CREATE TABLE IF NOT EXISTS records(scope TEXT, asset TEXT, data TEXT NOT NULL, PRIMARY KEY(scope,asset))", nil, nil, nil) == SQLITE_OK else {
                sqlite3_close(handle)
                throw error
            }
            db = handle
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw error }
        for (i, value) in args.enumerated() {
            guard sqlite3_bind_text(stmt, Int32(i+1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else {
                sqlite3_finalize(stmt)
                throw error
            }
        }
        return stmt
    }

    func load(_ scope: String) throws -> [String: Entry] {
        let stmt = try statement("SELECT asset,data FROM records WHERE scope=?", [scope])
        defer { sqlite3_finalize(stmt) }
        var entries: [String: Entry] = [:]
        while true {
            let code = sqlite3_step(stmt)
            if code == SQLITE_DONE { return entries }
            guard code == SQLITE_ROW, let key = sqlite3_column_text(stmt, 0), let json = sqlite3_column_text(stmt, 1) else {
                throw CloudlaneError.fileSystemError("读取备份记录失败")
            }
            entries[String(cString: key)] = try JSONDecoder().decode(Entry.self, from: Data(String(cString: json).utf8))
        }
    }

    func save(_ entry: Entry, scope: String, key: String) throws {
        let value = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        let stmt = try statement("INSERT OR REPLACE INTO records VALUES(?,?,?)", [scope,key,value])
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw CloudlaneError.fileSystemError("备份记录保存失败") }
    }

    func delay(scope: String, key: String) throws {
        let stmt = try statement("SELECT data FROM records WHERE scope=? AND asset=?", [scope,key])
        defer { sqlite3_finalize(stmt) }
        var row = Entry()
        switch sqlite3_step(stmt) {
        case SQLITE_ROW:
            guard let json = sqlite3_column_text(stmt, 0) else { throw CloudlaneError.fileSystemError("备份记录异常") }
            row = try JSONDecoder().decode(Entry.self, from: Data(String(cString: json).utf8))
        case SQLITE_DONE: break
        default: throw CloudlaneError.fileSystemError("重试记录读取失败")
        }
        row.failures += 1
        row.retryAt = Date().addingTimeInterval(row.failures == 1 ? 60 : (row.failures == 2 ? 300 : 1800))
        try save(row, scope: scope, key: key)
    }

    func reset(_ scope: String) throws {
        let stmt = try statement("DELETE FROM records WHERE scope=? AND json_extract(data,'$.state') IN ('done','skipped')", [scope])
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw CloudlaneError.fileSystemError("重置失败") }
    }
}
