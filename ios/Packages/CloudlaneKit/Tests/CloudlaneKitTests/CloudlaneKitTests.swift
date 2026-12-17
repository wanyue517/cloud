import XCTest
@testable import CloudlaneKit

final class CloudlaneKitTests: XCTestCase {
    func testCombinedCacheLimitPreservesOfflineFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let dirs = ["preview", "thumb", "offline"].map { root.appendingPathComponent($0) }
        for dir in dirs { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        let urls = dirs.map { $0.appendingPathComponent("sample") }
        for url in urls { try Data(repeating: 1, count: 8).write(to: url) }
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: urls[0].path)
        OfflineCacheStore.trim(roots: Array(dirs.prefix(2)), limit: 0)
        XCTAssertTrue(fm.fileExists(atPath: urls[0].path))
        OfflineCacheStore.trim(roots: Array(dirs.prefix(2)), limit: 10)
        XCTAssertFalse(fm.fileExists(atPath: urls[0].path))
        XCTAssertTrue(fm.fileExists(atPath: urls[1].path))
        XCTAssertTrue(fm.fileExists(atPath: urls[2].path))
    }

    func testPrivateOverviewSeparatesManagedSpacesFromProtectedSpaces() throws {
        let payload = """
        {"spaces":[
            {"id":1,"kind":"PERSONAL","privateEnabled":false},
            {"id":2,"kind":"PERSONAL","privateEnabled":true},
            {"id":3,"kind":"PRIVATE","privateEnabled":false},
            {"id":4,"kind":"PRIVATE"},
            {"id":5,"kind":"SHARED"},
            {"id":6,"privateEnabled":true}
        ],"items":[]}
        """
        let overview = try JSONDecoder().decode(PrivateOverview.self, from: Data(payload.utf8))
        XCTAssertEqual(overview.spaces.count, 6)
        XCTAssertEqual(overview.protectedSpaces.map(\.id), ["2", "4", "6"])
    }

    func testOrdinarySpacesDoNotPopulateVault() throws {
        let data = Data(#"{"spaces":[{"id":1,"privateEnabled":false},{"id":2}],"items":[]}"#.utf8)
        let overview = try JSONDecoder().decode(PrivateOverview.self, from: data)
        XCTAssertTrue(overview.protectedSpaces.isEmpty)
    }

    func testNormalizeServerURL() {
        XCTAssertEqual(ServerConfigStore.normalizeServerURL("cloud.example.com/")?.absoluteString, "https://cloud.example.com")
        XCTAssertEqual(ServerConfigStore.normalizeServerURL("http://192.168.1.10:8000/api/")?.absoluteString, "http://192.168.1.10:8000")
        XCTAssertNil(ServerConfigStore.normalizeServerURL("   "))
    }

    func testFlexibleIDDecoding() throws {
        let json = """
        {
            "id": 123456789012345,
            "spaceId": 99,
            "parentId": 0,
            "name": "report.pdf",
            "nodeType": "FILE",
            "size": 2048,
            "mimeType": "application/pdf",
            "revision": 3,
            "updatedAt": "2026-12-10T10:00:00Z"
        }
        """.data(using: .utf8)!
        let node = try JSONDecoder().decode(DriveNode.self, from: json)
        XCTAssertEqual(node.id, "123456789012345")
        XCTAssertEqual(node.spaceId, "99")
        XCTAssertEqual(node.parentId, "0")
        XCTAssertEqual(FileCategory.detect(node: node), .pdf)
    }

    func testStreamHasherSHA256() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cloudlane-hash-test.txt")
        try "hello".data(using: .utf8)!.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let hash = try StreamHasher.sha256Hex(of: url)
        XCTAssertEqual(hash, "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
    }

    func testFileCategoryDetection() {
        XCTAssertEqual(FileCategory.detect(name: "demo.swift", mimeType: "text/plain"), .code)
        XCTAssertEqual(FileCategory.detect(name: "photo.HEIC", mimeType: "image/heic"), .image)
        XCTAssertEqual(FileCategory.detect(name: "song.flac", mimeType: "audio/flac"), .audio)
        XCTAssertEqual(FileCategory.detect(name: "archive.tar.gz", mimeType: "application/gzip"), .archive)
    }

    func testLegacyBackupKeyAndLedgerMigration() throws {
        let key = PhotoBackupEngine.legacyCompatibleBackupKey(localIdentifier: "ABC-123/L0/001", modificationTimestamp: 1700000000.0)
        XCTAssertEqual(key, "ABC-123/L0/001::1700000000.0")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cloudlane-legacy-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledgerJSON = #"{"scope":"s1","keys":["A::1.0","skip:B::2.0"]}"#.data(using: .utf8)!
        try ledgerJSON.write(to: dir.appendingPathComponent("ledger.json"))
        let completedJSON = #"{"ledgerScope":"s1","completedKeys":["C::3.0"],"skippedKeys":["D::4.0"]}"#.data(using: .utf8)!
        try completedJSON.write(to: dir.appendingPathComponent("completed.json"))

        let migrated = PhotoBackupEngine.extractLegacyLedgerKeys(from: dir)
        XCTAssertEqual(migrated, Set(["A::1.0", "skip:B::2.0", "C::3.0", "skip:D::4.0"]))
    }
}
