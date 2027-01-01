import Foundation
import WebKit

/// WebKit is used only as an IndexedDB host; it never enters the native view hierarchy.
@MainActor
final class IndexedAudioStore {
    enum Failure: LocalizedError {
        case unavailable, missing, invalidChunk, empty, busy
        var errorDescription: String? {
            switch self {
            case .unavailable: return "IndexedDB 存储不可用"
            case .missing: return "找不到本地音频，请重新导入"
            case .invalidChunk: return "本地音频数据不完整"
            case .empty: return "不能导入空音频文件"
            case .busy: return "正在处理这首本地音乐，请稍后再试"
            }
        }
    }

    private static let origin = URL(string: "https://jr-music-storage.invalid/")!
    private static let chunkSize = 256 * 1024
    private let webView: WKWebView
    private var ready = false
    private var active = Set<String>()

    init(dataStore: WKWebsiteDataStore? = nil) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore ?? WKWebsiteDataStore.default()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        loadBridge()
    }

    private func loadBridge() {
        ready = false
        webView.loadHTMLString(Self.bootstrap, baseURL: Self.origin)
    }

    private func prepare() async throws {
        if ready { return }
        for _ in 0..<80 {
            try Task.checkCancellation()
            let result = try? await webView.evaluateJavaScript("typeof window.audioStore === 'function'")
            if result as? Bool == true {
                ready = true
                return
            }
            try await Task.sleep(for: .milliseconds(75))
        }
        throw Failure.unavailable
    }

    private func invoke(_ operation: String, id: String, fields: [String: Any] = [:]) async throws -> Any? {
        try await prepare()
        do {
            return try await webView.callAsyncJavaScript(
                "return await window.audioStore(operation, id, fields);",
                arguments: ["operation": operation, "id": id, "fields": fields],
                in: nil, contentWorld: .page
            )
        } catch let error as NSError where error.domain == WKError.errorDomain && error.code == WKError.Code.webContentProcessTerminated.rawValue {
            loadBridge()
            throw Failure.unavailable
        }
    }

    /// Commits the new generation only after all chunks have been written.
    func put(id: String, from url: URL) async throws {
        guard active.insert(id).inserted else { throw Failure.busy }
        defer { active.remove(id) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let generation = UUID().uuidString
        var count = 0
        do {
            _ = try await invoke("begin", id: id, fields: ["generation": generation])
            while let data = try file.read(upToCount: Self.chunkSize), !data.isEmpty {
                try Task.checkCancellation()
                _ = try await invoke("write", id: id, fields: ["generation": generation, "index": count, "data": data.base64EncodedString()])
                count += 1
            }
            guard count > 0 else { throw Failure.empty }
            try Task.checkCancellation()
            _ = try await invoke("commit", id: id, fields: ["generation": generation, "count": count])
        } catch {
            // Rollback ignores a committed generation if its acknowledgment was lost.
            _ = try? await invoke("rollback", id: id, fields: ["generation": generation])
            throw error
        }
    }

    /// The caller owns the returned temporary URL and should remove it when done.
    func materialize(id: String, extension ext: String) async throws -> URL {
        guard active.insert(id).inserted else { throw Failure.busy }
        defer { active.remove(id) }
        guard let manifest = try await invoke("info", id: id) as? [String: Any],
              let generation = manifest["generation"] as? String,
              let count = manifest["count"] as? Int, count > 0 else { throw Failure.missing }
        let suffix = ext.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.prefix(12)
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("jr-audio-" + UUID().uuidString)
        let url = base.appendingPathExtension(suffix.isEmpty ? "audio" : String(String.UnicodeScalarView(suffix)))
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw Failure.unavailable }
        do {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            for index in 0..<count {
                try Task.checkCancellation()
                guard let encoded = try await invoke("read", id: id, fields: ["generation": generation, "index": index]) as? String,
                      let data = Data(base64Encoded: encoded), !data.isEmpty else { throw Failure.invalidChunk }
                try file.write(contentsOf: data)
            }
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func delete(id: String) async throws {
        guard active.insert(id).inserted else { throw Failure.busy }
        defer { active.remove(id) }
        _ = try await invoke("delete", id: id)
    }

    private static let bootstrap = #"""
    <!doctype html><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
    <script>
    (() => {
        let dbPromise;
        function open() {
            if (!dbPromise) {
                dbPromise = new Promise((resolve, reject) => {
                    const request = indexedDB.open('JRMusicAudio', 1);
                    request.onupgradeneeded = () => {
                        const db = request.result;
                        db.createObjectStore('manifest');
                        db.createObjectStore('chunks');
                    };
                    request.onsuccess = () => resolve(request.result);
                    request.onerror = () => reject(request.error);
                    request.onblocked = () => reject(new Error('IndexedDB blocked'));
                }).catch(error => { dbPromise = undefined; throw error; });
            }
            return dbPromise;
        }
        const all = id => IDBKeyRange.bound([id], [id, []], false, true);
        const generationRange = (id, generation) => IDBKeyRange.bound([id, generation], [id, generation, []], false, true);
        function bytesToString(bytes) {
            let result = '';
            for (let i = 0; i < bytes.length; i += 8192) {
                result += String.fromCharCode(...bytes.subarray(i, i + 8192));
            }
            return btoa(result);
        }
        window.audioStore = async (op, id, fields) => {
            const db = await open();
            const {generation, index, data, count} = fields;
            return await new Promise((resolve, reject) => {
                const tx = db.transaction(['manifest', 'chunks'], op === 'info' || op === 'read' ? 'readonly' : 'readwrite');
                const manifest = tx.objectStore('manifest');
                const chunks = tx.objectStore('chunks');
                let result = true;
                tx.oncomplete = () => resolve(result);
                tx.onabort = () => reject(tx.error || new Error('IndexedDB transaction aborted'));
                if (op === 'write') {
                    chunks.put(Uint8Array.from(atob(data), ch => ch.charCodeAt(0)), [id, generation, index]);
                } else if (op === 'read') {
                    const get = chunks.get([id, generation, index]);
                    get.onsuccess = () => { result = get.result ? bytesToString(get.result) : null; };
                } else if (op === 'delete') {
                    manifest.delete(id);
                    chunks.delete(all(id));
                } else {
                    const get = manifest.get(id);
                    get.onsuccess = () => {
                        const current = get.result;
                        if (op === 'info') result = current || null;
                        else if (op === 'begin') {
                            // Remove interrupted writes for this ID without touching the committed version.
                            const cursor = chunks.openCursor(all(id));
                            cursor.onsuccess = () => {
                                const item = cursor.result;
                                if (!item) return;
                                if (item.key[1] !== current?.generation) item.delete();
                                item.continue();
                            };
                        } else if (op === 'commit') {
                            if (current && current.generation !== generation) chunks.delete(generationRange(id, current.generation));
                            manifest.put({generation, count}, id);
                        } else if (op === 'rollback') {
                            if (current?.generation !== generation) chunks.delete(generationRange(id, generation));
                        } else tx.abort();
                    };
                }
            });
        };
    })();
    </script>
    """#
}
