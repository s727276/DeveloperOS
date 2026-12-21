import SwiftUI
import UIKit

/// What a running Mac shares with this device: the shared folder in Files, and the clipboard. The Mac mounts
/// the folder and follows the clipboard through a small helper (host/share.c, tools/henge-agent.m).
///
/// The Mac never mounts Documents/Shared. It mounts a private drop folder in Application Support. Finished
/// files move one way from that drop folder into Documents/Shared, where Files shows them. Nothing ever
/// moves from Documents back into the drop folder, so the agent cannot edit or delete files the user
/// already has in Documents.
enum Sharing {
    /// The Files-visible folder: On My iPhone > Developer OS > Shared.
    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Shared", isDirectory: true)
    }

    /// The private drop folder the Mac sees as ~/Henge. It is not in Documents.
    static var dropFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DeveloperOS/Drop", isDirectory: true)
    }

    static let setUpCommand = "curl -s http://10.0.2.4/.henge/install \u{7C} sh && curl -s http://10.0.2.4/.henge/vibe-install \u{7C} sh"
    /// Less background work and drawing in macOS (host/share.c, lighten_script), and back.
    static let lightenCommand = "curl -s http://10.0.2.4/.henge/lighten \u{7C} sh"
    static let unlightenCommand = "curl -s http://10.0.2.4/.henge/unlighten \u{7C} sh"

    /// Before a Mac starts.
    static func prepare() {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dropFolder, withIntermediateDirectories: true)
        // A Unix socket's path can't be long, so the short temporary folder.
        let socket = (NSTemporaryDirectory() as NSString).appendingPathComponent("s.sock")
        if let vibe = Bundle.main.path(forResource: "vibe-agent", ofType: "gz") {
            hv_share_set_vibe_agent(vibe)
        }
        hv_share_set_vibe_scripts(Bundle.main.path(forResource: "vibe-xcode-ios", ofType: "sh"),
                                  Bundle.main.path(forResource: "vibe-build-ios", ofType: "sh"),
                                  Bundle.main.path(forResource: "vibe-sign-ipa", ofType: "sh"))
        henge_vm_share(dropFolder.path, socket, Bundle.main.path(forResource: "henge-agent", ofType: "gz"))
    }

    /// Copies finished files one way from the private drop folder into Documents/Shared. Never copies
    /// from Documents/Shared back. Never overwrites or deletes a file already in Documents: if a name
    /// exists with different contents, the new copy gets a new name such as "Project 2.zip".
    @discardableResult
    static func syncDropToShared() -> [URL] {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dropFolder, withIntermediateDirectories: true)
        var copied: [URL] = []

        func uniqueDestination(_ wanted: URL) -> URL {
            let dir = wanted.deletingLastPathComponent()
            let ext = wanted.pathExtension
            let base = wanted.deletingPathExtension().lastPathComponent
            var n = 2
            while true {
                let candidate = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
                if !fm.fileExists(atPath: candidate.path) { return candidate }
                n += 1
                if n > 999 { return dir.appendingPathComponent("\(base) \(UUID().uuidString.prefix(6))\(ext.isEmpty ? "" : ".\(ext)")") }
            }
        }

        func syncDirectory(_ source: URL, _ destination: URL) {
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
            guard let items = try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: Array(keys), options: []) else { return }
            for item in items {
                let name = item.lastPathComponent
                // Skip hidden work files, temporary uploads and symlinks. Never follow a link out of the drop folder.
                guard !name.hasPrefix("."), !name.hasPrefix(".henge-put-") else { continue }
                let values = try? item.resourceValues(forKeys: keys)
                if values?.isSymbolicLink == true { continue }
                let wanted = destination.appendingPathComponent(name)
                if values?.isDirectory == true {
                    var destDir = wanted
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: destDir.path, isDirectory: &isDir) {
                        if !isDir.boolValue { destDir = uniqueDestination(wanted) }
                    }
                    if !fm.fileExists(atPath: destDir.path) {
                        do { try fm.createDirectory(at: destDir, withIntermediateDirectories: true) } catch { continue }
                    }
                    syncDirectory(item, destDir)
                } else {
                    var dest = wanted
                    if fm.fileExists(atPath: dest.path) {
                        var isDir: ObjCBool = false
                        _ = fm.fileExists(atPath: dest.path, isDirectory: &isDir)
                        if isDir.boolValue { continue }
                        if fm.contentsEqual(atPath: item.path, andPath: dest.path) { continue }
                        dest = uniqueDestination(wanted)
                    }
                    do {
                        try fm.copyItem(at: item, to: dest)
                        copied.append(dest)
                    } catch {
                        // A file still being written can fail to copy. It is tried again on the next sync.
                    }
                }
            }
        }

        syncDirectory(dropFolder, folder)
        return copied
    }

    /// The newest unsigned IPA in the Files-visible shared folder, if there is one.
    static func newestIPA() -> URL? {
        let fm = FileManager.default
        guard let list = fm.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return nil }
        var best: (URL, Date)?
        for case let url as URL in list {
            guard url.pathExtension.lowercased() == "ipa" else { continue }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if best == nil || date > best!.1 { best = (url, date) }
        }
        return best?.0
    }

    /// The helper asks the server for news at most 25 s apart.
    static var helperRunning: Bool {
        let seen = henge_share_agent_seen()
        return seen >= 0 && seen < 40
    }

    /// What is copied on the Mac is copied here too. The other way needs the system's paste button: iOS
    /// asks for permission whenever an app reads the clipboard on its own.
    static func followMacClipboard() async {
        while !Task.isCancelled {
            if let text = henge_share_take_clipboard() {
                UIPasteboard.general.string = String(cString: text)
                free(text)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// Puts text at the Mac's cursor through the helper's clipboard and Command-V. This is the
    /// text-insert route for characters the virtual keyboard has no key for (emoji, accents).
    /// Returns false when the helper is not running, so the caller can type instead.
    @MainActor
    @discardableResult
    static func pasteExact(_ text: String) async -> Bool {
        guard helperRunning else { return false }
        henge_share_set_clipboard(text)
        try? await Task.sleep(nanoseconds: 800_000_000) // for the helper to put it on the Mac's clipboard
        Keys.chord(Keys.command, "v")
        return true
    }

    /// Text from this device, pasted at the Mac's cursor. Without the helper it is typed, as far as the keyboard can.
    static func paste(_ text: String) {
        Task { @MainActor in
            if await pasteExact(text) { return }
            await Keys.typeSlowly(text)
        }
    }

    /// Types the set up command at the Mac's cursor, and stops there: the person using the Mac presses Return.
    /// Henge can't see what has the keyboard, so it must not submit anything by itself. Opening Terminal for them
    /// through Spotlight was tried: when Spotlight was slow the text went to a web search, and it could as easily
    /// have gone to a chat.
    static func typeSetUpCommand() async {
        await Keys.typeSlowly(setUpCommand)
    }
}
