import Foundation
import SwiftUI
import UIKit

@MainActor
final class MusicExports: ObservableObject {
    struct Payload: Identifiable {
        let id = UUID()
        let urls: [URL]
    }

    @Published var share: Payload?
    @Published private(set) var progress: Double?
    private var task: Task<Void, Never>?
    private var shareDirectory: URL?

    func start(_ tracks: [Track], library: LibraryController) {
        guard !tracks.isEmpty, task == nil, share == nil, shareDirectory == nil else { return }
        progress = 0
        task = Task { [weak self] in
            guard let self else { return }
            defer { self.progress = nil; self.task = nil }
            do {
                let directory = try Self.makeDirectory()
                var retained = false
                defer { if !retained { try? FileManager.default.removeItem(at: directory) } }
                var urls: [URL] = []
                var failures: [String] = []
                for (index, track) in tracks.enumerated() {
                    try Task.checkCancellation()
                    do {
                        let (source, ext) = try await library.exportAudio(track)
                        defer { try? FileManager.default.removeItem(at: source) }
                        try Task.checkCancellation()
                        let stem = Self.safeName([track.artist, track.name].filter { !$0.isEmpty }.joined(separator: " - "))
                        let suffix = String(ext.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(12))
                        let name = tracks.count > 1 ? "\(index + 1) - \(stem)" : stem
                        let target = directory.appendingPathComponent(name).appendingPathExtension(suffix.isEmpty ? "audio" : suffix)
                        try FileManager.default.moveItem(at: source, to: target)
                        urls.append(target)
                    } catch {
                        try Task.checkCancellation()
                        failures.append(error.localizedDescription)
                    }
                    self.progress = Double(index + 1) / Double(tracks.count)
                }
                try Task.checkCancellation()
                guard !urls.isEmpty else {
                    library.message = failures.first ?? "没有可以导出的音频"
                    return
                }
                if !failures.isEmpty {
                    library.message = "已准备 \(urls.count) 个文件，有 \(failures.count) 个文件未能导出。\n\(failures[0])"
                }
                self.shareDirectory = directory
                self.share = Payload(urls: urls)
                retained = true
            } catch {
                if !Task.isCancelled { library.message = error.localizedDescription }
            }
        }
    }

    func cancel() { task?.cancel() }

    func backup(_ library: LibraryController) {
        guard task == nil, share == nil, shareDirectory == nil else { return }
        do {
            library.saveCheckpoint()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(library.state)
            let directory = try Self.makeDirectory()
            let date = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash))
            let url = directory.appendingPathComponent("JR-Music-\(date).json")
            do { try data.write(to: url, options: .atomic) }
            catch { try? FileManager.default.removeItem(at: directory); throw error }
            shareDirectory = directory
            share = Payload(urls: [url])
        } catch {
            library.message = error.localizedDescription
        }
    }

    func dismissShare(id: Payload.ID) {
        guard share?.id == id else { return }
        share = nil
    }

    func clearShare() {
        share = nil
        if let shareDirectory { try? FileManager.default.removeItem(at: shareDirectory) }
        shareDirectory = nil
    }

    private static func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jr-export-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private static func safeName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = name.components(separatedBy: invalid).joined(separator: "_").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let bounded = String(decoding: cleaned.utf8.prefix(140), as: UTF8.self)
        return bounded.isEmpty ? "Music" : bounded
    }
}

struct MusicShareView: UIViewControllerRepresentable {
    let urls: [URL]
    let completion: @MainActor () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            Task { @MainActor in completion() }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
