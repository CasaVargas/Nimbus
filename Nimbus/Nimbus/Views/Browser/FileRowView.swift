import SwiftUI
import RcloneKit

/// Single Browser row, extracted verbatim from the FileTable column
/// closures so it can be hosted inside an AppKit NSTableView cell
/// (Phase 2d) while remaining the single source of truth for row
/// appearance. Fixed-height; no self-sizing (avoids NSHostingView /
/// NSTableView autolayout thrash).
struct FileRowView: View {
    let file: FileItem
    let remote: String
    let isSelected: Bool
    /// How the file is shown when it is a service document.
    var serviceDocument: ServiceDocument?
    /// Whether the containing row's selection highlight is emphasized (key
    /// window + focused table). NSTableView paints the highlight itself —
    /// this view must NOT paint its own background; it only inverts text to
    /// white over the vibrant highlight, exactly like Finder. Unemphasized
    /// (inactive window) selection keeps normal label colors over gray.
    var isEmphasized: Bool = true

    static let rowHeight: CGFloat = 35
    static let iconSize: CGFloat = 21
    static let statusColumnWidth: CGFloat = 150
    static let dateColumnWidth: CGFloat = 120
    static let sizeColumnWidth: CGFloat = 80

    private var invertsText: Bool { isSelected && isEmphasized }

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            BrowserFileIcon(file: file, document: serviceDocument, size: Self.iconSize, inverted: invertsText)

            Text(file.displayName(serviceDocument))
                .font(file.isDir ? DesignSystem.Typography.bodyEmphasized : DesignSystem.Typography.body)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(Text(verbatim: file.displayName(serviceDocument)))
                .foregroundStyle(invertsText
                                 ? Color.white
                                 : DesignSystem.Color.semantic.textPrimary)

            Spacer(minLength: DesignSystem.Spacing.m)

            Group {
                if let date = file.modTime {
                    FileDateText(date: date)
                        .lineLimit(1)
                        .foregroundStyle(invertsText
                                         ? Color.white.opacity(0.85)
                                         : DesignSystem.Color.semantic.textSecondary)
                } else {
                    Text("--")
                        .foregroundStyle(invertsText
                                         ? Color.white.opacity(0.7)
                                         : DesignSystem.Color.semantic.textTertiary)
                }
            }
            .font(DesignSystem.Typography.callout)
            .frame(width: Self.dateColumnWidth, alignment: .leading)

            Text(verbatim: ItemSize.formatItem(size: file.size, isDir: file.isDir))
                .font(DesignSystem.Typography.callout)
                .foregroundStyle(invertsText
                                 ? Color.white.opacity(0.85)
                                 : DesignSystem.Color.semantic.textSecondary)
                .monospacedDigit()
                .frame(width: Self.sizeColumnWidth, alignment: .trailing)

            // "On this Mac": the state as a glyph and words, last so the
            // names line up at the leading edge.
            CloudStatusColumn(
                file: file, remote: remote, document: serviceDocument, showsLabel: true, isInverted: invertsText
            )
                .padding(.leading, DesignSystem.Spacing.l)
                .frame(width: Self.statusColumnWidth, alignment: .leading)
        }
        .padding(.horizontal, DesignSystem.Spacing.s)
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
    }

}

/// Keep the native folder and service-document artwork. Common file types
/// get the same silhouette in the list, grid, drag preview and filmstrip.
struct BrowserFileIcon: View {
    let file: FileItem
    let document: ServiceDocument?
    let size: CGFloat
    var inverted = false

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if document == nil, !file.isDir, let symbol = DesignSystem.Stratosphere.browserSymbol(for: file.name) {
                let ink = scheme == .dark ? symbol.color.start : symbol.color.end
                Image(systemName: symbol.name)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.medium)
                    .foregroundStyle(inverted ? Color.white : ink.color)
                    .padding(size * 0.12)
            } else {
                Image(nsImage: FileIcon.image(for: file, document: document, onSelection: inverted))
                    .resizable()
                    .interpolation(.high)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A file's date. English spells the month out; other languages abbreviate
/// it, since their long form ("30 de septiembre de 2026") outgrows the column.
struct FileDateText: View {
    let date: Date

    @Environment(\.locale) private var locale

    var body: some View {
        Text(date, format: Self.format(for: locale))
    }

    static func format(for locale: Locale) -> Date.FormatStyle {
        let isEnglish = locale.language.languageCode == .english
        return Date.FormatStyle(date: isEnglish ? .long : .abbreviated, time: .omitted, locale: locale)
    }
}

#Preview {
    VStack(spacing: 0) {
        FileRowView(
            file: FileItem(path: "/a/folder", name: "Documents", size: 0,
                           mimeType: "public.folder", modTime: Date(), isDir: true,
                           fileID: nil, qualifiedRemotePath: "r:/a/folder"),
            remote: "r", isSelected: false
        )
        FileRowView(
            file: FileItem(path: "/a/report.pdf", name: "report.pdf", size: 1_400_000,
                           mimeType: "application/pdf", modTime: Date(), isDir: false,
                           fileID: nil, qualifiedRemotePath: "r:/a/report.pdf"),
            remote: "r", isSelected: true
        )
        // The row no longer paints selection itself (NSTableView does), so
        // the preview supplies the system highlight for the selected row.
        .background(Color(nsColor: .selectedContentBackgroundColor))
    }
    .frame(width: 520)
}
