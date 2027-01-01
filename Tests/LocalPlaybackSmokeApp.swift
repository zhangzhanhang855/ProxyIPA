import Foundation
import SwiftUI

@main
struct LocalPlaybackSmokeApp: App {
    var body: some Scene {
        WindowGroup {
            Text("本地播放自检").task { await check() }
        }
    }

    @MainActor
    private func check() async {
        let fm = FileManager.default
        let report = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("smoke-result.txt")
        let reading = ProcessInfo.processInfo.arguments.contains("--read-only")
        let mode = reading ? "read" : "write"
        let library = LibraryController()
        do {
            if !reading {
                let fixture = fm.temporaryDirectory.appendingPathComponent("Fixture - Silent WAV.wav")
                defer { try? fm.removeItem(at: fixture) }
                try makeFixture().write(to: fixture, options: .atomic)
                await library.importAudio([fixture])
                guard let track = library.local.first(where: { $0.name == "Silent WAV" && $0.artist == "Fixture" }) else {
                    throw failure(library.message ?? "导入后资料库中没有测试音频")
                }
                library.play(track.id, resume: 2)
                try await waitForPlayback(library, after: 2.3)
                library.pause()
                library.saveCheckpoint()
                guard library.state.current == track.id, library.state.position > 2.3 else {
                    throw failure("未保存当前歌曲或进度")
                }
            } else {
                guard let track = library.current, track.isLocal, track.name == "Silent WAV", library.state.position > 2.3 else {
                    throw failure("冷启动没有恢复测试歌曲和断点")
                }
                let saved = library.state.position
                guard !library.playback.isPlaying else { throw failure("冷启动不应自动播放") }
                library.togglePlayback()
                try await waitForPlayback(library, after: saved + 0.25)
                library.pause()

                library.state.mode = .sequential
                library.play(track.id, queue: [track.id], resume: 18)
                try await waitForPlayback(library, after: 18.25)
                for _ in 0..<80 {
                    if !library.loading, !library.playback.isPlaying,
                       library.playback.position == 0, library.state.position == 0 { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard library.state.current == track.id, !library.loading,
                      !library.playback.isPlaying, library.playback.position == 0,
                      library.state.position == 0 else {
                    throw failure("顺序播放结束后没有保留当前歌曲并重置进度")
                }
                library.togglePlayback()
                try await waitForPlayback(library, after: 0.25)
                guard library.playback.position < 5 else {
                    throw failure("最后一首播完后没有从头重播：\(library.playback.position)")
                }
                library.pause()
            }
            try "PASS \(mode) local playback\n".write(to: report, atomically: true, encoding: .utf8)
        } catch {
            try? "FAIL \(mode) \(error.localizedDescription)\n".write(to: report, atomically: true, encoding: .utf8)
        }
    }

    @MainActor
    private func waitForPlayback(_ library: LibraryController, after position: Double) async throws {
        for _ in 0..<100 {
            if library.playback.isPlaying, library.playback.duration >= 19, library.playback.position > position { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw failure("播放没有前进：位置 \(library.playback.position)，时长 \(library.playback.duration)，提示：\(library.message ?? "无")")
    }

    private func failure(_ reason: String) -> NSError {
        NSError(domain: "LocalPlaybackSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
    }

    private func makeFixture() -> Data {
        let sampleRate: UInt32 = 8_000
        let payload: UInt32 = sampleRate * 20 * 2
        var wav = Data()
        func text(_ bytes: String) { wav.append(contentsOf: bytes.utf8) }
        func le<T: FixedWidthInteger>(_ value: T) {
            var number = value.littleEndian
            withUnsafeBytes(of: &number) { wav.append(contentsOf: $0) }
        }
        text("RIFF"); le(UInt32(36) + payload); text("WAVEfmt ")
        le(UInt32(16)); le(UInt16(1)); le(UInt16(1)); le(sampleRate)
        le(sampleRate * 2); le(UInt16(2)); le(UInt16(16))
        text("data"); le(payload); wav.append(Data(count: Int(payload)))
        return wav
    }
}
