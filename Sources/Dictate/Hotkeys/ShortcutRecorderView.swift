import SwiftUI

struct ShortcutRecorderView: View {
    let keyboard: DictationKeyboard

    var body: some View {
        VStack(spacing: 6) {
            shortcut("Dictate", keys: keyboard.shortcut.displayLabel)
            shortcut("Enhance", keys: "Right ⌥ + Right ⌘")
            shortcut("Undo last paste", keys: "Right ⌥ + ⌫")
        }
    }

    private func shortcut(_ title: String, keys: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(keys)
                .foregroundStyle(.primary.opacity(0.85))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                )
        }
    }
}
