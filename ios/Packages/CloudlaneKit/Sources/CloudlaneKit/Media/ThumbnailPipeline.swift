import Foundation
import ImageIO
#if canImport(UIKit)
import UIKit
#endif

/// 唯一缩略图管线（内存 NSCache + 磁盘缓存 + ImageIO 降采样 + 并发请求去重）
public actor ThumbnailPipeline {
    public static let shared = ThumbnailPipeline()

    #if canImport(UIKit)
    private let memoryCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 80 * 1024 * 1024
        return cache
    }()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    public func thumbnail(for node: DriveNode, width: Int = 240) async -> UIImage? {
        let key = "\(node.spaceId)_\(node.id)_\(node.currentVersionId ?? "v0")_\(width)"
        if let cached = memoryCache.object(forKey: key as NSString) {
            return cached
        }
        if let existing = inFlight[key] {
            return await existing.value
        }

        let task = Task<UIImage?, Never> {
            let diskURL = OfflineCacheStore.shared.thumbCacheRootURL.appendingPathComponent("\(key).jpg")
            if let diskData = try? Data(contentsOf: diskURL),
               let img = Self.downsample(data: diskData, maxPixels: width * 2) {
                self.memoryCache.setObject(img, forKey: key as NSString)
                return img
            }
            let path = "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/preview/thumbnail"
            var query: [String: String?] = ["width": String(width)]
            if let v = node.currentVersionId { query["versionId"] = v }
            guard let (data, _) = try? await APIClient.shared.downloadData(path, options: APIRequestOptions(query: query, timeout: 20)),
                  let img = Self.downsample(data: data, maxPixels: width * 2) else {
                return nil
            }
            if (try? data.write(to: diskURL, options: .atomic)) != nil {
                OfflineCacheStore.shared.scheduleCacheTrim()
            }
            self.memoryCache.setObject(img, forKey: key as NSString)
            return img
        }
        inFlight[key] = task
        let result = await task.value
        inFlight.removeValue(forKey: key)
        return result
    }

    public func clearMemory() {
        memoryCache.removeAllObjects()
    }

    public nonisolated static func downsample(data: Data, maxPixels: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
            return UIImage(data: data)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixels)
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cg)
    }
    #endif
}
