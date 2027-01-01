import SwiftUI
import AppKit

/// Terminal view for a single session
struct AgentTerminalView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var session: TerminalSession
    @State private var choosingAccount = false

    // A single overlay owns Escape and scrim clicks. Leave the account list first,
    // keeping the draft model and effort until the user cancels or restarts.
    private var pickerPresented: Binding<Bool> {
        Binding(get: { session.isModelPickerPresented }, set: { presented in
            if !presented && choosingAccount { choosingAccount = false }
            else { session.isModelPickerPresented = presented }
        })
    }

    var body: some View {
        Group {
            if let error = session.startError {
                VStack(spacing: 12) {
                    Text(error)
                        .foregroundColor(.secondary)
                    HStack {
                        Button("다시 시도") {
                            session.restartIfDead()
                        }
                        if session.configuration.harness == .freehand, session.resumableSessionID != nil {
                            Button("구독 계정 변경") {
                                choosingAccount = true
                                session.isModelPickerPresented = true
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SessionTerminalWrapper(session: session)
            }
        }
        .fineOverlay(isPresented: pickerPresented, alignment: .bottom) {
            SessionModelPickerView(session: session, choosingAccount: $choosingAccount)
                .environmentObject(appState)
        }
        .onChange(of: session.isModelPickerPresented) {
            if !session.isModelPickerPresented {
                choosingAccount = false
                if appState.selectedSession === session { session.focusTerminal() }
            }
        }
    }
}

private struct SessionModelPickerView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var session: TerminalSession
    @Binding var choosingAccount: Bool
    @StateObject private var modelCatalog = QuickModelCatalog()
    @State private var selectedModelID: String
    @State private var selectedEffort: QuickEffort
    @State private var accounts: [FreehandAccount] = []
    @State private var selectedAccount: String?

    private var isFreehand: Bool { session.configuration.harness == .freehand }
    private var accountOptions: QuickAccountOptions {
        QuickAccountOptions(context: .freehandSession, accounts: accounts, selectedID: selectedAccount)
    }
    private var missingAccount: Bool { isFreehand && accountOptions.selected == nil }

    init(session: TerminalSession, choosingAccount: Binding<Bool>) {
        self.session = session
        _choosingAccount = choosingAccount
        _selectedModelID = State(initialValue: session.configuration.modelID)
        _selectedEffort = State(initialValue: session.configuration.effort)
        _selectedAccount = State(initialValue: session.configuration.account)
    }

    private var selectedModel: QuickModelOption? {
        modelCatalog.models.first { $0.id == selectedModelID }
    }

    private var canRestart: Bool {
        session.configuration.harness != .opencode && session.resumableSessionID != nil
    }

    var body: some View {
        ZStack {
            if isFreehand && choosingAccount {
                QuickAccountPickerView(
                    options: accountOptions,
                    onRefresh: { accounts = FreehandAccount.available() },
                    onClose: { choosingAccount = false }
                ) { id in
                    selectedAccount = id
                    choosingAccount = false
                }
            } else {
                modelForm
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: session.configuration.account) { selectedAccount = session.configuration.account }
        .onChange(of: selectedModelID) {
            guard let model = selectedModel,
                  !model.supportedEfforts.isEmpty,
                  !model.supportedEfforts.contains(selectedEffort) else { return }
            selectedEffort = model.supportedEfforts.contains(.high)
                ? .high
                : model.supportedEfforts.first ?? .high
        }
    }

    private var modelForm: some View {
        VStack(spacing: 0) {
            FinePickerHeader(
                title: isFreehand ? "모델 및 계정 변경" : "모델 변경",
                subtitle: subtitle, refreshLabel: "모델 목록 새로고침",
                onRefresh: refresh, isLoading: modelCatalog.isLoading,
                onClose: nil, harness: session.configuration.harness
            )
            .layoutPriority(1)

            if isFreehand {
                HStack {
                    Text("구독 계정").font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    QuickAccountButton(options: accountOptions) {
                        accounts = FreehandAccount.available()
                        choosingAccount = true
                    }
                    .frame(maxWidth: 220, alignment: .trailing)
                }
                .padding(.horizontal, 18).padding(.bottom, 6)
                .layoutPriority(1)
            }

            QuickModelPickerView(
                models: modelCatalog.models,
                selectedModelID: $selectedModelID,
                isPresented: .constant(true),
                dismissOnSelect: false,
                selectedEffort: $selectedEffort,
                isLoading: modelCatalog.isLoading,
                harness: session.configuration.harness
            )

            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("취소") {
                    session.isModelPickerPresented = false
                }
                .controlSize(.regular)
                Button(isFreehand ? "이 설정으로 재시작" : "이 모델로 재시작") {
                    if isFreehand, let selectedAccount {
                        accounts = FreehandAccount.available()
                        guard accounts.contains(where: { $0.id == selectedAccount }) else {
                            choosingAccount = true
                            return
                        }
                    }
                    let configuration = QuickSessionConfiguration(
                        harness: session.configuration.harness,
                        modelID: selectedModelID,
                        effort: selectedEffort,
                        proxyEnabled: session.configuration.proxyEnabled,
                        account: isFreehand ? selectedAccount : session.configuration.account
                    )
                    session.isModelPickerPresented = false
                    // Let the overlay leave the hierarchy before the session,
                    // and with it the terminal view, is replaced underneath it.
                    DispatchQueue.main.async {
                        _ = appState.restartSession(session, with: configuration)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(!canRestart || missingAccount)
                .help(missingAccount ? "사용 가능한 계정을 선택하세요" : (canRestart ? subtitle : restartHelp))
            }
            .padding(14)
            .layoutPriority(1)
        }
        .frame(maxWidth: FineTheme.pickerWidth)
    }

    private func refresh() {
        if isFreehand { accounts = FreehandAccount.available() }
        modelCatalog.refresh(harness: session.configuration.harness)
    }

    private var subtitle: String {
        switch session.configuration.harness {
        case .claude: return "같은 대화를 선택한 모델로 다시 시작합니다."
        case .codex: return "이 대화를 만든 계정으로 다시 시작합니다."
        case .opencode: return "OpenCode 세션은 터미널처럼 /models 명령으로 전환합니다."
        case .omp: return "같은 대화를 선택한 모델로 다시 시작합니다. 나머지 역할 모델은 omp 설정을 따릅니다."
        case .agy: return "같은 대화를 선택한 모델로 다시 시작합니다."
        case .freehand: return "이 대화만 다시 시작합니다."
        }
    }

    private var restartHelp: String {
        switch session.configuration.harness {
        case .claude: return "Claude가 세션 ID를 만들기 전에는 재시작할 수 없습니다"
        case .codex: return "Codex가 세션 ID를 만들기 전에는 재시작할 수 없습니다"
        case .opencode: return "OpenCode 세션은 앱에서 재시작하지 않습니다"
        case .omp: return "omp가 세션 ID를 만들기 전에는 재시작할 수 없습니다"
        case .freehand: return "Freehand 대화 ID를 확인한 뒤 재시작할 수 있습니다"
        case .agy: return "Antigravity가 대화 ID를 만들기 전에는 재시작할 수 없습니다 — 첫 메시지를 보낸 뒤에 됩니다"
        }
    }
}

/// 세션 소유 터미널 뷰를 SwiftUI에 안전하게 호스팅한다.
///
/// makeNSView는 매번 새 컨테이너(TerminalHostView)를 반환한다 — NavigationSplitView가
/// macOS에서 디테일 계층을 중복 인스턴스화해 유지하기 때문에, 세션의 단일 NSView를
/// 직접 반환하면 계층들끼리 뷰를 뺏고 결국 화면 밖 계층이 가져가 공백이 된다.
/// 대신 "윈도우에 실제로 붙어 있는" 컨테이너만 터미널 뷰를 인수(claim)한다.
struct SessionTerminalWrapper: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> TerminalHostView {
        let host = TerminalHostView()
        host.terminal = session.getOrCreateTerminal()
        _ = host.attachIfNeeded()
        return host
    }

    func updateNSView(_ host: TerminalHostView, context: Context) {
        host.terminal = session.getOrCreateTerminal()
        let attached = host.attachIfNeeded()
        // 포커스는 새로 붙은 실제 화면 계층에서만; 모델 피커나 인라인 이름 편집 중에는 뺏지 않는다.
        if attached, host.window != nil, !session.isModelPickerPresented,
           !(host.window?.firstResponder is NSTextView), !(host.window?.firstResponder is NSTextField) {
            session.focusTerminal()
        }
    }
}

/// 터미널 뷰를 담는 컨테이너. 윈도우에 붙은 컨테이너만 터미널을 소유한다.
final class TerminalHostView: NSView {
    weak var terminal: FineTerminalView?

    @discardableResult
    func attachIfNeeded() -> Bool {
        guard let terminal, window != nil else { return false }
        guard terminal.superview !== self else { return false }
        terminal.removeFromSuperview()
        terminal.translatesAutoresizingMaskIntoConstraints = false
        addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.topAnchor.constraint(equalTo: topAnchor),
            terminal.bottomAnchor.constraint(equalTo: bottomAnchor),
            terminal.leadingAnchor.constraint(equalTo: leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachIfNeeded()
    }

    override func layout() {
        super.layout()
        attachIfNeeded()
    }
}
