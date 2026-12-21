import Foundation

/// Plain errors from the local model engine. No prompt or password text is ever in a message.
enum VibeLocalModelError: LocalizedError {
    case notReady
    case busy
    case cancelled
    case loadFailed(String)
    case generateFailed(String)

    var spoken: String {
        switch self {
        case .notReady:
            return "No local model is ready on this iPhone. Download or import a model in Settings, Local model."
        case .busy:
            return "The local model is already answering. Wait for it to finish."
        case .cancelled:
            return "Stopped."
        case .loadFailed(let why):
            return "The local model could not start. \(why)"
        case .generateFailed(let why):
            return "The local model stopped. \(why)"
        }
    }

    var errorDescription: String? { spoken }
}

private final class VibeLlamaCallbackBox {
    let onToken: (String) -> Void
    let isCancelled: () -> Bool
    init(onToken: @escaping (String) -> Void, isCancelled: @escaping () -> Bool) {
        self.onToken = onToken
        self.isCancelled = isCancelled
    }
}

private func vibeLlamaTokenCallback(_ piece: UnsafePointer<CChar>?, _ ctx: UnsafeMutableRawPointer?) {
    guard let piece, let ctx else { return }
    let box = Unmanaged<VibeLlamaCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
    box.onToken(String(cString: piece))
}

private func vibeLlamaCancelCallback(_ ctx: UnsafeMutableRawPointer?) -> Bool {
    guard let ctx else { return false }
    return Unmanaged<VibeLlamaCallbackBox>.fromOpaque(ctx).takeUnretainedValue().isCancelled()
}

/// Runs the GGUF model with llama.cpp on this iPhone. One model stays loaded between turns
/// unless storage-heavy mode asks it to unload. Weights are always memory mapped.
final class VibeLocalModelRunner: @unchecked Sendable {
    static let shared = VibeLocalModelRunner()

    private let queue = DispatchQueue(label: "com.andrew.developeros.localmodel", qos: .userInitiated)
    private let stateLock = NSLock()
    private var handle: UnsafeMutableRawPointer?
    private var loadedPath = ""
    private var loadedGPU = false
    private var loadedCtx = 0
    private var busy = false
    private var cancelRequested = false

    private init() {}

    static func spoken(_ error: Error) -> String {
        if let e = error as? VibeLocalModelError { return e.spoken }
        return "The local model stopped with an error."
    }

    var isBusy: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return busy
    }

    var isLoaded: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return handle != nil
    }

    var statusLine: String {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard handle != nil else { return "Not loaded." }
        return loadedGPU ? "Loaded on the Metal GPU." : "Loaded on the CPU only."
    }

    /// Loads the model ahead of time, for example when the Test button is pressed.
    func prepare() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    _ = try self.loadLocked()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Frees the model and its working memory. Waits for a running generation to finish.
    func unload() {
        queue.async {
            self.stateLock.lock()
            let current = self.handle
            self.handle = nil
            self.loadedPath = ""
            self.loadedCtx = 0
            self.stateLock.unlock()
            if let current { vibe_llama_free(current) }
        }
    }

    /// In storage-heavy mode the model is unloaded after every turn so the Mac VM keeps RAM.
    func unloadIfStorageHeavy() {
        if VibeSettings.localStorageHeavy { unload() }
    }

    /// Stops the answer that is being written now. The model stays loaded.
    func cancel() {
        stateLock.lock()
        cancelRequested = true
        stateLock.unlock()
    }

    private func isCancelRequested() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cancelRequested
    }

    /// Generates an answer for one ChatML prompt. Runs off the main thread.
    func generate(prompt: String, maxTokens: Int, temperature: Float, onToken: @escaping (String) -> Void = { _ in }) async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            queue.async {
                self.stateLock.lock()
                if self.busy {
                    self.stateLock.unlock()
                    continuation.resume(throwing: VibeLocalModelError.busy)
                    return
                }
                self.busy = true
                self.cancelRequested = false
                self.stateLock.unlock()

                defer {
                    self.stateLock.lock()
                    self.busy = false
                    self.stateLock.unlock()
                }
                do {
                    let current = try self.loadLocked()
                    var err = [CChar](repeating: 0, count: 512)
                    _ = VibeLocalModelOutcome.shared.take()
                    let box = VibeLlamaCallbackBox(onToken: { piece in
                        VibeLocalModelOutcome.shared.append(piece)
                        onToken(piece)
                    }, isCancelled: { self.isCancelRequested() })
                    let boxPointer = Unmanaged.passUnretained(box).toOpaque()
                    let rc = prompt.withCString { cPrompt in
                        vibe_llama_generate(current, cPrompt, Int32(max(1, maxTokens)), temperature,
                                            vibeLlamaTokenCallback, vibeLlamaCancelCallback, boxPointer,
                                            &err, Int32(err.count))
                    }
                    if rc != 0 {
                        let why = String(cString: err)
                        continuation.resume(throwing: VibeLocalModelError.generateFailed(why.isEmpty ? "It gave no answer." : why))
                        return
                    }
                    continuation.resume(returning: VibeLocalModelOutcome.shared.take())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Must run on `queue`.
    private func loadLocked() throws -> UnsafeMutableRawPointer {
        guard let url = VibeLocalModelStore.readyFileURL else { throw VibeLocalModelError.notReady }
        let path = url.path
        let gpu = VibeLocalModelStore.effectiveBackend == .gpu
        let context = VibeLocalModelStore.contextSize
        stateLock.lock()
        if let current = handle, loadedPath == path, loadedGPU == gpu, loadedCtx == context {
            stateLock.unlock()
            return current
        }
        let old = handle
        handle = nil
        stateLock.unlock()
        if let old { vibe_llama_free(old) }

        var err = [CChar](repeating: 0, count: 512)
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let threads = Int32(max(2, min(6, cores - 1)))
        let loaded = path.withCString { cPath in
            vibe_llama_load(cPath, gpu ? 1 : 0, Int32(context), threads, &err, Int32(err.count))
        }
        guard let loaded else {
            let why = String(cString: err)
            throw VibeLocalModelError.loadFailed(why.isEmpty ? "The model file could not be loaded." : why)
        }
        stateLock.lock()
        handle = loaded
        loadedPath = path
        loadedGPU = gpu
        loadedCtx = context
        stateLock.unlock()
        return loaded
    }
}

/// Collects the answer text from the token callback. One generation runs at a time, guarded by
/// VibeLocalModelRunner's queue and busy flag.
private final class VibeLocalModelOutcome {
    static let shared = VibeLocalModelOutcome()
    private var text = ""
    private init() {}

    func append(_ piece: String) {
        if text.count < 200_000 { text += piece }
    }

    func take() -> String {
        let result = VibeLocalModelOutcome.shared.text
        text = ""
        return result
    }
}
