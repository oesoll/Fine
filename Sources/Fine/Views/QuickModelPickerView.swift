import SwiftUI

/// The session catalog still knows how to resume retired aliases. They cannot enter a new choice.
struct PickerCatalog {
    let models: [QuickModelOption]
    let providers: [QuickModelProvider]

    init(_ input: [QuickModelOption]) {
        let connected = input.filter { $0.provider.tier == .connected }
        models = connected
        let included = Set(connected.map(\.provider))
        providers = QuickModelProvider.allCases.filter(included.contains)
    }

    func matches(provider: QuickModelProvider, query: String) -> [QuickModelOption] {
        let words = query.split(whereSeparator: \.isWhitespace)
        if words.isEmpty { return models.filter { $0.provider == provider } }
        return models.filter { model in
            let haystack = "\(model.provider.title) \(model.displayName) \(model.id)"
            return words.allSatisfy { haystack.localizedCaseInsensitiveContains(String($0)) }
        }
    }
}

struct QuickModelPickerView: View {
    private let catalog: PickerCatalog
    @Binding var selectedModelID: String
    @Binding var isPresented: Bool
    let dismissOnSelect: Bool
    let onRefresh: (() -> Void)?
    var selectedEffort: Binding<QuickEffort>?
    let isLoading: Bool
    var harness: QuickHarness?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var provider: QuickModelProvider
    @State private var query = ""
    // Keep one keyboard target even when lazily built rows scroll out of the view.
    @FocusState private var listFocused: Bool
    @State private var focusedID: String?
    @FocusState private var editing: Bool
    @Namespace private var selection

    init(models: [QuickModelOption], selectedModelID: Binding<String>, isPresented: Binding<Bool>,
         dismissOnSelect: Bool = true, onRefresh: (() -> Void)? = nil,
         selectedEffort: Binding<QuickEffort>? = nil, isLoading: Bool = false, harness: QuickHarness? = nil) {
        let list = PickerCatalog(models)
        catalog = list
        _selectedModelID = selectedModelID
        _isPresented = isPresented
        self.dismissOnSelect = dismissOnSelect
        self.onRefresh = onRefresh
        self.selectedEffort = selectedEffort
        self.isLoading = isLoading
        self.harness = harness ?? models.first?.harness
        let selected = list.models.first { $0.id == selectedModelID.wrappedValue }
        _provider = State(initialValue: selected?.provider ?? list.providers.first ?? .claude)
    }

    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var showsSearch: Bool { catalog.models.count > 8 || catalog.providers.count > 1 }
    private var visibleModels: [QuickModelOption] { catalog.matches(provider: provider, query: query) }
    private var currentModel: QuickModelOption? { catalog.models.first { $0.id == selectedModelID } }
    private var effortChoices: [QuickEffort] {
        guard let model = currentModel, !model.isAuto else { return [] }
        return model.supportedEfforts
    }

    private var panelHeight: CGFloat {
        let rows = catalog.models.filter { $0.provider == provider }
        let list = rows.prefix(8).reduce(CGFloat(10)) { total, model in
            total + (model.isDefault || model.isAuto ? 50 : 36)
        }
        let footer: CGFloat = selectedEffort == nil || effortChoices.isEmpty ? 0 : 52
        let controls: CGFloat = showsSearch ? 44 : 0
        return min(376, max(84, list) + controls + footer + (dismissOnSelect ? 58 : 0))
    }

    var body: some View {
        VStack(spacing: 0) {
            if dismissOnSelect {
                FinePickerHeader(title: "모델 선택", subtitle: harness?.title ?? "",
                                 refreshLabel: "모델 목록 새로고침", onRefresh: onRefresh, isLoading: isLoading,
                                 onClose: { isPresented = false }, harness: harness)
            }
            if showsSearch { searchBar }
            modelList.layoutPriority(-1)
            if let selectedEffort, !effortChoices.isEmpty { effortBar(selectedEffort) }
        }
        .frame(maxWidth: FineTheme.pickerWidth)
        .frame(minHeight: 74, idealHeight: panelHeight, maxHeight: panelHeight)
        .onChange(of: catalog.providers) { _, updated in
            guard !updated.contains(provider), let first = updated.first else { return }
            provider = currentModel?.provider ?? first
        }
        .onChange(of: currentModel?.id) {
            if let currentModel {
                provider = currentModel.provider
                if !editing { focusedID = currentModel.id }
            }
        }
        .onChange(of: showsSearch) { if !showsSearch { query = "" } }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("모델 검색", text: $query)
                    .textFieldStyle(.plain).focused($editing)
                    .onSubmit { if let first = visibleModels.first { select(first) } }
                    .onKeyPress(.downArrow) {
                        guard let first = visibleModels.first else { return .ignored }
                        focusedID = first.id
                        listFocused = true
                        return .handled
                    }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("검색 지우기")
                }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
            if catalog.providers.count > 1 {
                Menu {
                    ForEach(catalog.providers) { item in
                        Button {
                            provider = item
                            query = ""
                        } label: {
                            if !searching && provider == item { Label(item.title, systemImage: "checkmark") }
                            else { Text(item.title) }
                        }
                    }
                } label: {
                    Text(searching ? "전체" : provider.title).lineLimit(1)
                }
                .fixedSize().accessibilityLabel("제공사")
            }
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 16).padding(.vertical, 5)
    }

    private func detail(for model: QuickModelOption) -> String? {
        if model.isDefault { return "터미널의 기본 설정 사용" }
        if model.isAuto { return "질문에 맞춰 모델과 생각 깊이 선택" }
        return searching && catalog.providers.count > 1 ? model.provider.title : nil
    }

    @ViewBuilder private var modelList: some View {
        let models = visibleModels
        if models.isEmpty {
            Text(isLoading ? "모델을 불러오는 중…" : searching ? "일치하는 모델이 없습니다" : "사용 가능한 모델이 없습니다")
                .font(.system(size: 13)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(models) { model in
                            FinePickerChoiceRow(
                                title: model.conciseDisplayName, detail: detail(for: model),
                                selected: selectedModelID == model.id, focused: listFocused && focusedID == model.id
                            ) { select(model) }
                            .id(model.id)
                            .focusable(false)
                            .help(model.id.isEmpty ? model.displayName : model.id)
                        }
                    }.padding(.horizontal, 8).padding(.vertical, 4)
                }
                .scrollBounceBehavior(.basedOnSize)
                .focusable()
                .focusEffectDisabled()
                .focused($listFocused)
                .onChange(of: models.map(\.id), initial: true) { _, ids in
                    guard let first = ids.first else { return }
                    let target = !searching && ids.contains(selectedModelID) ? selectedModelID : first
                    focusedID = target
                    reader.scrollTo(target)
                    if !editing { listFocused = true }
                }
                .onKeyPress(.return) {
                    guard let current = models.first(where: { $0.id == focusedID }) else { return .ignored }
                    select(current)
                    return .handled
                }
                .onChange(of: focusedID) { if let focusedID { reader.scrollTo(focusedID) } }
                .onMoveCommand { direction in
                    guard direction == .up || direction == .down,
                          let index = models.firstIndex(where: { $0.id == focusedID }) else { return }
                    let next = index + (direction == .up ? -1 : 1)
                    if next < 0 && showsSearch { editing = true }
                    else if models.indices.contains(next) { focusedID = models[next].id }
                }
            }
        }
    }

    private func select(_ model: QuickModelOption) {
        let same = selectedModelID == model.id
        selectedModelID = model.id
        if searching { query = "" }
        if dismissOnSelect && (same || selectedEffort == nil || model.isAuto || model.supportedEfforts.isEmpty) {
            isPresented = false
        }
    }

    private func effortBar(_ binding: Binding<QuickEffort>) -> some View {
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text("생각 깊이").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    effortButtons(binding)
                }.fixedSize()
                effortButtons(binding).fixedSize()
                Picker("생각 깊이", selection: binding) {
                    ForEach(effortChoices) { effort in Text(effort.displayName).tag(effort) }
                }.controlSize(.regular)
            }
            Spacer(minLength: 0)
            if dismissOnSelect {
                Button("완료") { isPresented = false }
                    .font(.system(size: 12, weight: .semibold))
                    .buttonStyle(.borderedProminent).controlSize(.regular)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.primary.opacity(0.035))
        .layoutPriority(1)
    }

    private func effortButtons(_ binding: Binding<QuickEffort>) -> some View {
        HStack(spacing: 2) {
            ForEach(effortChoices) { effort in
                let active = binding.wrappedValue == effort
                Button { binding.wrappedValue = effort } label: {
                    Text(effort.displayName)
                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 9).frame(height: 26)
                        .background {
                            if active {
                                Capsule().fill(FineTheme.pickerSelection)
                                    .matchedGeometryEffect(id: "effort", in: selection)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3).background(.primary.opacity(0.065), in: Capsule())
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 1), value: binding.wrappedValue)
        .accessibilityElement(children: .contain).accessibilityLabel("생각 깊이")
    }
}
