import Foundation
import SwiftUI
import UIKit

/// One file in the iPad vault, as the web page on the iPad reports it (1.3.0).
struct VaultEntry: Codable, Equatable, Identifiable {
    var id: String { path }
    let path: String
    let size: Int64
    let hash: String
    let kind: String
    let name: String
    let date: Double

    var displayName: String {
        let base = (path as NSString).lastPathComponent
        return base.isEmpty ? path : base
    }
}

/// A file the iPhone hands to the page to store in the iPad vault.
struct VaultOutFile: Codable, Equatable, Identifiable {
    var id: String { "\(job)-\(index)" }
    let job: String
    let index: Int
    let path: String
    let size: Int64
    let hash: String
}

/// A file the page must send back from the iPad vault to the iPhone.
struct VaultBackFile: Codable, Equatable, Identifiable {
    var id: String { "\(job)-\(index)" }
    let job: String
    let index: Int
    let path: String
    let size: Int64
    let hash: String
}

struct VaultJobFile: Codable, Equatable {
    let path: String
    let size: Int64
    let hash: String
    var stored: Bool
    var dest: String?
}

struct VaultJob: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    /// "move": iPhone to iPad vault. "back": iPad vault to iPhone.
    let mode: String
    /// The local file or folder to remove after a verified move.
    let sourcePath: String
    var files: [VaultJobFile]
}

/// Something on this iPhone Andrew can move to the iPad vault.
struct VaultSource: Identifiable {
    let id: String
    let name: String
    let detail: String
    let url: URL
    let vaultPath: String
    let isDirectory: Bool
    let kind: String
}

/// The iPad vault (1.3.0). The files live on the iPad in Safari's storage for the web remote
/// page. The page can upload, download and list them. This side queues moves and brings back,
/// checks every copy by size and checksum, and only then removes the iPhone copy.
@MainActor
final class VibeVault: ObservableObject {
    static let shared = VibeVault()

    @Published private(set) var entries: [VaultEntry] = []
    @Published private(set) var jobs: [VaultJob] = []
    @Published private(set) var quota: Int64 = 0
    @Published private(set) var usage: Int64 = 0
    @Published private(set) var pageSeenAt: Date?
    @Published private(set) var note: String?

    private init() {
        load()
    }

    // MARK: Storage on this iPhone for the vault state and part files

    nonisolated static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DeveloperOS/Vault", isDirectory: true)
    }
    nonisolated static var stateFile: URL { folder.appendingPathComponent("state.json") }
    nonisolated static var tempFolder: URL { folder.appendingPathComponent("tmp", isDirectory: true) }

    private struct Saved: Codable {
        var entries: [VaultEntry]
        var quota: Int64
        var usage: Int64
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.stateFile),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        entries = saved.entries
        quota = saved.quota
        usage = saved.usage
    }

    private func save() {
        let saved = Saved(entries: entries, quota: quota, usage: usage)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try? data.write(to: Self.stateFile, options: .atomic)
    }

    // MARK: Plain words for space and state

    nonisolated static func iphoneFree() -> Int64 {
        let free = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        return Int64(clamping: free)
    }

    var iphoneFreeLine: String { "On this iPhone: \(ByteText.string(Self.iphoneFree())) free." }

    var ipadFree: Int64 { max(0, quota - usage) }

    var ipadFreeLine: String {
        guard quota > 0 else {
            return "On the iPad page: free space is not known yet. Open the web remote page in Safari on the iPad."
        }
        return "On the iPad page: about \(ByteText.string(ipadFree)) free for the vault."
    }

    var vaultLine: String {
        let bytes = entries.reduce(Int64(0)) { $0 + $1.size }
        if entries.isEmpty { return "The iPad vault is empty." }
        return "The iPad vault holds \(entries.count) file\(entries.count == 1 ? "" : "s"), \(ByteText.string(bytes))."
    }

    var pageOnline: Bool {
        guard let pageSeenAt else { return false }
        return Date().timeIntervalSince(pageSeenAt) < 14
    }

    var pageLine: String {
        if !VibeWebRemote.shared.running { return "Turn on the web remote first. The iPad vault works through the web page." }
        return pageOnline
            ? "The iPad page is open. Moves and bring backs run while it stays open in Safari."
            : "Open the web remote page in Safari on the iPad so it can reach the vault."
    }

    var outFiles: [VaultOutFile] {
        var list: [VaultOutFile] = []
        for job in jobs where job.mode == "move" {
            for (index, file) in job.files.enumerated() where !file.stored {
                list.append(VaultOutFile(job: job.id, index: index, path: file.path, size: file.size, hash: file.hash))
            }
        }
        return list
    }

    var backFiles: [VaultBackFile] {
        var list: [VaultBackFile] = []
        for job in jobs where job.mode == "back" {
            for (index, file) in job.files.enumerated() where !file.stored {
                list.append(VaultBackFile(job: job.id, index: index, path: file.path, size: file.size, hash: file.hash))
            }
        }
        return list
    }

    // MARK: Sources on this iPhone

    /// Files and folders in the shared folder, plus the saved Mac snapshots.
    static func sources() -> [VaultSource] {
        var list: [VaultSource] = []
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey]
        let shared = (try? fm.contentsOfDirectory(at: Sharing.folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        for url in shared.sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }) {
            let values = try? url.resourceValues(forKeys: keys)
            let isDir = values?.isDirectory ?? false
            let name = url.lastPathComponent
            let lower = name.lowercased()
            if isDir {
                list.append(VaultSource(id: "shared-\(name)", name: name, detail: "Project folder", url: url,
                                        vaultPath: "Shared/\(name)", isDirectory: true, kind: "shared"))
            } else if lower.hasSuffix(".ipa") || lower.hasSuffix(".tipa") {
                list.append(VaultSource(id: "shared-\(name)", name: name, detail: "Built IPA", url: url,
                                        vaultPath: "Shared/\(name)", isDirectory: false, kind: "shared"))
            } else {
                list.append(VaultSource(id: "shared-\(name)", name: name, detail: "Shared file", url: url,
                                        vaultPath: "Shared/\(name)", isDirectory: false, kind: "shared"))
            }
        }
        for mac in Machines.shared.all {
            let url = InstantResume.file(for: mac)
            guard fm.fileExists(atPath: url.path) else { continue }
            list.append(VaultSource(id: "snapshot-\(mac.id.uuidString)", name: "\(mac.name) snapshot", detail: "Saved Mac snapshot",
                                    url: url, vaultPath: "Snapshots/\(mac.id.uuidString)/resume.hsnap", isDirectory: false, kind: "snapshot"))
        }
        return list
    }

    /// True when the vault holds this item, or any file inside this folder.
    func inVault(_ source: VaultSource) -> Bool {
        let prefix = source.isDirectory ? source.vaultPath + "/" : source.vaultPath
        if source.isDirectory { return entries.contains { $0.path.hasPrefix(prefix) } }
        return entries.contains { $0.path == prefix }
    }

    func entries(prefix: String) -> [VaultEntry] {
        entries.filter { $0.path == prefix || $0.path.hasPrefix(prefix + "/") }
    }

    // MARK: Checksums

    /// FNV-1a, 32 bit, as 8 hex digits. Simple enough for the page to compute without HTTPS.
    nonisolated static func fnv1a(data: Data) -> String {
        var h: UInt32 = 2166136261
        data.withUnsafeBytes { (ptr: UnsafeRawBufferPointer) in
            for b in ptr { h = (h ^ UInt32(b)) &* 16777619 }
        }
        return String(format: "%08x", h)
    }

    nonisolated static func fnv1a(url: URL) -> (size: Int64, hash: String)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var h: UInt32 = 2166136261
        var size: Int64 = 0
        while true {
            let chunk = (try? handle.read(upToCount: 262144)) ?? nil
            guard let chunk, !chunk.isEmpty else { break }
            size += Int64(chunk.count)
            chunk.withUnsafeBytes { (ptr: UnsafeRawBufferPointer) in
                for b in ptr { h = (h ^ UInt32(b)) &* 16777619 }
            }
        }
        return (size, String(format: "%08x", h))
    }

    /// Where a vault path goes when it comes back to this iPhone.
    nonisolated static func destURL(forVaultPath path: String) -> URL? {
        if path.hasPrefix("Shared/") {
            let rel = String(path.dropFirst("Shared/".count))
            guard !rel.isEmpty, !rel.contains("..") else { return nil }
            return Sharing.folder.appendingPathComponent(rel)
        }
        if path.hasPrefix("Snapshots/") {
            let parts = path.split(separator: "/")
            guard parts.count == 3, let uuid = UUID(uuidString: String(parts[1])) else { return nil }
            return Machines.directory(for: uuid).appendingPathComponent(String(parts[2]))
        }
        if path.hasPrefix("Uploads/") {
            let rel = String(path.dropFirst("Uploads/".count))
            guard !rel.isEmpty, !rel.contains("..") else { return nil }
            return Sharing.folder.appendingPathComponent((rel as NSString).lastPathComponent)
        }
        return nil
    }

    // MARK: Move to the iPad vault

    /// Queues a move of a shared file, a project folder, a built IPA or a snapshot to the iPad
    /// vault. The iPhone copy is removed only after the page stored it and the checksum matched.
    func moveToVault(_ source: VaultSource) {
        guard VibeWebRemote.shared.running, pageOnline else {
            let line = VibeWebRemote.shared.running
                ? "Open the web remote page in Safari on the iPad first, then try the move again."
                : "Turn on the web remote first. Then open its page in Safari on the iPad."
            note = line
            VibeSession.shared.vaultNote(line)
            return
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.url.path) else {
            let line = "\(source.name) is not on this iPhone any more."
            note = line
            VibeSession.shared.vaultNote(line)
            return
        }
        var files: [(url: URL, vaultPath: String)] = []
        var isDir: ObjCBool = false
        fm.fileExists(atPath: source.url.path, isDirectory: &isDir)
        if isDir.boolValue {
            let base = source.url
            guard let list = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else {
                return
            }
            let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
            for case let url as URL in list {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
                let rel = String(url.path.dropFirst(prefix.count))
                guard !rel.isEmpty, !rel.contains("..") else { continue }
                files.append((url, source.vaultPath + "/" + rel))
            }
        } else {
            files.append((source.url, source.vaultPath))
        }
        guard !files.isEmpty else {
            let line = "There are no files to move in \(source.name)."
            note = line
            VibeSession.shared.vaultNote(line)
            return
        }
        let existing = Set(entries.map(\.path) + outFiles.map(\.path))
        if let clash = files.first(where: { existing.contains($0.vaultPath) }) {
            let line = "The iPad vault already has \(clash.vaultPath). Bring that copy back first, or move it out of the vault."
            note = line
            VibeSession.shared.vaultNote(line)
            return
        }
        note = "Getting \(source.name) ready to move. This iPhone has \(ByteText.string(Self.iphoneFree())) free."
        VibeSession.shared.vaultNote("Moving \(source.name) to the iPad vault. Keep the web remote page open in Safari on the iPad until it finishes.")
        let listToCheck = files
        Task { [weak self] in
            let checked: [(path: String, size: Int64, hash: String)] = await Task.detached(priority: .utility) {
                listToCheck.compactMap { item in
                    guard let info = Self.fnv1a(url: item.url) else { return nil }
                    return (item.vaultPath, info.size, info.hash)
                }
            }.value
            guard let self else { return }
            guard checked.count == listToCheck.count else {
                let line = "I could not read every file in \(source.name) to move it."
                self.note = line
                VibeSession.shared.vaultNote(line)
                return
            }
            let job = VaultJob(id: UUID().uuidString, name: source.name, mode: "move", sourcePath: source.url.path,
                               files: checked.map { VaultJobFile(path: $0.path, size: $0.size, hash: $0.hash, stored: false, dest: nil) })
            self.jobs.append(job)
            self.note = "Waiting for the iPad page to store \(source.name)."
        }
    }

    // MARK: Bring back from the iPad vault

    /// Queues a bring back of every vault file under this path prefix (a single file, or all
    /// files of a folder). The page sends the bytes; the iPhone checks them and places them back.
    func bringBack(_ source: VaultSource) {
        bringBack(prefix: source.vaultPath, name: source.name)
    }

    func bringBack(prefix: String, name: String) {
        guard VibeWebRemote.shared.running, pageOnline else {
            let line = VibeWebRemote.shared.running
                ? "Open the web remote page in Safari on the iPad first, then try again."
                : "Turn on the web remote first. Then open its page in Safari on the iPad."
            note = line
            VibeSession.shared.vaultNote(line)
            return
        }
        let wanted = entries(prefix: prefix)
        guard !wanted.isEmpty else {
            let line = "The iPad vault does not have \(name)."
            note = line
            VibeSession.shared.vaultNote(line)
            return
        }
        var files: [VaultJobFile] = []
        for entry in wanted {
            guard let dest = Self.destURL(forVaultPath: entry.path) else {
                let line = "I do not know where to put \(entry.path) on this iPhone."
                note = line
                VibeSession.shared.vaultNote(line)
                return
            }
            files.append(VaultJobFile(path: entry.path, size: entry.size, hash: entry.hash, stored: false, dest: dest.path))
        }
        let backed = Set(backFiles.map(\.path))
        files = files.filter { !backed.contains($0.path) }
        guard !files.isEmpty else {
            VibeSession.shared.vaultNote("\(name) is already coming back from the iPad vault.")
            return
        }
        let job = VaultJob(id: UUID().uuidString, name: name, mode: "back", sourcePath: "", files: files)
        jobs.append(job)
        note = "Bringing \(name) back from the iPad vault. Keep the page open in Safari on the iPad until it finishes."
        VibeSession.shared.vaultNote("Bringing \(name) back from the iPad vault. Keep the web remote page open in Safari on the iPad until it finishes.")
    }

    // MARK: The page reports its vault, and answers moves

    func report(json: [String: Any]) {
        let rawFiles = (json["files"] as? [[String: Any]]) ?? []
        var list: [VaultEntry] = []
        for raw in rawFiles {
            guard let path = raw["path"] as? String, !path.isEmpty, !path.contains("..") else { continue }
            let size = (raw["size"] as? NSNumber)?.int64Value ?? 0
            let hash = (raw["hash"] as? String) ?? ""
            let kind = (raw["kind"] as? String) ?? "shared"
            let name = (raw["name"] as? String) ?? (path as NSString).lastPathComponent
            let date = (raw["date"] as? NSNumber)?.doubleValue ?? 0
            list.append(VaultEntry(path: path, size: size, hash: hash, kind: kind, name: name, date: date))
        }
        entries = list.sorted { $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending }
        quota = (json["quota"] as? NSNumber)?.int64Value ?? 0
        usage = (json["usage"] as? NSNumber)?.int64Value ?? 0
        pageSeenAt = Date()
        save()
    }

    func outFile(job id: String, index: Int) -> (url: URL, size: Int64)? {
        guard let job = jobs.first(where: { $0.id == id && $0.mode == "move" }),
              index >= 0, index < job.files.count, !job.files[index].stored else { return nil }
        let file = job.files[index]
        // Map the vault path back to the iPhone file: source is either a file or a folder.
        let source = URL(fileURLWithPath: job.sourcePath)
        let url: URL
        if file.path == source.path || file.path.hasPrefix("Snapshots/") {
            url = source
        } else {
            let base = source.lastPathComponent
            let marker = "/" + base + "/"
            if let range = file.path.range(of: marker) {
                let rel = String(file.path[range.upperBound...])
                url = source.appendingPathComponent(rel)
            } else {
                url = source
            }
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (url, file.size)
    }

    /// The page says it stored a file. Check the size and checksum, then mark it stored; when
    /// every file of a move is stored, remove the iPhone copy so space is freed.
    func completeOut(job id: String, index: Int, size: Int64, hash: String) -> Bool {
        guard let jobIndex = jobs.firstIndex(where: { $0.id == id && $0.mode == "move" }),
              index >= 0, index < jobs[jobIndex].files.count else { return false }
        let file = jobs[jobIndex].files[index]
        guard size == file.size, hash.lowercased() == file.hash.lowercased() else { return false }
        jobs[jobIndex].files[index].stored = true
        if jobs[jobIndex].files.allSatisfy(\.stored) {
            let job = jobs.remove(at: jobIndex)
            let fm = FileManager.default
            let source = URL(fileURLWithPath: job.sourcePath)
            try? fm.removeItem(at: source)
            let line = "Moved \(job.name) to the iPad vault and checked the copy. The iPhone copy is removed. \(iphoneFreeLine)"
            note = line
            VibeSession.shared.vaultNote(line)
            VibeSession.shared.refreshBuiltIPA()
        } else {
            let stored = jobs[jobIndex].files.filter(\.stored).count
            note = "Stored \(stored) of \(jobs[jobIndex].files.count) files for \(jobs[jobIndex].name) in the iPad vault."
        }
        return true
    }

    func failBack(job id: String, index: Int, why: String) {
        guard let jobIndex = jobs.firstIndex(where: { $0.id == id && $0.mode == "back" }),
              index >= 0, index < jobs[jobIndex].files.count else { return }
        let file = jobs[jobIndex].files[index]
        jobs[jobIndex].files[index].stored = true
        let line = "Could not bring \(file.path) back from the iPad vault: \(why)"
        note = line
        VibeSession.shared.vaultNote(line)
        if jobs[jobIndex].files.allSatisfy(\.stored) { jobs.remove(at: jobIndex) }
    }

    struct BackTarget {
        let size: Int64
        let hash: String
        let dest: String
        let name: String
    }

    func backTarget(job id: String, index: Int) -> BackTarget? {
        guard let job = jobs.first(where: { $0.id == id && $0.mode == "back" }),
              index >= 0, index < job.files.count, !job.files[index].stored else { return nil }
        let file = job.files[index]
        return BackTarget(size: file.size, hash: file.hash, dest: file.dest ?? "", name: job.name)
    }

    /// One chunk of a file coming back from the iPad. Writes it to a part file; on the last
    /// chunk checks the size and checksum, then puts the file in its place on the iPhone.
    func receiveChunk(job id: String, index: Int, offset: Int64, data: Data) async -> [String: Any] {
        guard let target = backTarget(job: id, index: index) else { return ["ok": false, "error": "gone"] }
        let total = offset + Int64(data.count)
        guard offset >= 0, total <= target.size else { return ["ok": false, "error": "size"] }
        let folder = Self.tempFolder
        let part = folder.appendingPathComponent("\(id)-\(index).part")
        let result: (ok: Bool, done: Bool, error: String) = await Task.detached(priority: .utility) {
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                if offset == 0 {
                    try? fm.removeItem(at: part)
                    FileManager.default.createFile(atPath: part.path, contents: nil)
                }
                let handle = try FileHandle(forWritingTo: part)
                defer { try? handle.close() }
                let current = Int64((try? handle.seekToEnd()) ?? 0)
                guard current == offset else { return (false, false, "offset") }
                try handle.write(contentsOf: data)
                if total < target.size { return (true, false, "") }
                guard let info = Self.fnv1a(url: part) else { return (false, false, "read") }
                guard info.size == target.size, info.hash.lowercased() == target.hash.lowercased() else {
                    try? fm.removeItem(at: part)
                    return (false, false, "checksum")
                }
                let dest = URL(fileURLWithPath: target.dest)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                try fm.moveItem(at: part, to: dest)
                return (true, true, "")
            } catch {
                return (false, false, "write")
            }
        }.value
        guard result.ok else {
            if result.error == "checksum" || result.error == "write" {
                failBack(job: id, index: index, why: result.error == "checksum" ? "the checksum did not match." : "the file could not be written.")
            }
            return ["ok": false, "error": result.error]
        }
        if result.done {
            finishBack(job: id, index: index)
            return ["ok": true, "done": true]
        }
        return ["ok": true, "done": false]
    }

    private func finishBack(job id: String, index: Int) {
        guard let jobIndex = jobs.firstIndex(where: { $0.id == id && $0.mode == "back" }),
              index >= 0, index < jobs[jobIndex].files.count else { return }
        jobs[jobIndex].files[index].stored = true
        if jobs[jobIndex].files.allSatisfy(\.stored) {
            let job = jobs.remove(at: jobIndex)
            let line = "Brought \(job.name) back from the iPad vault and checked the copy. \(iphoneFreeLine)"
            note = line
            VibeSession.shared.vaultNote(line)
            VibeSession.shared.refreshBuiltIPA()
        } else {
            let done = jobs[jobIndex].files.filter(\.stored).count
            note = "Brought back \(done) of \(jobs[jobIndex].files.count) files for \(jobs[jobIndex].name)."
        }
    }

    /// What the page reads at /vault.json.
    func json() -> [String: Any] {
        [
            "out": outFiles.map { ["job": $0.job, "index": $0.index, "path": $0.path, "size": $0.size, "hash": $0.hash] as [String: Any] },
            "back": backFiles.map { ["job": $0.job, "index": $0.index, "path": $0.path, "size": $0.size, "hash": $0.hash] as [String: Any] },
            "quota": quota,
            "usage": usage
        ]
    }
}
