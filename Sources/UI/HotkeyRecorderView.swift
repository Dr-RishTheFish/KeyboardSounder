import AppKit
import Carbon.HIToolbox
import KeyboardSounderCore
import SwiftUI

/// Interactive hotkey recorder pill supporting custom Carbon `HotkeyBinding` capture.
struct HotkeyRecorderView: View {
    let binding: HotkeyBinding
    var errorMessage: String?
    var onChange: (HotkeyBinding) -> Void
    var onResetDefault: () -> Void

    @State private var isRecording = false
    @State private var pendingModifiersText: String = ""

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    isRecording.toggle()
                    pendingModifiersText = ""
                } label: {
                    HStack(spacing: 6) {
                        if isRecording {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 6, height: 6)
                            Text(pendingModifiersText.isEmpty ? "Press shortcut…" : "\(pendingModifiersText)…")
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                        } else {
                            Text(binding.displayString)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(minWidth: 112)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isRecording ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                isRecording ? Color.accentColor : Color.primary.opacity(0.16),
                                lineWidth: isRecording ? 1.5 : 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .background(
                    HotkeyCaptureRepresentable(
                        isRecording: $isRecording,
                        pendingModifiersText: $pendingModifiersText,
                        onCapture: { newBinding in
                            onChange(newBinding)
                        }
                    )
                    .frame(width: 1, height: 1)
                )
                .help("Click to record a new global shortcut. Press Escape to cancel.")
                .onDisappear {
                    isRecording = false
                    pendingModifiersText = ""
                }

                if binding != HotkeyBinding.default {
                    Button("Reset") {
                        isRecording = false
                        onResetDefault()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
    }
}

private struct HotkeyCaptureRepresentable: NSViewRepresentable {
    @Binding var isRecording: Bool
    @Binding var pendingModifiersText: String
    var onCapture: (HotkeyBinding) -> Void

    func makeNSView(context: Context) -> HotkeyCaptureNSView {
        let view = HotkeyCaptureNSView()
        view.onUpdateRecording = { active in
            if isRecording != active {
                isRecording = active
            }
        }
        view.onUpdateModifiers = { text in
            pendingModifiersText = text
        }
        view.onCapture = onCapture
        return view
    }

    func updateNSView(_ nsView: HotkeyCaptureNSView, context: Context) {
        nsView.isRecordingActive = isRecording
        nsView.onUpdateRecording = { active in
            if isRecording != active {
                isRecording = active
            }
        }
        nsView.onUpdateModifiers = { text in
            pendingModifiersText = text
        }
        nsView.onCapture = onCapture

        if isRecording, let window = nsView.window, window.firstResponder !== nsView {
            Task { @MainActor [weak nsView, weak window] in
                guard let nsView, let window else { return }
                window.makeFirstResponder(nsView)
            }
        } else if !isRecording, let window = nsView.window, window.firstResponder === nsView {
            Task { @MainActor [weak window] in
                window?.makeFirstResponder(nil)
            }
        }
    }
}

@MainActor
private final class HotkeyCaptureNSView: NSView {
    var isRecordingActive = false
    var onUpdateRecording: ((Bool) -> Void)?
    var onUpdateModifiers: ((String) -> Void)?
    var onCapture: ((HotkeyBinding) -> Void)?

    override var acceptsFirstResponder: Bool { isRecordingActive }

    override func resignFirstResponder() -> Bool {
        if isRecordingActive {
            isRecordingActive = false
            onUpdateModifiers?("")
            onUpdateRecording?(false)
        }
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecordingActive else {
            return super.performKeyEquivalent(with: event)
        }
        return handleKeyEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        guard isRecordingActive else {
            super.keyDown(with: event)
            return
        }
        if !handleKeyEvent(event) {
            super.keyDown(with: event)
        }
    }

    override func flagsChanged(with event: NSEvent) {
        guard isRecordingActive else {
            super.flagsChanged(with: event)
            return
        }
        let carbon = Self.carbonModifiers(from: event.modifierFlags)
        onUpdateModifiers?(Self.modifierGlyphs(for: carbon))
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        // Escape without modifiers cancels recording.
        let relevantFlags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == UInt16(kVK_Escape), relevantFlags.isEmpty {
            isRecordingActive = false
            onUpdateModifiers?("")
            onUpdateRecording?(false)
            return true
        }

        // Ignore pure modifier keys if sent via keyDown.
        if Self.modifierKeyCodes.contains(event.keyCode) {
            return true
        }

        let carbonMods = Self.carbonModifiers(from: relevantFlags)
        let isFunctionKey = Self.functionKeyCodes.contains(event.keyCode)
        let hasPrimaryModifier = relevantFlags.contains(.command) || relevantFlags.contains(.control) || relevantFlags.contains(.option)

        // Require at least one primary modifier (unless it's a function key).
        guard hasPrimaryModifier || isFunctionKey else {
            NSSound.beep()
            return true
        }

        let keyLabel = Self.keyDisplayString(for: event)
        let display = Self.modifierGlyphs(for: carbonMods) + keyLabel
        let newBinding = HotkeyBinding(
            keyCode: UInt32(event.keyCode),
            modifiers: carbonMods,
            displayString: display
        )

        isRecordingActive = false
        onUpdateModifiers?("")
        onUpdateRecording?(false)
        onCapture?(newBinding)
        return true
    }

    private static let modifierKeyCodes: Set<UInt16> = [
        UInt16(kVK_Command),
        UInt16(kVK_RightCommand),
        UInt16(kVK_Shift),
        UInt16(kVK_RightShift),
        UInt16(kVK_Option),
        UInt16(kVK_RightOption),
        UInt16(kVK_Control),
        UInt16(kVK_RightControl),
        UInt16(kVK_CapsLock),
        UInt16(kVK_Function)
    ]

    private static let functionKeyCodes: Set<UInt16> = [
        UInt16(kVK_F1), UInt16(kVK_F2), UInt16(kVK_F3), UInt16(kVK_F4),
        UInt16(kVK_F5), UInt16(kVK_F6), UInt16(kVK_F7), UInt16(kVK_F8),
        UInt16(kVK_F9), UInt16(kVK_F10), UInt16(kVK_F11), UInt16(kVK_F12)
    ]

    private static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        return mask
    }

    private static func modifierGlyphs(for carbonModifiers: UInt32) -> String {
        var result = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { result += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { result += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { result += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { result += "⌘" }
        return result
    }

    private static func keyDisplayString(for event: NSEvent) -> String {
        if let special = specialKeyNames[event.keyCode] {
            return special
        }
        if let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
            let trimmed = chars.uppercased()
            if trimmed == " " {
                return "Space"
            }
            return trimmed
        }
        return "Key\(event.keyCode)"
    }

    private static let specialKeyNames: [UInt16: String] = [
        UInt16(kVK_ANSI_A): "A", UInt16(kVK_ANSI_B): "B", UInt16(kVK_ANSI_C): "C",
        UInt16(kVK_ANSI_D): "D", UInt16(kVK_ANSI_E): "E", UInt16(kVK_ANSI_F): "F",
        UInt16(kVK_ANSI_G): "G", UInt16(kVK_ANSI_H): "H", UInt16(kVK_ANSI_I): "I",
        UInt16(kVK_ANSI_J): "J", UInt16(kVK_ANSI_K): "K", UInt16(kVK_ANSI_L): "L",
        UInt16(kVK_ANSI_M): "M", UInt16(kVK_ANSI_N): "N", UInt16(kVK_ANSI_O): "O",
        UInt16(kVK_ANSI_P): "P", UInt16(kVK_ANSI_Q): "Q", UInt16(kVK_ANSI_R): "R",
        UInt16(kVK_ANSI_S): "S", UInt16(kVK_ANSI_T): "T", UInt16(kVK_ANSI_U): "U",
        UInt16(kVK_ANSI_V): "V", UInt16(kVK_ANSI_W): "W", UInt16(kVK_ANSI_X): "X",
        UInt16(kVK_ANSI_Y): "Y", UInt16(kVK_ANSI_Z): "Z",
        UInt16(kVK_ANSI_0): "0", UInt16(kVK_ANSI_1): "1", UInt16(kVK_ANSI_2): "2",
        UInt16(kVK_ANSI_3): "3", UInt16(kVK_ANSI_4): "4", UInt16(kVK_ANSI_5): "5",
        UInt16(kVK_ANSI_6): "6", UInt16(kVK_ANSI_7): "7", UInt16(kVK_ANSI_8): "8",
        UInt16(kVK_ANSI_9): "9",
        UInt16(kVK_Space): "Space",
        UInt16(kVK_Return): "↩",
        UInt16(kVK_Tab): "⇥",
        UInt16(kVK_Delete): "⌫",
        UInt16(kVK_ForwardDelete): "⌦",
        UInt16(kVK_UpArrow): "↑",
        UInt16(kVK_DownArrow): "↓",
        UInt16(kVK_LeftArrow): "←",
        UInt16(kVK_RightArrow): "→",
        UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3", UInt16(kVK_F4): "F4",
        UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6", UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8",
        UInt16(kVK_F9): "F9", UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12"
    ]
}
