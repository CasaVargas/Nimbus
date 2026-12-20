import SwiftUI
import RcloneKit

/// File browser grid (icon) view. Same foundation wiring as FileTable:
/// Selection<String> drives selection state and .draggable produces
/// NimbusFileRef payloads for cross-remote drag.
struct FileGrid: View {
    enum Layout {
        static let cellWidth: CGFloat = 112
        static let iconSize: CGFloat = 48
        static let horizontalSpacing: CGFloat = DesignSystem.Spacing.s
        static let verticalSpacing: CGFloat = DesignSystem.Spacing.m
        static let column = GridItem(
            .adaptive(minimum: cellWidth, maximum: cellWidth),
            spacing: horizontalSpacing,
            alignment: .top
        )
    }

    let files: [FileItem]
    let remote: String
    @Bindable var selection: Selection<String>
    let onOpen: (FileItem) -> Void
    let onContextAction: (FileItem, FileAction) -> Void
    var allowsModifying = true
    var isInFinder = false
    /// How a file is shown when it is a service document: its bare name, kind
    /// and icon, and the Open in menu item.
    var serviceDocument: (FileItem) -> ServiceDocument? = { _ in nil }
    /// Focus lets Edit > Copy and Paste reach the grid, as they reach the
    /// gallery and the list.
    @FocusState private var hasFocus: Bool
    private var sortedIDs: [String] { files.map(\.id) }

    private let columns = [Layout.column]

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: columns,
                alignment: .leading,
                spacing: Layout.verticalSpacing
            ) {
                ForEach(files) { file in
                    tile(for: file)
                        .draggable(bundle(for: file)) {
                            tilePreview(for: file)
                        }
                        .contextMenu {
                            FileContextMenu(file: file, onAction: { action in
                                onContextAction(file, action)
                            }, allowsModifying: allowsModifying, isInFinder: isInFinder,
                            selectedIDs: selection.ids.intersection(sortedIDs), serviceDocument: serviceDocument)
                        }
                }
            }
            .padding(.horizontal, DesignSystem.Spacing.l)
            .padding(.vertical, DesignSystem.Spacing.m)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable()
        .focusEffectDisabled()
        .focused($hasFocus)
        .onAppear { hasFocus = true }
    }

    @ViewBuilder
    private func tile(for file: FileItem) -> some View {
        let isSelected = selection.ids.contains(file.id)
        FileGridTile(file: file, isSelected: isSelected, serviceDocument: serviceDocument(file))
        .contentShape(Rectangle())
        .gesture(TapGesture(count: 2).onEnded { onOpen(file) })
        .simultaneousGesture(TapGesture().onEnded {
            // Single-tap toggles selection. shift/cmd handling deferred to AppKit if needed.
            hasFocus = true
            selection.select(file.id, in: sortedIDs)
        })
    }

    /// Builds the drag payload. If the dragged file is part of the current selection,
    /// bundle all selected files together. Otherwise just this single file.
    private func bundle(for file: FileItem) -> NimbusFileBundle {
        let isInSelection = selection.ids.contains(file.id)
        let sourceFiles: [FileItem] = isInSelection
            ? files.filter { selection.ids.contains($0.id) }
            : [file]
        let refs = sourceFiles.map {
            NimbusFileRef(remoteName: remote, path: $0.path, size: $0.size, isDir: $0.isDir)
        }
        return NimbusFileBundle(refs: refs)
    }

    @ViewBuilder
    private func tilePreview(for file: FileItem) -> some View {
        BrowserFileIcon(file: file, document: serviceDocument(file), size: Layout.iconSize)
            .padding()
    }
}

struct FileGridTile: View {
    let file: FileItem
    let isSelected: Bool
    var serviceDocument: ServiceDocument?
    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 6) {
            BrowserFileIcon(file: file, document: serviceDocument, size: FileGrid.Layout.iconSize)
                .frame(height: 54)

            Text(file.displayName(serviceDocument))
                .font(DesignSystem.Typography.caption)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .foregroundStyle(DesignSystem.Color.semantic.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .top)
        }
        .frame(width: FileGrid.Layout.cellWidth)
        .padding(.vertical, DesignSystem.Spacing.s)
        .background(
            RoundedRectangle(cornerRadius: DesignSystem.Radius.pill, style: .continuous)
                .fill(isSelected
                      ? DesignSystem.Color.semantic.selection.opacity(0.22)
                      : (isHovered ? DesignSystem.Color.semantic.surfaceSubtle : .clear))
        )
        .overlay {
            RoundedRectangle(cornerRadius: DesignSystem.Radius.pill, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
        .help(Text(verbatim: file.displayName(serviceDocument)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { hovering in
            withAnimation(DesignSystem.Motion.snappy) {
                isHovered = hovering
            }
        }
    }
}

#if DEBUG
#Preview("File grid") {
    @Previewable @State var selection = Selection<String>()
    let files = DemoWindow<EmptyView>.files
    FileGrid(files: files, remote: "Personal", selection: selection, onOpen: { _ in }, onContextAction: { _, _ in })
        .onAppear { selection.select(files[3].id, in: files.map(\.id)) }
        .glassContentSurface()
        .padding()
        .background { StratosphereBackdrop() }
        .frame(width: 780, height: 360)
}
#endif
