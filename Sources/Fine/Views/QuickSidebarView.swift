import SwiftUI

/// Fine의 열린 세션과 세 하네스의 최근 대화를 표시하는 사이드바.
struct QuickSidebarView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var recentScanner = QuickConversationScanner.shared
    @ObservedObject private var backgrounds = HomeBackgroundSettings.shared
    @Environment(\.sidebarFloating) private var floating
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isHoveringNew = false
    @State private var isPressedNew = false
    @State private var isHoldingNew = false
    @State private var handoffFailure: String?
    @AppStorage("recentConversationsExpanded") private var recentExpanded = true

    private var palette: FinePalette { .resolve(colorScheme) }

    private var showsArtwork: Bool {
        !reduceTransparency && backgrounds.background(for: palette.isDark ? .dark : .light).isPanorama
    }

    @State private var editingFolderID: UUID?

    private func openList(in total: CGFloat) -> some View {
        let rows = SidebarRow.rows(folders: appState.folders, sessions: appState.sessions)
        let selected = rows.firstIndex { $0.represents(appState.selectedSession) }
        let ceiling = max(37, total * 0.9 - 108)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        Group {
                            switch row {
                            case .folder(let folder, let members):
                                SidebarFolderRow(folder: folder, members: members, editingID: $editingFolderID)
                            case .tab(let session):
                                QuickSessionRow(session: session, isSelected: row.represents(appState.selectedSession),
                                    onNewFolder: { editingFolderID = appState.createFolder(containing: session.id) },
                                    onMoveToSm: { appState.moveToSm(session) { handoffFailure = $0 } })
                                    .accessibilityAction(named: Text("위로 이동")) {
                                        appState.moveSession(id: session.id, by: -1)
                                    }
                                    .accessibilityAction(named: Text("아래로 이동")) {
                                        appState.moveSession(id: session.id, by: 1)
                                    }
                            }
                        }
                        .padding(.leading, row.indent)
                        .frame(height: row.height)
                    }
                }
                .background(alignment: .top) {
                    // Only the selection travels; hit boxes stay put. A folded folder stands in for its tab.
                    let offset = rows.prefix(selected ?? 0).reduce(0) { $0 + $1.height }
                    let shape = RoundedRectangle(cornerRadius: FineTheme.rowCornerRadius, style: .continuous)
                    shape.fill(palette.selectedFill)
                        .overlay { shape.stroke(palette.selectedRim, lineWidth: 1) }
                        .frame(height: selected.map { rows[$0].height } ?? 37)
                        .padding(.leading, selected.map { rows[$0].indent } ?? 0)
                        .offset(y: offset)
                        .opacity(selected == nil ? 0 : 1)
                        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 1), value: selected)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, FineTheme.sidebarInset)
            }
            .onChange(of: editingFolderID) { _, id in if let id { proxy.scrollTo(id) } }
            .onChange(of: appState.selectedSession?.id) { _, id in if let id { proxy.scrollTo(id) } }
        }
        .frame(height: min(ceiling, rows.reduce(0) { $0 + $1.height }))
    }

    private var newConversationRow: some View {
        HStack(spacing: 4) {
            HStack(spacing: 8) {
                ZStack {
                    Image(systemName: "plus")
                        .font(.system(size: FineTheme.iconSize, weight: .semibold))
                        .opacity(isHoldingNew ? 0 : 1)
                    Image(systemName: "terminal")
                        .font(.system(size: FineTheme.iconSize, weight: .medium))
                        .opacity(isHoldingNew ? 1 : 0)
                }
                .foregroundStyle(.primary)
                .frame(width: FineTheme.iconFrame)
                .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 1.0),
                           value: isHoldingNew)

                Text("새 대화")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)

                Spacer(minLength: 4)

                Text("터미널")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .opacity(isHoldingNew ? 1 : 0)
                    .animation(.easeOut(duration: 0.14), value: isHoldingNew)
            }
            .padding(.vertical, FineTheme.rowVerticalPadding)
            .padding(.horizontal, FineTheme.rowHorizontalPadding)
            .background {
                let shape = RoundedRectangle(cornerRadius: FineTheme.rowCornerRadius, style: .continuous)
                let fill = Color.primary.opacity(palette.isDark ? 0.12 : 0.08)
                ZStack {
                    shape.fill(isHoveringNew || isPressedNew ? FineTheme.hoverFill : .clear)
                    if reduceMotion {
                        shape.fill(fill)
                            .opacity(isHoldingNew ? 1 : 0)
                            .animation(.easeOut(duration: 0.14), value: isHoldingNew)
                    } else {
                        shape.fill(fill)
                            .scaleEffect(x: isHoldingNew ? 1 : 0, y: 1, anchor: .leading)
                            .animation(isHoldingNew ? .linear(duration: 0.34)
                                                    : .spring(response: 0.24, dampingFraction: 1.0),
                                       value: isHoldingNew)
                    }
                }
                .clipShape(shape)
            }
            .scaleEffect(isPressedNew && !reduceMotion ? 0.97 : 1)
            .opacity(isPressedNew ? 0.86 : 1)
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.3, dampingFraction: 1.0),
                       value: isPressedNew)
            .animation(.easeOut(duration: 0.14), value: isHoveringNew)
            .contentShape(Rectangle())
            .overlay {
                PressHoldInteraction(
                    accessibilityLabel: "새 대화",
                    toolTip: "새 대화 · 길게 누르면 새 터미널 열기",
                    onPressedChanged: { isPressedNew = $0 },
                    onHoldingChanged: { isHoldingNew = $0 },
                    onHoverChanged: { isHoveringNew = $0 },
                    onTap: { appState.showHome() },
                    onHold: { appState.addShell() }
                )
            }
            .help("새 대화 · 길게 누르면 새 터미널 열기")
            .accessibilityAction(named: Text("새 터미널 열기")) { appState.addShell() }

            AppearanceToggle()
            sidebarToggle
        }
        .padding(.horizontal, FineTheme.sidebarInset)
    }

    /// 외형 토글 오른쪽: 사이드바 접기 / 겹쳐 나온 사이드바 고정.
    private var sidebarToggle: some View {
        Button {
            // 창마다 사이드바가 있다. 이 창의 상태만 바꾸도록 자기 AppState를 실어 보낸다.
            NotificationCenter.default.post(name: SidebarCollapse.toggle, object: appState)
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.finePress)
        .help(floating ? "사이드바 펼쳐 두기 (⌃⌘S)" : "사이드바 접기 (⌃⌘S)")
        .accessibilityLabel(floating ? "사이드바 펼쳐 두기" : "사이드바 접기")
    }

    var body: some View {
        // 열린 대화가 얼마나 차지할지는 사이드바 높이에 달려 있다.
        GeometryReader { geometry in
        VStack(alignment: .leading, spacing: 0) {
            newConversationRow
                .padding(.top, FineTheme.titlebarClearance)

            if !appState.sessions.isEmpty || !appState.folders.isEmpty {
                QuickSectionHeader(title: "열린 대화") { EmptyView() }
                openList(in: geometry.size.height)
            }

            ZStack(alignment: .bottom) {
                if recentExpanded {
                    VStack(alignment: .leading, spacing: 0) {
                        recentHeader
                        recentConversations
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                } else {
                    Button { recentExpanded = true } label: {
                        recentHandle
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("최근 항목 펼치기")
                    .help("최근 항목 펼치기")
                    .padding(.horizontal, FineTheme.sidebarInset)
                    .padding(.bottom, 8)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .clipped()
            .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 1), value: recentExpanded)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        // 홈의 장면이 깔린 배경이면, 대화 탭에서도 사이드바는 그 장면 위의 막이다.
        .background { GlassSidebarBackground(overArtwork: showsArtwork, floating: floating) }
        .alert("sm으로 옮기지 못했습니다", isPresented: Binding(
            get: { handoffFailure != nil }, set: { if !$0 { handoffFailure = nil } }
        )) { Button("확인") { handoffFailure = nil } } message: { Text(handoffFailure ?? "") }
    }

    private var recentHandle: some View {
        Capsule()
            .fill(Color.secondary.opacity(0.45))
            .frame(width: 28, height: 2)
            .accessibilityHidden(true)
    }

    private var recentHeader: some View {
        QuickSectionHeader(title: "최근 항목") {
            Button {
                recentScanner.rescan()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("최근 대화 새로고침")
        }
        .overlay {
            Button { recentExpanded = false } label: {
                recentHandle
                    .frame(width: 44, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("최근 항목 숨기기")
            .help("최근 항목 숨기기")
                // Match the section header's vertical content insets.
                .padding(.top, 18)
                .padding(.bottom, 5)
        }
    }

    private var recentConversations: some View {
        Group {
            if recentScanner.conversations.isEmpty {
                Text(recentScanner.isLoading ? "최근 대화를 불러오는 중…" : "최근 대화가 없습니다")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, FineTheme.sidebarInset)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(recentScanner.conversations, id: \.listID) { conversation in
                            QuickRecentConversationRow(
                                conversation: conversation,
                                onResume: {
                                    appState.resumeConversation(conversation)
                                }
                            )
                        }
                        if recentScanner.hasMore {
                            Button(recentScanner.isLoading ? "불러오는 중…" : "더 보기") { recentScanner.loadNextPage() }
                                .font(.system(size: 11))
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .disabled(recentScanner.isLoading)
                                .padding(.vertical, 12)
                                .onAppear { recentScanner.loadNextPage() }
                        }
                    }
                    .padding(.horizontal, FineTheme.sidebarInset)
                }
            }

        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct QuickSessionRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var session: TerminalSession
    @ObservedObject private var attention = AttentionStore.shared
    @EnvironmentObject private var appState: AppState
    let isSelected: Bool
    let onNewFolder: () -> Void
    let onMoveToSm: () -> Void
    @State private var insertionEdge: SessionInsertionEdge?
    @State private var isHovering = false
    @State private var isHolding = false
    @State private var isRenaming = false
    private var isChild: Bool { session.parentID != nil }
    private var accessibilityTitle: String {
        let title = session.isShell ? session.name : "\(session.name), \(session.configuration.harness.title)"
        return title + (session.tabColor.map { ", \($0.title)" } ?? "")
    }

    var body: some View {
        HStack(spacing: isChild ? 5 : 8) {
            if isChild {
                // ㄴ — 이 탭이 위 메인 탭에서 갈라져 나왔다.
                Text("└")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.tertiary)
            }
            if isRenaming {
                SidebarNameField(draft: session.name) { name in
                    if let name { session.rename(to: name) }
                    isRenaming = false
                }
            } else {
                if session.isShell {
                    Image(systemName: "terminal")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary.opacity(isSelected ? 0.85 : 0.6))
                }
                Text(session.name)
                    .font(.system(size: isChild ? 12 : 13, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .foregroundStyle(isChild && !isSelected ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            }
            Spacer(minLength: 0)
            SessionStatusDot(state: SessionStatusDot.status(of: session, items: attention.items))
        }
        .padding(.leading, FineTheme.rowHorizontalPadding)
        .padding(.trailing, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(!isRenaming)
        .background {
            let shape = RoundedRectangle(cornerRadius: FineTheme.rowCornerRadius, style: .continuous)
            if let tag = session.tabColor {
                let color = Color(nsColor: tag.color)
                shape.fill(color.opacity(isSelected ? 0.21 : 0.11))
                    .padding(.vertical, 1)
                    .overlay(alignment: .leading) {
                        Capsule().fill(color).frame(width: 3, height: isChild ? 14 : 18).padding(.leading, 3)
                    }
            }
            shape.fill(FineTheme.hoverFill)
                .opacity(isHovering && !isSelected ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovering)
            shape.fill(Color.primary.opacity(0.10))
                .scaleEffect(x: isHolding || reduceMotion ? 1 : 0, anchor: .leading)
                .opacity(isHolding ? 1 : 0)
                .animation(isHolding && !reduceMotion ? .linear(duration: 0.34) : nil, value: isHolding)
        }
        .overlay {
            // 가운데에 놓으면 이 줄 아래로 묶인다 — 줄 전체에 테두리.
            if insertionEdge == .nest {
                RoundedRectangle(cornerRadius: FineTheme.rowCornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.45), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: insertionEdge == .before ? .top : .bottom) {
            if insertionEdge == .before || insertionEdge == .after {
                Capsule()
                    .fill(Color.primary.opacity(0.48))
                    .frame(height: 2)
                    .padding(.horizontal, 4)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if !isRenaming {
                SessionRowInteraction(windowID: appState.windowStateID, sessionID: session.id,
                    title: accessibilityTitle, onSelect: { appState.selectSession(session) },
                    onRename: { isRenaming = true }, onHold: onNewFolder, onHolding: { isHolding = $0 },
                    makeMenu: {
                        SidebarTabMenu.session(session, state: appState, rename: { isRenaming = true },
                                               newFolder: onNewFolder, moveToSm: onMoveToSm)
                    },
                    onDrop: { item, edge in appState.dropSession(id: item.sessionID, onto: session.id, edge: edge) },
                    onTarget: { insertionEdge = $0 })
            }
        }
        .accessibilityAction(named: Text("새 폴더에 넣기"), onNewFolder)
        .accessibilityAction(named: Text("이름 바꾸기")) { isRenaming = true }
        .overlay(alignment: .trailing) {
            if !isRenaming && (isHovering || isSelected) {
                Button { appState.removeSession(session) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(session.isShell ? "셸 종료" : "대화 종료")
                .padding(.trailing, 4)
            }
        }
        .onHover { isHovering = $0 }
    }
}

struct QuickRecentConversationRow: View {
    let conversation: QuickConversation
    let onResume: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onResume) {
            HStack(spacing: 8) {
                Text(conversation.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(relativeTime(conversation.modifiedAt))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()

                HarnessLogo(harness: conversation.harness)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, FineTheme.rowVerticalPadding)
            .padding(.horizontal, FineTheme.rowHorizontalPadding)
            .background(
                RoundedRectangle(cornerRadius: FineTheme.rowCornerRadius, style: .continuous)
                    .fill(isHovering ? FineTheme.hoverFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(conversation.title), \(conversation.harness.title)")
        .onHover { isHovering = $0 }
        .help("\(conversation.harness.title)에서 재개 · \(conversation.title)")
        .animation(.easeOut(duration: 0.14), value: isHovering)
    }

    private func relativeTime(_ date: Date) -> String {
        let seconds = max(0, Int(-date.timeIntervalSinceNow))
        if seconds < 60 { return "방금" }
        if seconds < 3_600 { return "\(seconds / 60)분 전" }
        if seconds < 86_400 { return "\(seconds / 3_600)시간 전" }
        return "\(seconds / 86_400)일 전"
    }
}

/// 사이드바 줄 끝의 상태 점. 고정 폭 칸을 지켜 점이 있든 없든 제목 끝이 흔들리지 않는다.
struct SessionStatusDot: View {
    enum Kind { case working, needsYou, error, stopped }
    let state: Kind?
    /// 점은 다를 때만 말한다. 열린 탭은 거의 다 돌고 있어서, 돌고 있다는 초록 점은 15줄 모두에
    /// 붙어 아무것도 알려 주지 않았다(2026-10-27). 작업 중·답 기다림·오류·꺼짐만 보인다.
    static func status(of session: TerminalSession, items: [AttentionItem]) -> Kind? {
        guard session.isRunning else { return .stopped }
        let tab = "fine:\(session.id.uuidString.lowercased())"
        let key = session.resumableSessionID.map { "\(session.configuration.harness.rawValue):\($0)" }
        let item = items
            .filter { $0.source.lowercased() == tab || ($0.key == key && key != nil) }
            .max { $0.updatedAt < $1.updatedAt }
        switch item?.state {
        case .working: return .working
        case .waiting, .blocked: return .needsYou
        case .error: return .error
        case .done, .unknown, nil: return nil
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            switch state {
            case .working:
                // 작업 중은 느리게 숨 쉰다 — 정지한 점은 "끝났나?"로 읽힌다. 동작 줄이기면 멈춘 점.
                BreathingDot(color: NSColor(red: 0.45, green: 0.80, blue: 0.86, alpha: 1), diameter: 5,
                             glow: (1.5, 4), glowOpacity: 0.8, dimOpacity: 0.55, duration: 1.1,
                             animates: !reduceMotion)
                    .frame(width: 8, height: 8)
            case .needsYou:
                Circle().fill(Color(red: 0.95, green: 0.74, blue: 0.36)).frame(width: 6, height: 6)
            case .error:
                Circle().fill(Color(red: 0.93, green: 0.40, blue: 0.36)).frame(width: 6, height: 6)
            case .stopped:
                Circle().strokeBorder(Color.secondary.opacity(0.55), lineWidth: 1).frame(width: 6, height: 6)
            case nil:
                EmptyView()
            }
        }
        .frame(width: 8, height: 8)
        .help(helpText)
    }

    private var helpText: String {
        switch state {
        case .working: "작업 중"
        case .needsYou: "답을 기다립니다"
        case .error: "오류"
        case .stopped: "멈춤 — 다시 열면 이어집니다"
        case nil: ""
        }
    }
}
