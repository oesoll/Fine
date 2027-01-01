import AppKit

extension TabColor {
    var title: String {
        switch self {
        case .red: "빨강"
        case .orange: "주황"
        case .yellow: "노랑"
        case .green: "초록"
        case .blue: "파랑"
        case .purple: "보라"
        case .pink: "분홍"
        }
    }

    var color: NSColor {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .pink: .systemPink
        }
    }
}

/// NSMenuItem's target is weak. Keep each action alive exactly as long as its menu item.
private final class SidebarAction: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(performAction), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("Not loaded from a nib") }
    @objc private func performAction() { run() }
}

@MainActor
enum SidebarTabMenu {
    static func folder(_ folder: TabFolder, state: AppState, rename: @escaping () -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(SidebarAction("이름 바꾸기", run: rename))
        menu.addItem(SidebarAction(folder.isCollapsed ? "펼치기" : "접기") { state.toggleFolder(folder.id) })
        menu.addItem(.separator())
        menu.addItem(SidebarAction("폴더 풀기") { state.dissolveFolder(folder.id) })
        return menu
    }

    static func session(_ session: TerminalSession, state: AppState, rename: @escaping () -> Void,
                        newFolder: @escaping () -> Void, moveToSm: @escaping () -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(SidebarAction("이름 바꾸기", run: rename))
        if session.isNameUserSet {
            menu.addItem(SidebarAction("자동 제목으로") { session.clearCustomName() })
        }
        menu.addItem(.separator())
        let colors = TabColor.allCases
        let palette = NSMenu.palette(colors: colors.map(\.color), titles: colors.map(\.title)) { menu in
            let index = menu.items.firstIndex { $0.state == .on }
            state.setTabColor(index.map { colors[$0] }, for: session)
        }
        palette.selectionMode = .selectOne
        if let color = session.tabColor, let index = colors.firstIndex(of: color) {
            palette.items[index].state = .on
        }
        menu.addItem(withTitle: "탭 색상", action: nil, keyEquivalent: "").submenu = palette
        if session.tabColor != nil {
            menu.addItem(SidebarAction("탭 색상 지우기") { state.setTabColor(nil, for: session) })
        }
        menu.addItem(.separator())
        menu.addItem(SidebarAction("새 폴더에 넣기", run: newFolder))
        let otherFolders = state.folders.filter { $0.id != session.folderID }
        if !otherFolders.isEmpty {
            let folders = NSMenu()
            for folder in otherFolders {
                folders.addItem(SidebarAction(folder.name) { state.moveToFolder(session.id, folder.id) })
            }
            menu.addItem(withTitle: "폴더로 이동", action: nil, keyEquivalent: "").submenu = folders
        }
        if session.folderID != nil {
            menu.addItem(SidebarAction("폴더에서 빼기") { state.moveToFolder(session.id, nil) })
        }
        if session.parentID != nil {
            menu.addItem(SidebarAction("묶음에서 빼기") { state.ungroupSession(id: session.id) })
        }
        if session.smSessionName != nil, SmSessionBridge.smCLI != nil {
            menu.addItem(.separator())
            menu.addItem(SidebarAction("sm으로 옮기기", run: moveToSm))
        }
        return menu
    }
}
