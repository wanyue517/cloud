import XCTest
@testable import CloudlaneKit

final class CloudlaneKitTests: XCTestCase {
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
}
