import Foundation
import UIKit

extension VibeSettings {
    /// The model Andrew picked in Settings, Local model. Default: Qwen2.5-Coder 7B abliterated.
    static var localModelChoice: VibeLocalModelChoice {
        get {
            guard let raw = UserDefaults.standard.string(forKey: VibeLocalModelCatalog.modelKey),
                  let value = VibeLocalModelChoice(rawValue: raw) else { return VibeLocalModelCatalog.defaultChoice }
            return value
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: VibeLocalModelCatalog.modelKey) }
    }

    /// Metal GPU or CPU only. Default: Metal GPU.
    static var localBackend: VibeLocalBackend {
        get {
            guard let raw = UserDefaults.standard.string(forKey: VibeLocalModelCatalog.backendKey),
                  let value = VibeLocalBackend(rawValue: raw) else { return VibeLocalModelCatalog.defaultBackend }
            return value
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: VibeLocalModelCatalog.backendKey) }
    }

    /// Storage-heavy mode keeps RAM low while the Mac runs: CPU only, smaller context,
    /// the model unloads between turns, and the weights stay memory mapped on storage.
    static var localStorageHeavy: Bool {
        get { UserDefaults.standard.bool(forKey: VibeLocalModelCatalog.storageHeavyKey) }
        set { UserDefaults.standard.set(newValue, forKey: VibeLocalModelCatalog.storageHeavyKey) }
    }
}

/// Model files live in the app's private Application Support folder. The agent's brain is
/// always the local file chosen here. No cloud model is used.
enum VibeLocalModelStore {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DeveloperOS/Models", isDirectory: true)
    }

    static var importedURL: URL { folder.appendingPathComponent("imported.gguf") }

    static func fileURL(for choice: VibeLocalModelChoice) -> URL {
        folder.appendingPathComponent(choice.fileName)
    }

    static var importedName: String {
        let name = UserDefaults.standard.string(forKey: VibeLocalModelCatalog.importedNameKey) ?? ""
        return name.isEmpty ? "imported.gguf" : name
    }

    static var importedSize: Int64 {
        let stored = Int64(UserDefaults.standard.double(forKey: VibeLocalModelCatalog.importedSizeKey))
        if stored > 0 { return stored }
        return fileSize(importedURL)
    }

    static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    /// A usable model file starts with the letters GGUF and is not empty.
    static func looksLikeGGUF(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 4)) ?? Data()
        return head == Data([0x47, 0x47, 0x55, 0x46])
    }

    static func isUsable(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        return fileSize(url) > 1_000_000 && looksLikeGGUF(url)
    }

    static func isDownloaded(_ choice: VibeLocalModelChoice) -> Bool {
        isUsable(fileURL(for: choice))
    }

    static var hasImported: Bool { isUsable(importedURL) }

    static var hasAnyModelFile: Bool {
        hasImported || isDownloaded(.qwen7b) || isDownloaded(.qwen14b)
    }

    /// The file the agent loads right now: an imported GGUF file wins, else the chosen download.
    static var readyFileURL: URL? {
        if hasImported { return importedURL }
        let choice = VibeSettings.localModelChoice
        let url = fileURL(for: choice)
        return isUsable(url) ? url : nil
    }

    static var isReady: Bool { readyFileURL != nil }

    static var readyName: String {
        if hasImported { return importedName }
        if isReady { return VibeSettings.localModelChoice.title }
        return ""
    }

    static var readySizeText: String {
        guard let url = readyFileURL else { return "" }
        return ByteCountFormatter.string(fromByteCount: fileSize(url), countStyle: .file)
    }

    static var totalModelBytes: Int64 {
        var total: Int64 = 0
        if hasImported { total += fileSize(importedURL) }
        for choice in VibeLocalModelChoice.allCases where isDownloaded(choice) {
            total += fileSize(fileURL(for: choice))
        }
        return total
    }

    /// One plain sentence about the model for VoiceOver.
    static var summaryText: String {
        if let url = readyFileURL {
            let size = ByteCountFormatter.string(fromByteCount: fileSize(url), countStyle: .file)
            return "Ready: \(readyName), \(size)."
        }
        return "Not downloaded."
    }

    static var statusText: String {
        if isReady { return "Ready. \(readyName), \(readySizeText)." }
        return "Not downloaded."
    }

    static var advice: String {
        "The model file lives in this app's private storage on this iPhone. It is loaded with memory mapping, so the OS can keep unused parts on storage while the Mac uses RAM. Storage-heavy mode uses the CPU only, a smaller context and unloads the model between turns. No agent turn uses a cloud model or the internet."
    }

    /// The engine choice in effect. Storage-heavy mode always uses the CPU.
    static var effectiveBackend: VibeLocalBackend {
        VibeSettings.localStorageHeavy ? .cpu : VibeSettings.localBackend
    }

    static var contextSize: Int {
        VibeSettings.localStorageHeavy ? VibeLocalModelCatalog.storageHeavyContextSize : VibeLocalModelCatalog.gpuContextSize
    }

    static func freeSpaceBytes() -> Int64 {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        if let values = try? base.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let available = values.volumeAvailableCapacityForImportantUsage {
            return Int64(available)
        }
        if let values = try? base.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let available = values.volumeAvailableCapacity {
            return Int64(available)
        }
        return 0
    }

    /// Copies a GGUF file picked in Files into the app's private storage.
    static func importFile(from source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appendingPathComponent("import.tmp")
        try? fm.removeItem(at: temp)
        try fm.copyItem(at: source, to: temp)
        let size = fileSize(temp)
        guard size > 1_000_000, looksLikeGGUF(temp) else {
            try? fm.removeItem(at: temp)
            throw NSError(domain: "DeveloperOS", code: 20, userInfo: [NSLocalizedDescriptionKey: "That file is not a usable GGUF model. Pick a GGUF model file, for example a Qwen2.5-Coder abliterated file."])
        }
        if fm.fileExists(atPath: importedURL.path) { try fm.removeItem(at: importedURL) }
        try fm.moveItem(at: temp, to: importedURL)
        UserDefaults.standard.set(source.lastPathComponent, forKey: VibeLocalModelCatalog.importedNameKey)
        UserDefaults.standard.set(Double(size), forKey: VibeLocalModelCatalog.importedSizeKey)
        VibeLocalModelRunner.shared.unload()
    }

    /// Deletes every model file from this iPhone and frees the space.
    static func removeAll() {
        let fm = FileManager.default
        try? fm.removeItem(at: importedURL)
        for choice in VibeLocalModelChoice.allCases {
            try? fm.removeItem(at: fileURL(for: choice))
        }
        try? fm.removeItem(at: folder.appendingPathComponent("import.tmp"))
        UserDefaults.standard.removeObject(forKey: VibeLocalModelCatalog.importedNameKey)
        UserDefaults.standard.removeObject(forKey: VibeLocalModelCatalog.importedSizeKey)
        VibeLocalModelRunner.shared.unload()
    }
}

/// Downloads a GGUF model from Hugging Face inside the app, with plain progress lines and
/// spoken milestones. One download runs at a time. The app stays awake while it runs.
final class VibeLocalModelDownloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = VibeLocalModelDownloader()

    @Published private(set) var downloading = false
    @Published private(set) var choice: VibeLocalModelChoice?
    @Published private(set) var progress: Double = 0
    @Published private(set) var statusLine = ""

    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var finished = false
    private var cancelling = false
    private let milestones = [10, 25, 50, 75, 90]
    private var milestoneIndex = 0

    private override init() {
        super.init()
    }

    /// Starts a download. Returns nil when it started, or a plain line that says why it did not.
    func start(_ choice: VibeLocalModelChoice) -> String? {
        guard !downloading else { return "A model download is already running." }
        guard let url = choice.downloadURL else { return "The model address is not valid." }
        let free = VibeLocalModelStore.freeSpaceBytes()
        if free > 0, free < choice.approxBytes + 1_000_000_000 {
            let needBytes = choice.approxBytes + 1_500_000_000 - free
            let need = ByteCountFormatter.string(fromByteCount: max(1, needBytes), countStyle: .file)
            return "Not enough free space. Free about \(need) more on this iPhone, then try again."
        }
        self.choice = choice
        downloading = true
        finished = false
        cancelling = false
        progress = 0
        milestoneIndex = 0
        statusLine = "Downloading \(choice.title). Starting. \(choice.sizeText)."
        UIApplication.shared.isIdleTimerDisabled = true
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 7200
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let newSession = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        session = newSession
        let newTask = newSession.downloadTask(with: url)
        task = newTask
        newTask.resume()
        UIAccessibility.post(notification: .announcement, argument: "Downloading \(choice.title). \(choice.spokenSize).")
        return nil
    }

    func cancel() {
        guard downloading else { return }
        cancelling = true
        task?.cancel()
        finish(line: "Download cancelled. The model was not saved.", announce: true)
    }

    private func finish(line: String, announce: Bool) {
        guard !finished else { return }
        finished = true
        downloading = false
        statusLine = line
        progress = 0
        task = nil
        session?.invalidateAndCancel()
        session = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if announce { UIAccessibility.post(notification: .announcement, argument: line) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard downloading, !cancelling, let choice else { return }
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : choice.approxBytes
        let fraction = min(0.999, max(0, Double(totalBytesWritten) / Double(max(1, total))))
        progress = fraction
        let percent = Int(fraction * 100)
        let written = ByteCountFormatter.string(fromByteCount: totalBytesWritten, countStyle: .file)
        statusLine = "Downloading. \(percent) percent. \(written) of \(choice.sizeText)."
        if milestoneIndex < milestones.count, percent >= milestones[milestoneIndex] {
            let mark = milestones[milestoneIndex]
            milestoneIndex += 1
            UIAccessibility.post(notification: .announcement, argument: "Downloading the model. \(mark) percent done.")
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard downloading, !cancelling, let choice else { return }
        let fm = FileManager.default
        let dest = VibeLocalModelStore.fileURL(for: choice)
        do {
            try fm.createDirectory(at: VibeLocalModelStore.folder, withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: location, to: dest)
            guard VibeLocalModelStore.isUsable(dest) else {
                try? fm.removeItem(at: dest)
                finish(line: "The download finished, but the file is not a usable GGUF model. Try again, or import a GGUF file from Files.", announce: true)
                return
            }
            let done = "Download finished. \(choice.title) is ready. \(choice.sizeText)."
            finish(line: done, announce: true)
        } catch {
            finish(line: "The model file could not be saved: \(error.localizedDescription)", announce: true)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard downloading, !cancelling else { return }
        if let error {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
                finish(line: "Download cancelled. The model was not saved.", announce: true)
                return
            }
            finish(line: "The download failed: \(error.localizedDescription) Check the internet connection and try again.", announce: true)
        } else if !finished {
            finish(line: "The download ended but no model file was saved. Try again.", announce: true)
        }
    }
}
