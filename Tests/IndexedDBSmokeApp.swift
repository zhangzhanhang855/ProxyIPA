import Foundation
import SwiftUI

@main
struct IndexedDBSmokeApp: App {
    var body: some Scene {
        WindowGroup {
            Text("IndexedDB 离线自检")
                .task { await runCheck() }
        }
    }

    @MainActor
    private func runCheck() async {
        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let report = documents.appendingPathComponent("smoke-result.txt")
        let mode = ProcessInfo.processInfo.arguments.contains("--read-only") ? "read" : "write"
        let id = "offline-roundtrip-v1"
        let expected = Data((0..<524_289).map { UInt8(truncatingIfNeeded: ($0 >> 8) ^ ($0 &* 31)) })
        let store = IndexedAudioStore()
        do {
            if mode == "write" {
                let input = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? fm.removeItem(at: input) }
                try expected.write(to: input)
                try await store.put(id: id, from: input)
            }
            let output = try await store.materialize(id: id, extension: "bin")
            defer { try? fm.removeItem(at: output) }
            let actual = try Data(contentsOf: output)
            guard actual == expected else {
                throw NSError(domain: "IndexedDBSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: "字节不一致：期望 \(expected.count)，实际 \(actual.count)"])
            }
            try "PASS \(mode) \(actual.count) bytes\n".write(to: report, atomically: true, encoding: .utf8)
        } catch {
            try? "FAIL \(mode): \(String(reflecting: error))\n".write(to: report, atomically: true, encoding: .utf8)
        }
    }
}
