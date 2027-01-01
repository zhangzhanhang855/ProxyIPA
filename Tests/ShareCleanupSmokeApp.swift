import Foundation
import SwiftUI

@main
struct ShareCleanupSmokeApp: App {
    var body: some Scene {
        WindowGroup {
            Text("分享清理自检").task { await check() }
        }
    }

    @MainActor
    private func check() {
        let fm = FileManager.default
        let report = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("smoke-result.txt")
        let library = LibraryController()
        let exports = MusicExports()
        defer { exports.clearShare() }
        do {
            exports.backup(library)
            guard let first = exports.share, let firstURL = first.urls.first else {
                throw failure(library.message ?? "首次备份没有生成分享文件")
            }
            _ = try JSONDecoder().decode(LibraryState.self, from: Data(contentsOf: firstURL))
            let firstDirectory = firstURL.deletingLastPathComponent()

            exports.dismissShare(id: first.id)
            try require(exports.share == nil, "关闭请求未清除分享状态")
            try require(fm.fileExists(atPath: firstURL.path), "面板关闭前文件被提前删除")
            exports.backup(library)
            try require(exports.share == nil, "清理完成前不应开始新导出")

            exports.clearShare()
            try require(!fm.fileExists(atPath: firstDirectory.path), "面板关闭后旧临时目录仍存在")
            exports.backup(library)
            guard let second = exports.share, let secondURL = second.urls.first else {
                throw failure(library.message ?? "清理后无法开始下一次备份")
            }
            let secondDirectory = secondURL.deletingLastPathComponent()
            try require(second.id != first.id && secondDirectory != firstDirectory, "新导出未获得独立的分享标识或目录")
            exports.dismissShare(id: first.id)
            try require(exports.share?.id == second.id, "旧回调关闭了新分享")
            try require(fm.fileExists(atPath: secondURL.path), "旧回调删除了新文件")

            // 模拟 SwiftUI 自行关闭面板，未先收到 UIKit 完成回调。
            exports.share = nil
            exports.clearShare()
            try require(!fm.fileExists(atPath: secondDirectory.path), "未收到 UIKit 回调时，关闭面板没有清理目录")
            try "PASS share cleanup\n".write(to: report, atomically: true, encoding: .utf8)
        } catch {
            try? "FAIL share cleanup: \(error.localizedDescription)\n".write(to: report, atomically: true, encoding: .utf8)
        }
    }

    private func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw failure(message) }
    }

    private func failure(_ message: String) -> NSError {
        NSError(domain: "ShareCleanupSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
