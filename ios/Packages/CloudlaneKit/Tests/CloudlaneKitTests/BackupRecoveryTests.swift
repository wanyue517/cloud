import XCTest
@testable import CloudlaneKit

final class BackupRecoveryTests: XCTestCase {
    func testPageCacheIntegrityAndRevision() throws {
        let version = String(repeating: "a", count: 64)
        let page = SnapshotPage(revision: version, unchanged: false, snapshotVersion: 2,
                                items: [row()], nextNodeId: nil, nextSourceId: nil)
        var data = try page.archive()
        let delta = SnapshotPage(revision: version, unchanged: true, snapshotVersion: 2,
                                 items: [], nextNodeId: nil, nextSourceId: nil)
        XCTAssertEqual(try delta.resolve(SnapshotPage.restore(data)).items.first?.nodeId, "123")
        data[0] ^= 1
        XCTAssertNil(SnapshotPage.restore(data))
        XCTAssertThrowsError(try delta.resolve(nil))
        let stale = SnapshotPage(revision: video, unchanged: false, snapshotVersion: 2,
                                 items: [row()], nextNodeId: nil, nextSourceId: nil)
        XCTAssertThrowsError(try delta.resolve(stale))
        XCTAssertTrue(try SnapshotPage(revision: video, unchanged: false, snapshotVersion: 2,
                                       items: [], nextNodeId: nil, nextSourceId: nil).resolve(page).items.isEmpty)
    }

    func testReuseOutcome() throws {
        let json = #"{"id":"1","status":"COMPLETED","fileId":"2","backupOutcome":"REUSED"}"#
        let result = try JSONDecoder().decode(UploadSession.self, from: Data(json.utf8))
        XCTAssertEqual(result.backupOutcome,"REUSED")
    }
    private let still = String(repeating: "a", count: 64)
    private let video = String(repeating: "b", count: 64)

    private func row(live: Bool = false, paired: Bool = false) -> CloudAsset {
        CloudAsset(nodeId: "123", assetId: BackupIndex.digest("A"), platform: "IOS",
                   sha256: still.uppercased(), videoSha256: live ? video : nil,
                   size: 80, videoSize: live ? 200 : nil, modifiedAtMs: 1000,
                   mediaType: "IMAGE", livePhoto: live, livePhotoComplete: paired)
    }

    func testSpaceRoleFromMainBackend() throws {
        let json = #"{"id":"17","name":"相册","kind":"SHARED","role":"EDITOR"}"#
        let space = try JSONDecoder().decode(Space.self, from: Data(json.utf8))
        XCTAssertEqual(space.myRole, "EDITOR")
    }

    func testUnboundLiveStillRequiresReview() {
        var index = BackupIndex()
        index.add(row())
        let key = BackupIndex.Content(hash: still, size: 80, kind: "LIVE", videoHash: video, videoSize: 200)
        XCTAssertTrue(index.needsReview(key))
        XCTAssertFalse(index.contains(key))
    }

    func testExactIdentityAndHistoricalContent() {
        var index = BackupIndex()
        index.add(row())
        XCTAssertTrue(index.matches(id: "A", modified: 1001, kind: "IMAGE"))
        XCTAssertFalse(index.matches(id: "A", modified: 1010, kind: "IMAGE"))
        XCTAssertFalse(index.matches(id: "A", modified: nil, kind: "IMAGE"))
        XCTAssertFalse(index.matches(id: "A", modified: 1000, kind: "LIVE"))
        XCTAssertTrue(index.contains(.init(hash: still, size: 80, kind: "IMAGE")))
        XCTAssertFalse(index.contains(.init(hash: still, size: 81, kind: "IMAGE")))
        XCTAssertFalse(index.contains(.init(hash: video, size: 80, kind: "IMAGE")))
    }

    func testLiveRequiresBothTracksAndBinding() {
        var index = BackupIndex()
        let key = BackupIndex.Content(hash: still, size: 80, kind: "LIVE", videoHash: video, videoSize: 200)
        index.add(row(live: true))
        XCTAssertFalse(index.matches(id: "A", modified: 1000, kind: "LIVE"))
        XCTAssertFalse(index.contains(key))
        XCTAssertTrue(index.needsReview(key))
        index.add(row(live: true, paired: true))
        XCTAssertTrue(index.contains(key))
        XCTAssertFalse(index.contains(.init(hash: still, size: 80, kind: "LIVE", videoHash: still, videoSize: 200)))
        XCTAssertFalse(index.contains(.init(hash: still, size: 80, kind: "IMAGE")))
    }

    func testSnapshotWithoutSourceAndLargeIDs() throws {
        let json = #"{"snapshotVersion":1,"items":[{"nodeId":"987654321098765432","size":80,"sha256":"\#(still)","mediaType":"IMAGE","livePhoto":false,"livePhotoComplete":false}],"nextNodeId":"987654321098765432","nextSourceId":"0"}"#
        let page = try JSONDecoder().decode(SnapshotPage.self, from: Data(json.utf8))
        var index = BackupIndex()
        index.add(page.items[0])
        XCTAssertEqual(page.nextNodeId, "987654321098765432")
        XCTAssertTrue(index.contains(.init(hash: still, size: 80, kind: "IMAGE")))
    }

    func testReopenScopeIsolationAndReset() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let db = BackupStore(url: url)
        var item = BackupStore.Entry()
        item.tracks["photo"] = .init(node: "9321", version: "9322", digest: still)
        try await db.save(item, scope: "A", key: "asset")
        try await db.save(.init(state: "done"), scope: "A", key: "completed")
        try await db.save(.init(state: "skipped"), scope: "B", key: "completed")
        try await db.delay(scope: "A", key: "asset")
        let fresh = BackupStore(url: url)
        try await fresh.reset("A")
        let a = try await fresh.load("A")
        let b = try await fresh.load("B")
        XCTAssertNil(a["completed"])
        XCTAssertEqual(a["asset"]?.tracks["photo"]?.requestId, item.tracks["photo"]?.requestId)
        XCTAssertEqual(a["asset"]?.tracks["photo"]?.version, "9322")
        XCTAssertNotNil(a["asset"]?.retryAt)
        XCTAssertEqual(b["completed"]?.state, "skipped")
        XCTAssertNil(b["asset"])
    }
}
