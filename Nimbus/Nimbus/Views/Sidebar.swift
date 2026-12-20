import SwiftUI
import RcloneKit

struct Sidebar: View {
    @Binding var selection: SidebarSelection?
    @Environment(BookmarkStore.self) private var bookmarkStore
    var onBookmarkSelected: ((String, String) -> Void)?
    var onBookmarkDrop: ((_ bundles: [NimbusFileBundle], _ bookmark: FolderBookmark) -> Void)?

    var body: some View {
        List(selection: $selection) {
            SidebarToolLabel(title: LocalizedStringResource("Home", comment: "The name of Nimbus's first screen."), systemImage: "house.fill", color: Colors.home)
                .tag(SidebarSelection.home)

            RemotesSidebarSection()

            Section {
                SidebarToolLabel(title: "Backups", systemImage: "clock.arrow.circlepath", color: Colors.backups)
                    .tag(SidebarSelection.backups)
                SidebarToolLabel(title: LocalizedStringResource("Copy Between Clouds", comment: "Name of the screen that copies files from one cloud or folder to another. Copy is a verb."), systemImage: "arrow.left.arrow.right", color: Colors.copy)
                    .tag(SidebarSelection.copySync)
                SidebarToolLabel(title: "Compare Folders", systemImage: "rectangle.on.rectangle", color: Colors.compare)
                    .tag(SidebarSelection.compare)
            } header: {
                Text("Tools")
            }

            if !bookmarkStore.bookmarks.isEmpty {
                Section("Bookmarks") {
                    ForEach(bookmarkStore.bookmarks) { bookmark in
                        // HStack + .onTapGesture (not Button): a Button inside a
                        // List intercepts drag events and breaks .dropDestination.
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: bookmark.label).lineLimit(1)
                                Text(verbatim: "\(bookmark.remoteName):\(bookmark.path)")
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                            }
                        } icon: {
                            IconTile(systemImage: "star.fill", color: Colors.nearlyFull)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            onBookmarkSelected?(bookmark.remoteName, bookmark.path)
                        }
                        .contextMenu {
                            Button("Remove Bookmark", role: .destructive) {
                                bookmarkStore.removeBookmark(id: bookmark.id)
                            }
                        }
                        .dropDestination(for: NimbusFileBundle.self) { bundles, _ in
                            onBookmarkDrop?(bundles, bookmark)
                            return true
                        }
                    }
                    .onMove { fromOffsets, toOffset in
                        bookmarkStore.reorder(fromOffsets: fromOffsets, toOffset: toOffset)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        // The window's backdrop shows through the sidebar.
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                SidebarSettingsLink()
                SidebarStorageFooter()
            }
            .padding(DesignSystem.Spacing.s)
        }
        .navigationTitle("Nimbus")
    }

    private typealias Colors = DesignSystem.Stratosphere.CloudColors
}

/// A sidebar row that isn't a cloud: a coloured icon tile and a title, the
/// same height and rhythm as `SidebarRemoteRow`.
struct SidebarToolLabel: View {
    let title: LocalizedStringResource
    let systemImage: String
    let color: DesignSystem.Stratosphere.CloudColor

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            IconTile(systemImage: systemImage, color: color)
            Text(title)
                .font(DesignSystem.Stratosphere.Typography.control)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 3)
    }
}

/// Settings, one click from the window. The menu bar item (and ⌘,) are
/// the only other ways in, and neither exists while the Dock icon is hidden
/// and no Nimbus menu is showing.
struct SidebarSettingsLink: View {
    @State private var isHovered = false

    var body: some View {
        SettingsLink {
            SidebarToolLabel(title: "Settings", systemImage: "gearshape.fill",
                             color: DesignSystem.Stratosphere.CloudColors.settings)
                .padding(.horizontal, DesignSystem.Spacing.s)
                .padding(.vertical, DesignSystem.Spacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isHovered ? DesignSystem.Color.semantic.surfaceSubtle.opacity(0.6) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Settings (⌘,)")
        .accessibilityLabel("Settings")
    }
}

/// Total free space and every cloud's share of storage, pinned to the
/// bottom of the sidebar. Hidden until at least one cloud reports usage.
struct SidebarStorageFooter: View {
    @Environment(CloudMonitor.self) private var monitor
    @Environment(RemoteStatusService.self) private var statusService
    @Environment(\.cloudColors) private var cloudColors

    var body: some View {
        let quotas = monitor.remotes
            .filter { CloudTopology.countsTowardTotals($0, in: monitor.remotes) }
            .compactMap { remote in
                statusService.quotas[remote.name].map { (name: remote.name, quota: $0) }
            }
        SidebarStorageSummary(
            totals: StorageTotals(quotas: quotas.map(\.quota)),
            clouds: quotas.map { (name: $0.name, quota: $0.quota, color: cloudColors[$0.name]) }
        )
    }
}

/// The footer's drawing, apart from where its numbers come from, so
/// previews can feed it demo data.
struct SidebarStorageSummary: View {
    let totals: StorageTotals
    let clouds: [(name: String, quota: StorageQuota, color: DesignSystem.Stratosphere.CloudColor?)]

    @Environment(\.stratosphere) private var palette

    var body: some View {
        if let usedFraction = totals.usedFraction {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        headlineText
                        Spacer(minLength: DesignSystem.Spacing.s)
                        percent(usedFraction)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        headlineText
                        percent(usedFraction)
                    }
                }
                SegmentBar(segments: clouds.map {
                    .init(id: $0.name, fraction: totals.share(of: $0.quota),
                          color: $0.color ?? DesignSystem.Stratosphere.CloudColors.sequence[0])
                }, height: 8)
            }
            .padding(DesignSystem.Spacing.m)
            .glassSurface(radius: 14)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: String(localized: "All clouds: \(headline)", comment: "VoiceOver label of the storage total in the sidebar. The text is such as 400 GB free, or 2 TB used.")))
        }
    }

    private var headlineText: some View {
        Text(verbatim: headline)
            .font(DesignSystem.Stratosphere.Typography.sectionTitle)
            .monospacedDigit()
            .foregroundStyle(palette.textPrimary.color)
    }

    private func percent(_ fraction: Double) -> some View {
        Text("\(fraction, format: .percent.precision(.fractionLength(0))) used")
            .font(DesignSystem.Typography.caption)
            .monospacedDigit()
            .foregroundStyle(palette.textSecondary.color)
    }

    /// Free space when any cloud has a limit; otherwise what's used, because
    /// pay-as-you-go storage has no "free".
    var headline: String {
        if let free = totals.freeBytes { return String(localized: "\(ByteText.format(free)) free") }
        return String(localized: "\(ByteText.format(totals.usedBytes)) used")
    }
}
