import SwiftUI
import UIKit

/// The shared folder in the app: Documents/Shared, the folder the Files app shows under On My
/// iPhone, Developer OS, Shared. The Mac never mounts it: the Mac writes to a private drop folder
/// and the app copies finished files here one way. Nothing ever goes back into the drop folder.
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

    @State private var items: [ProjectItem] = []
    @State private var loaded = false

    var body: some View {
        ZStack {
            Desk.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if isRoot { intro }
                    if !items.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(items) { item in row(item) }
                        }
                        .background(Desk.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Desk.hairline, lineWidth: 0.5))
                    } else if loaded {
                        emptyState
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
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your files")
                .font(.title2.weight(.bold))
                .foregroundStyle(Desk.text)
            Text("Finished projects, logs and unsigned IPA files from the Mac appear here. The app copies them one way from a private drop folder, so the agent can never edit or delete your existing files. This is the folder named Shared in the Files app, under On My iPhone, Developer OS.")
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
            Text("When the agent saves a project or builds an unsigned IPA, it will show here.")
                .font(.body)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func row(_ item: ProjectItem) -> some View {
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
        loaded = true
    }

    private func openFilesApp() {
        if let url = URL(string: "shareddocuments://") {
            UIApplication.shared.open(url)
        }
    }
}
