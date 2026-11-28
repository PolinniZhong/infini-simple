import SwiftUI

/// 记录「当前鼠标悬停在哪一组」，用于悬停时暂时隐藏该组的日期标题，
/// 避免常显文件名（右对齐）与日期（左对齐）在窄图上互相压住。
@MainActor
final class CanvasHover: ObservableObject {
    @Published private(set) var groupID: String?

    init() {}

    func enter(_ id: String) {
        if groupID != id { groupID = id }
    }

    /// 只有仍停在这一组时才清除，避免相邻格子来回抖动。
    func leave(_ id: String) {
        if groupID == id { groupID = nil }
    }
}
