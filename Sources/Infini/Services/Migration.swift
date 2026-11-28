import Foundation

/// 旧名（CanvasViewer）→ 新名（Infini）的一次性数据迁移。
/// 必须在任何 store（RatingStore / HiddenStore / 缓存）初始化之前执行。
enum Migration {
    private static let marker = "InfiniMigrationDone_v1"

    static func runIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: marker) else { return }

        migrateApplicationSupport()
        migratePreferences()
        defaults.set(true, forKey: marker)
    }

    /// ~/Library/Application Support/CanvasViewer → …/Infini
    private static func migrateApplicationSupport() {
        let fm = FileManager.default
        guard let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let old = base.appendingPathComponent("CanvasViewer", isDirectory: true)
        let new = base.appendingPathComponent("Infini", isDirectory: true)
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return }
        try? fm.moveItem(at: old, to: new)
    }

    /// 旧 bundle id 的 UserDefaults → 新的
    private static func migratePreferences() {
        guard let old = UserDefaults(suiteName: "com.canvasviewer.app") else { return }
        let dict = old.dictionaryRepresentation()
        let standard = UserDefaults.standard
        for (key, value) in dict where !key.hasPrefix("NS") && !key.hasPrefix("Apple") {
            if standard.object(forKey: key) == nil {
                standard.set(value, forKey: key)
            }
        }
        standard.synchronize()
    }
}
