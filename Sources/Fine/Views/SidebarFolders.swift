import SwiftUI

/// Selection geometry and the scroll view must use the exact same list of visible rows.
enum SidebarRow: Identifiable {
    case folder(TabFolder, [TerminalSession])
    case tab(TerminalSession)

    static func rows(folders: [TabFolder], sessions: [TerminalSession]) -> [Self] {
        let sections = Dictionary(grouping: sessions, by: \.folderID)
        var rows: [Self] = []
        for folder in folders {
            let members = sections[folder.id] ?? []
            rows.append(.folder(folder, members))
            if !folder.isCollapsed { rows.append(contentsOf: members.map(Self.tab)) }
        }
        rows.append(contentsOf: (sections[nil] ?? []).map(Self.tab))
        return rows
    }

    var id: UUID {
        switch self {
        case .folder(let folder, _): folder.id
        case .tab(let session): session.id
        }
    }

    var height: CGFloat {
        switch self {
        case .folder: 32
        case .tab(let session): session.parentID == nil ? 37 : 28
        }
    }

    var indent: CGFloat {
        guard case .tab(let session) = self else { return 0 }
        return (session.folderID == nil ? 0 : 14) + (session.parentID == nil ? 0 : 14)
    }

    func represents(_ selected: TerminalSession?) -> Bool {
        switch self {
        case .folder(let folder, _): folder.isCollapsed && selected?.folderID == folder.id
        case .tab(let session): session === selected
        }
    }
}

struct SidebarNameField: View {
    @State var draft: String
    @FocusState private var focused: Bool
    let finish: (String?) -> Void
    @State private var finished = false

    private func end(_ name: String?) {
        guard !finished else { return }
        finished = true
        finish(name)
    }

    var body: some View {
        TextField("이름", text: $draft)
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .medium))
            .focused($focused)
            .onAppear { focused = true }
            .onSubmit { end(draft) }
            .onExitCommand { end(nil) }
            .onChange(of: focused) { _, active in if !active { end(draft) } }
    }
}

struct SidebarFolderRow: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var attention = AttentionStore.shared
    let folder: TabFolder
    let members: [TerminalSession]
    @Binding var editingID: UUID?
    @State private var targeted = false
    @State private var hovering = false

    private var editing: Bool { editingID == folder.id }
    private var status: SessionStatusDot.Kind? {
        guard folder.isCollapsed else { return nil }
        let states = members.compactMap { SessionStatusDot.status(of: $0, items: attention.items) }
        if states.contains(.error) { return .error }
        if states.contains(.needsYou) { return .needsYou }
        return states.contains(.working) ? .working : nil
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: folder.isCollapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: 9, weight: .semibold)).frame(width: 10)
                .foregroundStyle(.secondary)
            Image(systemName: folder.isCollapsed ? "folder.fill" : "folder")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            if editing {
                SidebarNameField(draft: folder.name) { name in
                    if let name { state.renameFolder(folder.id, to: name) }
                    if editing { editingID = nil }
                }
            } else {
                Text(folder.name).lineLimit(1).font(.system(size: 13, weight: .semibold))
            }
            Spacer(minLength: 0)
            SessionStatusDot(state: status)
            Text("\(members.count)").monospacedDigit().font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, FineTheme.rowHorizontalPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(!editing)
        .background {
            RoundedRectangle(cornerRadius: FineTheme.rowCornerRadius, style: .continuous)
                .fill(targeted ? Color.accentColor.opacity(0.18) : hovering ? FineTheme.hoverFill : .clear)
        }
        .overlay {
            if !editing {
                SessionRowInteraction(windowID: state.windowStateID,
                    title: "\(folder.name), 폴더, \(members.count)개, \(folder.isCollapsed ? "접힘" : "펼침")",
                    onSelect: { state.toggleFolder(folder.id) },
                    makeMenu: { SidebarTabMenu.folder(folder, state: state) { editingID = folder.id } },
                    onDrop: { item, _ in state.moveToFolder(item.sessionID, folder.id) },
                    onTarget: { targeted = $0 != nil })
            }
        }
        .onHover { hovering = $0 }
    }
}
