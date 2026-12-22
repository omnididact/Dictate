import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case voice = "Voice & shortcuts"
    case streaming = "Output"
    case enhance = "Enhance prompt"
    case dictionary = "Dictionary"
    case history = "History"
    case engine = "Local engine"
    case versions = "Version history"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .voice: "mic"
        case .streaming: "waveform"
        case .enhance: "sparkles"
        case .dictionary: "book"
        case .history: "clock"
        case .engine: "cpu"
        case .versions: "list.bullet.rectangle"
        }
    }
}

struct NativeDarkSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 12)
            Button {
                withAnimation(.snappy(duration: 0.16)) {
                    configuration.isOn.toggle()
                }
            } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(
                            configuration.isOn
                                ? AnyShapeStyle(DictateTheme.processing)
                                : AnyShapeStyle(Color.white.opacity(0.16))
                        )
                        .overlay {
                            Capsule()
                                .strokeBorder(
                                    configuration.isOn
                                        ? Color.white.opacity(0.45)
                                        : Color.white.opacity(0.14),
                                    lineWidth: 0.65
                                )
                        }
                        .frame(width: 30, height: 17)

                    Circle()
                        .fill(.white)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .frame(width: 13, height: 13)
                        .padding(2)
                }
            }
            .buttonStyle(.plain)
        }
        // Read as one switch by VoiceOver rather than a label plus an unnamed button.
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) {
                configuration.label
            }
            .toggleStyle(.switch)
        }
    }
}

@Observable @MainActor
final class SettingsNavigationState {
    var selectedTab: SettingsTab = .general
}

struct SettingsWindowView: View {
    @Bindable var appState: AppState
    @Bindable var navigation: SettingsNavigationState

    @State var historyQuery = ""
    @State var copiedID: UUID?
    @State var confirmClear = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 186)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 0.75)

            contentPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 680, height: 500)
        .background(DictateTheme.surface)
        .environment(\.colorScheme, .dark)
        .onAppear {
            appState.refreshSystemState()
        }
    }

    private var sidebar: some View {
        ZStack(alignment: .topLeading) {
            DictateTheme.surface

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 9) {
                    DictateBrandIcon(size: 28)
                    Text("Dictate")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.top, 38)
                .padding(.horizontal, 14)

                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SettingsTab.allCases) { tab in
                        SidebarNavButton(
                            tab: tab,
                            selected: navigation.selectedTab == tab,
                            badge: tab == .history && !appState.history.isEmpty ? "\(appState.history.count)" : nil
                        ) {
                            navigation.selectedTab = tab
                        }
                    }
                }
                .padding(.horizontal, 10)

                Spacer(minLength: 0)
            }
        }
    }

    private var contentPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch navigation.selectedTab {
                case .general: generalPane
                case .voice: voicePane
                case .streaming: streamingPane
                case .enhance: enhancePane
                case .dictionary: dictionaryPane
                case .history: historyPane
                case .engine: enginePane
                case .versions: versionHistoryPane
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(DictateTheme.surface)
    }

    func paneHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.white)
    }

    func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white.opacity(0.62))
            .padding(.leading, 3)
            .padding(.bottom, -6)
    }

    func detailToggle(_ title: LocalizedStringKey, detail: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.64))
            }
        }
        .toggleStyle(NativeDarkSwitch())
    }
}

private struct SidebarNavButton: View {
    let tab: SettingsTab
    let selected: Bool
    let badge: String?
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: tab.symbol)
                    .resizable()
                    .scaledToFit()
                    .symbolRenderingMode(.monochrome)
                    .fontWeight(.medium)
                    .frame(width: 13.5, height: 13.5)
                    .foregroundStyle(selected ? .white : .white.opacity(0.74))

                Text(tab.rawValue)
                    .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? .white : .white.opacity(0.78))

                Spacer(minLength: 4)

                if let badge {
                    Text(badge)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(selected ? 0.78 : 0.62))
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(DictateTheme.processing)
                        .opacity(0.25)
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75)
                } else if hovered {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

struct SettingsGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVStack(spacing: 0) {
            content()
        }
        .background(Color.white.opacity(0.038), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
        }
    }
}

struct SettingsRow<Content: View>: View {
    var showDivider: Bool = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 10) {
            content()
        }
        .font(.system(size: 12.5))
        .foregroundStyle(.white.opacity(0.90))
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            if showDivider {
                Rectangle()
                    .fill(Color.white.opacity(0.065))
                    .frame(height: 0.65)
                    .padding(.horizontal, 13)
            }
        }
    }
}
