import SwiftUI

/// 目录分组口径是全局显示偏好：画布、文件夹标签、预览左栏都用它。
/// 单独做成可观察对象，避免把这个参数一路穿过 NSScrollView 的 representable。
@MainActor
final class CanvasFolderGroupingStore: ObservableObject {
    static let shared = CanvasFolderGroupingStore()

    @Published var mode: FolderGrouping = {
        if let raw = ProcessInfo.processInfo.environment["INFINI_FOLDER_GROUPING"],
           let mode = FolderGrouping(rawValue: raw) {
            return mode
        }
        let raw = UserDefaults.standard.string(forKey: "canvasFolderGrouping") ?? "full"
        let mode = FolderGrouping(rawValue: raw) ?? .full
        return mode
    }()
}
