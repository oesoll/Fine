import SwiftUI

struct QuickAccountOptions {
    enum Context {
        case newChat(QuickHarness)
        case freehandSession

        var harness: QuickHarness {
            switch self {
            case .newChat(let harness): harness
            case .freehandSession: .freehand
            }
        }

        var subtitle: String {
            switch self {
            case .newChat(.codex): "새 대화에만 적용됩니다."
            case .newChat: "새 대화에 사용할 구독 계정입니다."
            case .freehandSession: "재시작하면 이 대화에만 적용됩니다."
            }
        }
    }

    struct Choice: Identifiable, Hashable {
        let id: String?
        let title: String
        let detail: String?
        let symbol: String

        var fullTitle: String { detail.map { "\(title) · \($0)" } ?? title }
    }

    let context: Context
    let choices: [Choice]
    let selected: Choice?

    init(context: Context, accounts: [FreehandAccount], selectedID: String?) {
        self.context = context
        let fallback = context.harness == .codex
            ? Choice(id: nil, title: "자동 선택", detail: "Fine의 기본 설정 사용", symbol: "arrow.triangle.branch")
            : Choice(id: nil, title: "기본 로그인", detail: "Freehand 로그인 사용", symbol: "person.crop.circle")
        let labels = Dictionary(grouping: accounts, by: \.title)
        choices = [fallback] + accounts.map { account in
            let parts = account.label.components(separatedBy: " · ")
            let name = parts[0].isEmpty ? account.id : parts[0]
            var details = Array(parts.dropFirst())
            if let host = account.host { details.append(host) }
            if (labels[account.title]?.count ?? 0) > 1 { details.append(account.id) }
            return Choice(id: account.id, title: name,
                          detail: details.isEmpty ? nil : details.joined(separator: " · "),
                          symbol: account.host == nil ? "person" : "desktopcomputer")
        }
        // A stale ID must never check the nil row or silently change the saved preference.
        selected = choices.first { $0.id == selectedID }
    }

    var title: String { selected?.title ?? "계정 다시 선택" }
    var fullTitle: String {
        guard let selected, selected.id != nil else { return title }
        return selected.fullTitle
    }

    func moved(from current: Choice?, by offset: Int) -> Choice {
        let index = current.flatMap { choices.firstIndex(of: $0) } ?? 0
        return choices[min(max(0, index + offset), choices.count - 1)]
    }
}

struct QuickAccountButton: View {
    let options: QuickAccountOptions
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            FineControlPill(title: options.title) {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .buttonStyle(.finePress)
        .help("\(options.fullTitle)\n\(options.context.subtitle)")
        .accessibilityLabel("\(options.context.harness.title) 계정")
        .accessibilityValue(options.fullTitle)
    }
}

struct QuickAccountPickerView: View {
    let options: QuickAccountOptions
    let onRefresh: () -> Void
    let onClose: () -> Void
    let onSelect: (String?) -> Void
    @FocusState private var listFocused: Bool
    @State private var focused: QuickAccountOptions.Choice?
    @State private var listHeight: CGFloat = 300

    var body: some View {
        VStack(spacing: 0) {
            FinePickerHeader(
                title: "구독 계정 선택", subtitle: options.context.subtitle,
                refreshLabel: "계정 목록 새로고침", onRefresh: onRefresh, onClose: onClose,
                harness: options.context.harness
            )
            if options.selected == nil {
                Text("이전에 선택한 계정을 사용할 수 없습니다. 다른 계정을 선택하세요.")
                    .font(.system(size: 11, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.bottom, 6)
            }
            ScrollViewReader { reader in
                ScrollView {
                    rows.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: min(listHeight, options.selected == nil ? 240 : 286))
                .focusable()
                .focusEffectDisabled()
                .focused($listFocused)
                .onChange(of: options.choices, initial: true) { _, choices in
                    focused = options.selected ?? choices.first
                    listFocused = true
                }
                .onKeyPress(.return) {
                    guard let focused else { return .ignored }
                    onSelect(focused.id)
                    return .handled
                }
                .onChange(of: focused) { _, choice in
                    if let choice { reader.scrollTo(choice) }
                }
                .onMoveCommand { direction in
                    switch direction {
                    case .up: focused = options.moved(from: focused, by: -1)
                    case .down: focused = options.moved(from: focused, by: 1)
                    default: break
                    }
                }
            }
            Text("↑↓  이동      ↩  선택      esc  닫기")
                .font(FineHomeFont.caption).foregroundStyle(.secondary)
                .accessibilityHidden(true)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 16).frame(height: 30)
                .background(.primary.opacity(0.035))
        }
        .frame(maxWidth: FineTheme.pickerWidth)
    }

    private var rows: some View {
        VStack(spacing: 2) {
            ForEach(options.choices) { choice in
                let selected = options.selected == choice
                FinePickerChoiceRow(title: choice.title, detail: choice.detail, symbol: choice.symbol,
                                    selected: selected, focused: listFocused && focused == choice) {
                    onSelect(choice.id)
                }
                .id(choice)
                .focusable(false)
                .help(choice.fullTitle)
                .accessibilityLabel(choice.fullTitle)
                if choice.id == nil && options.choices.count > 1 {
                    Divider().padding(.horizontal, 12).padding(.vertical, 2)
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
    }
}
