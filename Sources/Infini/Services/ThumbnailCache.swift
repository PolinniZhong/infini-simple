import AppKit
import Foundation

/// 缩略图 LRU 缓存：命中即返回，内存压力下自动淘汰。
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private let cache = NSCache<NSURL, NSImage>()

    private init() {
        cache.countLimit = 1500
        cache.totalCostLimit = 256 * 1024 * 1024 // 约 256 MB 上限
    }

    func image(for url: URL) -> NSImage? {
        cache.object(forKey: url as NSURL)
    }

    func set(_ image: NSImage, for url: URL) {
        cache.setObject(image, forKey: url as NSURL)
    }

    func remove(for url: URL) {
        cache.removeObject(forKey: url as NSURL)
    }

    /// 清空内存缓存（压测与调试用）。
    func clear() {
        cache.removeAllObjects()
    }
}
