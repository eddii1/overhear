import Foundation

/// Finds or installs the speech model: NVIDIA Parakeet TDT 0.6B v3, CoreML INT8
/// (aufklarer/Parakeet-TDT-v3-CoreML-INT8-30s), the same files Anarlog runs.
///
/// Overhear keeps its own copy in Application Support, because ~/Library/Caches
/// may be purged. Install order:
/// 1. already in Overhear's folder: use it;
/// 2. Anarlog / speech-swift already downloaded it: clone that copy (APFS clone,
///    no extra disk space);
/// 3. otherwise download the pinned revision from Hugging Face (about 640 MB).
enum ModelLocator {
    static let repo = "aufklarer/Parakeet-TDT-v3-CoreML-INT8-30s"
    /// Pinned so a reinstall gets exactly the weights this app was tested with.
    static let revision = "8054d9f680cfa4c0012876ed71e854fb20dd563b"

    static let files = [
        "config.json",
        "vocab.json",
        "encoder.mlmodelc/coremldata.bin",
        "encoder.mlmodelc/model.mil",
        "encoder.mlmodelc/weights/weight.bin",
        "encoder.mlmodelc/analytics/coremldata.bin",
        "decoder.mlmodelc/coremldata.bin",
        "decoder.mlmodelc/model.mil",
        "decoder.mlmodelc/weights/weight.bin",
        "decoder.mlmodelc/analytics/coremldata.bin",
        "joint.mlmodelc/coremldata.bin",
        "joint.mlmodelc/model.mil",
        "joint.mlmodelc/weights/weight.bin",
        "joint.mlmodelc/analytics/coremldata.bin",
    ]

    static var directory: URL {
        let base: URL
        if let override = ProcessInfo.processInfo.environment["OVERHEAR_HOME"] {
            base = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Overhear", isDirectory: true)
        }
        return base.appendingPathComponent("Models/Parakeet-TDT-v3-CoreML-INT8-30s", isDirectory: true)
    }

    /// Where speech-swift (and so Anarlog) caches this model.
    static var speechSwiftCache: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("qwen3-speech/models/aufklarer/Parakeet-TDT-v3-CoreML-INT8-30s", isDirectory: true)
    }

    static func isComplete(_ dir: URL) -> Bool {
        files.allSatisfy { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }
    }

    static var isInstalled: Bool { isComplete(directory) }

    /// Returns the model directory, installing it first if needed. Blocking; call off the main thread.
    static func ensureInstalled(progress: ((String) -> Void)? = nil) throws -> URL {
        let dir = directory
        if isComplete(dir) { return dir }
        let fm = FileManager.default
        try fm.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staging = dir.deletingLastPathComponent().appendingPathComponent(".staging-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }

        if isComplete(speechSwiftCache) {
            progress?("Copying the speech model from Anarlog's cache")
            try fm.copyItem(at: speechSwiftCache, to: staging)
        } else {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            for (index, file) in files.enumerated() {
                progress?("Downloading the speech model (\(index + 1)/\(files.count))")
                let remote = URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(file)")!
                let target = staging.appendingPathComponent(file)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try download(remote, to: target)
            }
        }
        guard isComplete(staging) else { throw ModelError.incomplete }
        try? fm.removeItem(at: dir)
        try fm.moveItem(at: staging, to: dir)
        return dir
    }

    private static func download(_ remote: URL, to target: URL) throws {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<URL, Error> = .failure(ModelError.incomplete)
        let task = URLSession.shared.downloadTask(with: remote) { tmp, response, error in
            if let error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                result = .failure(ModelError.http(http.statusCode, remote.lastPathComponent))
            } else if let tmp {
                do {
                    try FileManager.default.moveItem(at: tmp, to: target)
                    result = .success(target)
                } catch {
                    result = .failure(error)
                }
            }
            semaphore.signal()
        }
        task.resume()
        semaphore.wait()
        _ = try result.get()
    }

    enum ModelError: Error, LocalizedError {
        case incomplete
        case http(Int, String)

        var errorDescription: String? {
            switch self {
            case .incomplete: return "The speech model files are incomplete."
            case .http(let code, let file): return "Downloading \(file) failed with HTTP \(code)."
            }
        }
    }
}
