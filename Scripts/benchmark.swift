import Foundation
import AppKit

// Infini 性能压测：扫描 / 冷生成 / 内存命中 / 磁盘命中 / 增量读取
// 运行方式见同目录 run_benchmark.sh

@main
struct Benchmark {
    static func main() {
        let folder = URL(fileURLWithPath: "/tmp/canvas_bench", isDirectory: true)

        // 1. 全量扫描
        var items: [MediaItem] = []
        let scanTime = measure("全量扫描 \(folder.path)") {
            items = FolderScanner.scan(folder: folder)
        }
        print("  扫描出 \(items.count) 张 → 吞吐 \(String(format: "%.0f", Double(items.count) / max(scanTime, 0.0001))) 张/秒")

        guard !items.isEmpty else {
            print("图库为空，请先运行 run_benchmark.sh 生成测试图片")
            return
        }

        // 2. 冷生成缩略图（前 500 张，并发 4）
        let coldCount = min(500, items.count)
        let coldItems = Array(items.prefix(coldCount))
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4

        let coldTime = measure("冷生成缩略图（\(coldCount) 张，并发 4）") {
            let sema = DispatchSemaphore(value: 0)
            let lock = NSLock()
            var remaining = coldItems.count
            for item in coldItems {
                queue.addOperation {
                    _ = ThumbnailEngine.thumbnail(for: item.url)
                    lock.lock()
                    remaining -= 1
                    lock.unlock()
                    if remaining == 0 { sema.signal() }
                }
            }
            sema.wait()
        }
        print("  冷生成 → \(String(format: "%.0f", Double(coldCount) / max(coldTime, 0.0001))) 张/秒")

        // 3. 内存缓存命中
        let memTime = measure("内存缓存命中（\(coldCount) 张）") {
            for item in coldItems { _ = ThumbnailEngine.thumbnail(for: item.url) }
        }
        print("  内存命中 → \(String(format: "%.0f", Double(coldCount) / max(memTime, 0.0001))) 张/秒")

        // 4. 磁盘缓存命中（清空内存缓存后）
        ThumbnailCache.shared.clear()
        let diskTime = measure("磁盘缓存命中（\(coldCount) 张）") {
            for item in coldItems { _ = ThumbnailEngine.thumbnail(for: item.url) }
        }
        print("  磁盘命中 → \(String(format: "%.0f", Double(coldCount) / max(diskTime, 0.0001))) 张/秒")

        // 5. 增量读取：模拟事件批（100 个新文件条目）
        if items.count >= 100 {
            let sample = Array(items.suffix(100))
            let incTime = measure("增量读取 100 个新文件条目") {
                for item in sample { _ = FolderScanner.readItem(url: item.url) }
            }
            print("  增量读取 → \(String(format: "%.1f", 100.0 / max(incTime, 0.0001))) 个/秒")
        }

        print("内存占用请用活动监视器观测 Infini / benchmark 进程。")
    }

    static func measure(_ name: String, _ block: () -> Void) -> TimeInterval {
        let start = Date()
        block()
        let elapsed = Date().timeIntervalSince(start)
        print("\(name): \(String(format: "%.0f", elapsed * 1000)) ms")
        return elapsed
    }
}
