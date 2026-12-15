import CloudlaneKit
import FileProvider
import UniformTypeIdentifiers

/// iOS 系统「文件」App 挂载扩展（NSFileProviderReplicatedExtension，直接复用 CloudlaneKit）
final class CloudlaneFileProviderItem: NSObject, NSFileProviderItem {
    let identifier: NSFileProviderItemIdentifier
    let parentIdentifier: NSFileProviderItemIdentifier
    let name: String
    let isFolder: Bool
    let sizeBytes: Int64
    let mimeType: String

    init(node: DriveNode) {
        self.identifier = NSFileProviderItemIdentifier("node:\(node.spaceId):\(node.id)")
        self.parentIdentifier = node.parentId == "0"
            ? NSFileProviderItemIdentifier("space:\(node.spaceId)")
            : NSFileProviderItemIdentifier("node:\(node.spaceId):\(node.parentId)")
        self.name = node.name
        self.isFolder = node.isFolder
        self.sizeBytes = node.size
        self.mimeType = node.mimeType
    }

    init(space: Space) {
        self.identifier = NSFileProviderItemIdentifier("space:\(space.id)")
        self.parentIdentifier = .rootContainer
        self.name = space.name
        self.isFolder = true
        self.sizeBytes = 0
        self.mimeType = "public.folder"
    }

    var itemIdentifier: NSFileProviderItemIdentifier { identifier }
    var parentItemIdentifier: NSFileProviderItemIdentifier { parentIdentifier }
    var filename: String { name }
    var documentSize: NSNumber? { isFolder ? nil : NSNumber(value: sizeBytes) }
    var contentType: UTType {
        if isFolder { return .folder }
        let ext = (name as NSString).pathExtension
        return UTType(filenameExtension: ext) ?? UTType(mimeType: mimeType) ?? .data
    }
    var capabilities: NSFileProviderItemCapabilities {
        isFolder ? [.allowsReading, .allowsContentEnumerating] : [.allowsReading]
    }
}

final class CloudlaneFileProviderEnumerator: NSObject, NSFileProviderEnumerator {
    private let containerIdentifier: NSFileProviderItemIdentifier

    init(containerIdentifier: NSFileProviderItemIdentifier) {
        self.containerIdentifier = containerIdentifier
    }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        Task {
            do {
                if containerIdentifier == .rootContainer {
                    let spaces = try await DriveAPI.spaces().filter { !$0.isPrivate }
                    observer.didEnumerate(spaces.map(CloudlaneFileProviderItem.init))
                    observer.finishEnumerating(upTo: nil)
                } else {
                    let raw = containerIdentifier.rawValue
                    let parts = raw.split(separator: ":")
                    guard parts.count >= 2 else {
                        observer.finishEnumerating(upTo: nil)
                        return
                    }
                    let spaceId = String(parts[1])
                    let parentId = parts.count >= 3 ? String(parts[2]) : "0"
                    let res = try await DriveAPI.nodes(spaceId: spaceId, parentId: parentId, page: 1, pageSize: 200)
                    observer.didEnumerate(res.items.map(CloudlaneFileProviderItem.init))
                    observer.finishEnumerating(upTo: nil)
                }
            } catch {
                observer.finishEnumeratingWithError(error)
            }
        }
    }
}

final class CloudlaneFileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    required init(domain: NSFileProviderDomain) {
        super.init()
    }

    func invalidate() {}

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest, completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        if identifier == .rootContainer {
            let rootSpace = Space(id: "root", name: "挽月云盘")
            completionHandler(CloudlaneFileProviderItem(space: rootSpace), nil)
            progress.completedUnitCount = 1
            return progress
        }
        completionHandler(nil, NSFileProviderError(.noSuchItem))
        return progress
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?, request: NSFileProviderRequest, completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 100)
        let parts = itemIdentifier.rawValue.split(separator: ":")
        guard parts.count == 3, parts[0] == "node" else {
            completionHandler(nil, nil, NSFileProviderError(.noSuchItem))
            return progress
        }
        let spaceId = String(parts[1])
        let nodeId = String(parts[2])
        Task {
            do {
                let (tempURL, _) = try await APIClient.shared.downloadToFile("/v1/spaces/\(spaceId)/nodes/\(nodeId)/content")
                let node = DriveNode(id: nodeId, spaceId: spaceId, name: tempURL.lastPathComponent, nodeType: .file)
                progress.completedUnitCount = 100
                completionHandler(tempURL, CloudlaneFileProviderItem(node: node), nil)
            } catch {
                completionHandler(nil, nil, error)
            }
        }
        return progress
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?, options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest, completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        completionHandler(nil, [], false, NSFileProviderError(.notAuthenticated))
        return Progress()
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields, contents newContents: URL?, options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest, completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        completionHandler(nil, [], false, NSFileProviderError(.notAuthenticated))
        return Progress()
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion, options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest, completionHandler: @escaping (Error?) -> Void) -> Progress {
        completionHandler(NSFileProviderError(.notAuthenticated))
        return Progress()
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        CloudlaneFileProviderEnumerator(containerIdentifier: containerItemIdentifier)
    }
}
