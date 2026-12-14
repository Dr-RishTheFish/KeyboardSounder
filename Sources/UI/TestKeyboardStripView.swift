import KeyboardSounderCore
import SwiftUI

/// Compact mechanical keycap strip for auditioning every KeyCategory in real time.
struct TestKeyboardStripView: View {
    var accentColor: Color = .purple
    var isMuted: Bool = false
    var onAudition: (KeyCategory) -> Void

    @State private var pressedCategory: KeyCategory?

    private struct KeycapSpec: Identifiable {
        let category: KeyCategory
        let label: String
        let legend: String
        let weight: CGFloat

        var id: KeyCategory { category }
    }

    private let keys: [KeycapSpec] = [
        KeycapSpec(category: .alpha, label: "Alpha", legend: "A", weight: 1.0),
        KeycapSpec(category: .space, label: "Space", legend: "␣", weight: 1.45),
        KeycapSpec(category: .enter, label: "Return", legend: "⏎", weight: 1.15),
        KeycapSpec(category: .backspace, label: "Delete", legend: "⌫", weight: 1.1),
        KeycapSpec(category: .modifier, label: "Shift", legend: "⇧", weight: 1.1),
        KeycapSpec(category: .capslock, label: "Caps", legend: "⇪", weight: 1.05)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(keys) { spec in
                    keycapButton(for: spec)
                }
            }

            if isMuted {
                Label("Output is currently muted by active status or rule; unmute to hear previews.", systemImage: "speaker.slash")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func keycapButton(for spec: KeycapSpec) -> some View {
        let isPressed = pressedCategory == spec.category
        return Button {
            triggerKeycap(spec.category)
        } label: {
            VStack(spacing: 2) {
                Text(spec.legend)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(isPressed ? accentColor : .primary)
                Text(spec.label)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isPressed ? accentColor.opacity(0.18) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isPressed ? accentColor.opacity(0.85) : Color.primary.opacity(0.14),
                        lineWidth: isPressed ? 1.5 : 1
                    )
            )
            .shadow(color: .black.opacity(isPressed ? 0.03 : 0.14), radius: isPressed ? 0.5 : 2, y: isPressed ? 0 : 1.5)
            .offset(y: isPressed ? 1.5 : 0)
        }
        .buttonStyle(.plain)
        .frame(minWidth: spec.category == .space ? 74 : 44, maxWidth: .infinity)
        .layoutPriority(Double(spec.weight))
        .accessibilityLabel("Audition \(spec.label) key")
    }

    private func triggerKeycap(_ category: KeyCategory) {
        withAnimation(.easeOut(duration: 0.06)) {
            pressedCategory = category
        }
        onAudition(category)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            if pressedCategory == category {
                withAnimation(.easeIn(duration: 0.12)) {
                    pressedCategory = nil
                }
            }
        }
    }
}
