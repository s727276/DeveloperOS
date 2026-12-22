import SwiftUI
import UIKit

/// The shared folder in the app: Documents/Shared, the folder the Files app shows under On My
/// iPhone, Developer OS, Shared. The Mac never mounts it: the Mac writes to a private drop folder
/// and the app copies finished files here one way. Nothing ever goes back into the drop folder.
/// At the top level the page also holds the iPad vault (1.3.0): moves to the iPad and bring backs.
struct ProjectsView: View {
    var body: some View {
        NavigationStack {
            FileBrowserView(folder: Sharing.folder, title: "Projects", isRoot: true)
        }
    }
}

private struct ProjectItem: Identifiable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date?
    var id: String { url.path }
}

private struct FileBrowserView: View {
    let folder: URL
    let title: String
    let isRoot: Bool

    @ObservedObject private var vault = VibeVault.shared
    @State private var items: [ProjectItem] = []
    @State private var loaded = false
    @State private var sources: [VaultSource] = []
    @State private var note: String?
    @State private var installingName: String?
    @State private var installNote: String?

    var body: some View {
        ZStack {
            Desk.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if isRoot { intro }
                    if isRoot { vaultSpaceCard }
                    if !items.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(items) { item in row(item) }
                        }
                        .background(Desk.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Desk.hairline, lineWidth: 0.5))
                    } else if loaded {
                        emptyState
                    }
                    if let installNote {
                        Text(installNote)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Desk.good)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(installNote)
                    }
                    if isRoot {
                        if let note {
                            Text(note)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Desk.good)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel(note)
                        }
                        if !vault.jobs.isEmpty { vaultJobsCard }
                        vaultSourcesCard
                        vaultContentsCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .refreshable { reload() }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Desk.tabBar, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Open Files app") { openFilesApp() }
                    .accessibilityHint("Opens the system Files app. Your shared folder is in On My iPhone, Developer OS, Shared.")
            }
        }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in reload() }
        .onChange(of: vault.entries) { _ in reload() }
        .onChange(of: vault.jobs) { _ in reload() }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your files")
                .font(.title2.weight(.bold))
                .foregroundStyle(Desk.text)
            Text("Finished projects, logs and IPA files from the Mac appear here. On the Mac desktop, save a file in the folder Henge in your home folder. The Mac helper mounts the app's drop folder there. Developer OS copies each new file one way into this folder, so the Mac and the agent can never edit or delete files already here. This is the folder named Shared in the Files app, under On My iPhone, Developer OS.\nFor an IPA: tap Install with pairing file on the IPA row. The app reads the app name, installs the IPA on this iPhone with your saved pairing file, and speaks each step. It does not need the agent.")
                .font(.body)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No files yet")
                .font(.title3.weight(.bold))
                .foregroundStyle(Desk.text)
            Text("When the agent saves a project, builds an IPA, or you copy a file into the folder Henge on the Mac desktop, it will show here.")
                .font(.body)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: iPad vault cards

    private var vaultSpaceCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Space")
                .font(.headline)
                .foregroundStyle(Desk.text)
            Text(vault.iphoneFreeLine)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Desk.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(vault.iphoneFreeLine)
            Text(vault.ipadFreeLine)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Desk.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(vault.ipadFreeLine)
            Text(vault.vaultLine)
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(vault.vaultLine)
            Text(vault.pageLine)
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(vault.pageLine)
            Text("The iPad vault keeps files on the iPad through the web remote page, to free space on this iPhone. The Mac's own disk always stays on this iPhone.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Desk.hairline, lineWidth: 0.5))
    }

    private var vaultJobsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Working with the iPad vault")
                .font(.headline)
                .foregroundStyle(Desk.text)
            ForEach(vault.jobs) { job in
                let done = job.files.filter(\.stored).count
                Text(job.mode == "move"
                     ? "Moving \(job.name) to the iPad vault: \(done) of \(job.files.count) files done."
                     : "Bringing \(job.name) back from the iPad vault: \(done) of \(job.files.count) files done.")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Desk.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(job.mode == "move"
                                        ? "Moving \(job.name) to the iPad vault. \(done) of \(job.files.count) files done."
                                        : "Bringing \(job.name) back from the iPad vault. \(done) of \(job.files.count) files done.")
            }
            Text("Keep the web remote page open in Safari on the iPad until each item finishes.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Desk.hairline, lineWidth: 0.5))
    }

    private var vaultSourcesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Move to the iPad vault")
                .font(.headline)
                .foregroundStyle(Desk.text)
            Text("Projects, built IPAs, snapshots and files in the shared folder. A move copies the item to the iPad page, checks the copy is complete, then removes the iPhone copy so space is freed.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            if sources.isEmpty {
                Text("There is nothing to move yet.")
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
            }
            ForEach(sources) { source in
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(source.name), \(source.detail)")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Desk.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("\(source.name), \(source.detail)")
                    HStack(spacing: 8) {
                        Button("Move to iPad vault") { move(source) }
                            .buttonStyle(VibeButtonStyle(compact: true))
                            .accessibilityLabel("Move \(source.name) to iPad vault")
                            .accessibilityHint("Copies \(source.name) to the iPad page, checks the copy, then removes the iPhone copy.")
                        if vault.inVault(source) {
                            Button("Bring back") { bringBack(source) }
                                .buttonStyle(VibeButtonStyle(compact: true))
                                .accessibilityLabel("Bring back \(source.name) from iPad vault")
                                .accessibilityHint("Copies \(source.name) from the iPad vault back to this iPhone, checks it, then removes the iPad copy.")
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Desk.hairline, lineWidth: 0.5))
    }

    private var vaultContentsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Files in the iPad vault")
                .font(.headline)
                .foregroundStyle(Desk.text)
            if vault.entries.isEmpty {
                Text("The iPad vault is empty. Files you move there appear here.")
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(vaultGroups) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(group.name), \(group.detail), \(group.files) file\(group.files == 1 ? "" : "s"), \(ByteText.string(group.bytes))")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Desk.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("\(group.name), \(group.detail), \(group.files) files, \(ByteText.string(group.bytes))")
                    Button("Bring back from iPad vault") { bringBack(prefix: group.prefix, name: group.name) }
                        .buttonStyle(VibeButtonStyle(compact: true))
                        .accessibilityLabel("Bring back \(group.name) from iPad vault")
                        .accessibilityHint("Copies \(group.name) back to this iPhone, checks the copy, then removes the iPad copy.")
                }
                .padding(.vertical, 4)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Desk.hairline, lineWidth: 0.5))
    }

    private struct VaultGroup: Identifiable {
        let id: String
        let prefix: String
        let name: String
        let detail: String
        let files: Int
        let bytes: Int64
    }

    private var vaultGroups: [VaultGroup] {
        var order: [String] = []
        var map: [String: (prefix: String, name: String, detail: String, files: Int, bytes: Int64)] = [:]
        for entry in vault.entries {
            let path = entry.path
            let key: String
            let name: String
            let detail: String
            let prefix: String
            if path.hasPrefix("Shared/") {
                let rest = String(path.dropFirst("Shared/".count))
                let parts = rest.split(separator: "/")
                if parts.count >= 2 {
                    name = String(parts[0])
                    detail = "Project folder"
                    prefix = "Shared/\(parts[0])"
                } else {
                    name = String(parts[0])
                    let lower = name.lowercased()
                    detail = lower.hasSuffix(".ipa") || lower.hasSuffix(".tipa") ? "Built IPA" : "Shared file"
                    prefix = path
                }
                key = prefix
            } else if path.hasPrefix("Snapshots/") {
                let parts = path.split(separator: "/")
                let uuid = parts.count >= 2 ? String(parts[1]) : ""
                let macName = Machines.shared.all.first(where: { $0.id.uuidString == uuid })?.name
                name = macName.map { "\($0) snapshot" } ?? "Saved Mac snapshot"
                detail = "Snapshot"
                prefix = path
                key = prefix
            } else if path.hasPrefix("Uploads/") {
                name = (path as NSString).lastPathComponent
                detail = "Uploaded from iPad"
                prefix = path
                key = prefix
            } else {
                name = (path as NSString).lastPathComponent
                detail = "Vault file"
                prefix = path
                key = prefix
            }
            var group = map[key] ?? (prefix, name, detail, 0, 0)
            if map[key] == nil { order.append(key) }
            group.files += 1
            group.bytes += entry.size
            map[key] = group
        }
        return order.compactMap { key in
            guard let g = map[key] else { return nil }
            return VaultGroup(id: key, prefix: g.prefix, name: g.name, detail: g.detail, files: g.files, bytes: g.bytes)
        }
    }

    private func move(_ source: VaultSource) {
        note = nil
        vault.moveToVault(source)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { note = vault.note }
    }

    private func bringBack(_ source: VaultSource) {
        note = nil
        vault.bringBack(source)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { note = vault.note }
    }

    private func bringBack(prefix: String, name: String) {
        note = nil
        vault.bringBack(prefix: prefix, name: name)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { note = vault.note }
    }

    // MARK: File rows

    @ViewBuilder private func row(_ item: ProjectItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if item.isDirectory {
                    NavigationLink {
                        FileBrowserView(folder: item.url, title: item.name, isRoot: false)
                    } label: {
                        rowLabel(item, chevron: true)
                    }
                    .buttonStyle(.plain)
                } else {
                    rowLabel(item, chevron: false)
                    Spacer(minLength: 0)
                    ShareLink(item: item.url) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Desk.accentLight)
                            .frame(width: 48, height: 48)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Share \(item.name)")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            if !item.isDirectory && item.name.lowercased().hasSuffix(".ipa") {
                Button(installingName == item.name ? "Installing\u{2026}" : "Install with pairing file") { installSharedIPA(item) }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .disabled(installingName != nil)
                    .padding(.leading, 56)
                    .padding(.bottom, 10)
                    .accessibilityLabel("Install \(item.name) with pairing file")
                    .accessibilityHint("Reads the app inside the IPA, opens the pairing session, and installs it on this iPhone. LocalDevVPN must be connected. No agent is used.")
            }
        }
    }

    /// Installs an IPA from the shared folder with the saved pairing file (2.6.0). No agent
    /// turn and no chat message: the result is spoken and shown under the file list.
    private func installSharedIPA(_ item: ProjectItem) {
        guard installingName == nil else { return }
        let decision = VibeInstallPolicy.decide(
            ipaExists: FileManager.default.fileExists(atPath: item.url.path),
            pairing: VibePairingFileStore.material
        )
        let material: VibePairingMaterial
        switch decision {
        case .pair(let saved):
            material = saved
        case .noPairing:
            installNote = "No pairing file is saved. Import one in Settings, JIT, or from Red Store, then try again."
            UIAccessibility.post(notification: .announcement, argument: installNote)
            return
        case .missingSignedIPA:
            installNote = "The IPA file is missing. Copy it to the Shared folder again."
            UIAccessibility.post(notification: .announcement, argument: installNote)
            return
        }
        let info: VibeIPAInfo
        do {
            info = try VibeIPAInfo.read(from: item.url)
        } catch {
            installNote = "The IPA could not be read. \(error.localizedDescription)"
            UIAccessibility.post(notification: .announcement, argument: installNote)
            return
        }
        installingName = item.name
        let startLine = "Installing \(info.name). Opening the pairing session."
        installNote = startLine
        UIAccessibility.post(notification: .announcement, argument: startLine)
        Task { @MainActor in
            defer { installingName = nil }
            do {
                try await VibePairingInstall.shared.install(
                    ipa: item.url,
                    bundleID: info.bundleID,
                    pairing: material,
                    onStage: { stage in
                        let line = "\(stage.spoken)."
                        installNote = line
                        UIAccessibility.post(notification: .announcement, argument: line)
                    }
                )
                installNote = "App installed. \(info.name) is on the Home Screen of this iPhone."
            } catch let error as VibePairingInstallError {
                installNote = error.plainMessage
            } catch {
                installNote = "The pairing session could not finish. \(error.localizedDescription)"
            }
            UIAccessibility.post(notification: .announcement, argument: installNote)
        }
    }

    private func rowLabel(_ item: ProjectItem, chevron: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.isDirectory ? "folder.fill" : fileIcon(item.name))
                .font(.title3)
                .foregroundStyle(item.isDirectory ? Desk.accentLight : Desk.dim)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Desk.text)
                    .lineLimit(3)
                Text(detail(item))
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
            }
            Spacer(minLength: 0)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Desk.faint)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.isDirectory ? "Folder, \(item.name). \(detail(item))" : "File, \(item.name). \(detail(item))")
    }

    private func detail(_ item: ProjectItem) -> String {
        var parts: [String] = []
        if item.isDirectory { parts.append("Folder") } else { parts.append(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)) }
        if let modified = item.modified { parts.append(modified.formatted(.dateTime.month(.abbreviated).day().hour().minute())) }
        return parts.joined(separator: ", ")
    }

    private func fileIcon(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.hasSuffix(".ipa") || lower.hasSuffix(".tipa") { return "shippingbox.fill" }
        if lower.hasSuffix(".swift") || lower.hasSuffix(".xcodeproj") { return "chevron.left.forwardslash.chevron.right" }
        if lower.hasSuffix(".zip") { return "doc.zipper" }
        if lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") { return "photo.fill" }
        return "doc.fill"
    }

    private func reload() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        let list: [ProjectItem] = urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: keys)
            return ProjectItem(url: url, name: url.lastPathComponent, isDirectory: values?.isDirectory ?? false,
                               size: Int64(values?.fileSize ?? 0), modified: values?.contentModificationDate)
        }
        items = list.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        if isRoot { sources = VibeVault.sources() }
        loaded = true
    }

    private func openFilesApp() {
        if let url = URL(string: "shareddocuments://") {
            UIApplication.shared.open(url)
        }
    }
}
