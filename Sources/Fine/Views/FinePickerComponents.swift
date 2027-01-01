import SwiftUI

struct FinePickerHeader: View {
    let title: String
    let subtitle: String
    let refreshLabel: String
    let onRefresh: (() -> Void)?
    var isLoading = false
    let onClose: (() -> Void)?
    var harness: QuickHarness?

    var body: some View {
        HStack(spacing: 10) {
            if let harness {
                Image(harness.rawValue, bundle: .module)
                    .renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: 12))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if let onRefresh {
                    if isLoading {
                        ProgressView().controlSize(.small).frame(width: 28, height: 28)
                            .accessibilityLabel("목록 확인 중")
                    } else {
                        icon("arrow.clockwise", label: refreshLabel, action: onRefresh)
                    }
                }
                if let onClose { icon("xmark", label: "\(title) 닫기", action: onClose) }
            }
        }
        .padding(.horizontal, 16).padding(.top, 13).padding(.bottom, 9)
    }

    private func icon(_ name: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 12, weight: .medium))
                .frame(width: 28, height: 28).background(.primary.opacity(0.065), in: Circle())
                .contentShape(Circle())
        }.buttonStyle(.finePress).help(label).accessibilityLabel(label)
    }
}

/// Selection, keyboard focus and hover are independent. Only a committed row carries a check.
struct FinePickerChoiceRow: View {
    let title: String
    let detail: String?
    var symbol: String?
    let selected: Bool
    var focused = false
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: FineTheme.pickerRowRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: 11) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(selected ? FineTheme.pickerAccent : .secondary)
                        .frame(width: 28, height: 28)
                        .background(.primary.opacity(0.055), in: Circle())
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading).lineLimit(2).truncationMode(.tail)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(FineTheme.pickerAccent)
                    .opacity(selected ? 1 : 0).accessibilityHidden(true)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: symbol == nil ? 34 : 46, alignment: .leading)
            .background {
                shape.fill(selected ? FineTheme.pickerAccent.opacity(0.12) :
                            hovering || focused ? FineTheme.hoverFill : .clear)
                shape.strokeBorder(FineTheme.pickerAccent.opacity(focused && !selected ? 0.58 :
                                                                  selected ? 0.2 : 0), lineWidth: 1)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
