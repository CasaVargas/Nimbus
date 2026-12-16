import SwiftUI

struct BrowserToolbar: ViewModifier {
    @Binding var viewMode: ViewMode
    @Binding var sortField: SortField
    @Binding var sortAscending: Bool
    let canGoBack: Bool
    let canGoForward: Bool
    let onBack: () -> Void
    let onForward: () -> Void
    let onNewFolder: () -> Void
    var canCreateFolder = true
    let onUpload: () -> Void
    var canUpload = true
    let onRefresh: () -> Void

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItemGroup(placement: .navigation) {
                ControlGroup {
                    Button(action: onBack) {
                        Label(String(localized: "Back", comment: "Button or menu item: goes back to the previous step or folder."), systemImage: "chevron.left")
                    }
                    .disabled(!canGoBack)
                    .help(String(localized: "Back (⌘[)", comment: "Tooltip of the toolbar button that goes back to the previous folder. ⌘[ is its keyboard shortcut."))

                    Button(action: onForward) {
                        Label(String(localized: "Forward", comment: "Toolbar button and menu item: goes forward to the folder the person came back from, the opposite of Back."), systemImage: "chevron.right")
                    }
                    .disabled(!canGoForward)
                    .help(String(localized: "Forward (⌘])", comment: "Tooltip of the toolbar button that goes forward again, the opposite of Back. ⌘] is its keyboard shortcut."))
                }
                .controlGroupStyle(.navigation)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: onNewFolder) {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .disabled(!canCreateFolder)
                .help("New Folder")

                Button(action: onUpload) {
                    Label(String(localized: "Upload…", comment: "Toolbar button and File menu item: chooses files or folders on this Mac and uploads them to the folder shown."), systemImage: "icloud.and.arrow.up")
                }
                .disabled(!canUpload)
                .help(String(localized: "Upload…", comment: "Toolbar button and File menu item: chooses files or folders on this Mac and uploads them to the folder shown."))

                Button(action: onRefresh) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Refresh")

                Picker(String(localized: "View", comment: "Name of the toolbar control that shows the files as a list, a grid or a gallery. A noun."), selection: $viewMode) {
                    Image(systemName: "list.bullet").tag(ViewMode.list)
                    Image(systemName: "square.grid.2x2").tag(ViewMode.grid)
                    Image(systemName: "squares.below.rectangle").tag(ViewMode.gallery)
                }
                .pickerStyle(.segmented)
                .help(String(localized: "Show as list, grid or gallery (⌘1, ⌘2, ⌘3)", comment: "Tooltip of the toolbar control that shows the files as a list, a grid or a gallery. ⌘1, ⌘2 and ⌘3 are its keyboard shortcuts."))

                Menu {
                    Picker("Sort By", selection: $sortField) {
                        ForEach(SortField.allCases, id: \.self) { field in
                            Text(field.title).tag(field)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()

                    Divider()

                    Picker(String(localized: "Sort Order", comment: "VoiceOver label of the sort menu's choice between ascending and descending order."), selection: $sortAscending) {
                        Text("Ascending", comment: "Sort menu item: sorts the files from A to Z, smallest to largest, or oldest to newest.").tag(true)
                        Text("Descending", comment: "Sort menu item: sorts the files from Z to A, largest to smallest, or newest to oldest.").tag(false)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Label(String(localized: "Sort", comment: "Toolbar button that opens a menu of ways to sort the files. A verb."), systemImage: "arrow.up.arrow.down")
                }
                .help("Sort items")
            }
        }
    }
}
