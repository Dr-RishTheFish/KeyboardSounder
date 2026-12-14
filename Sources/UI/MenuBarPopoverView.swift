import KeyboardSounderCore
import SwiftUI

/// Klack-inspired 356pt menu bar popover for instant switch selection, tone shaping,
/// volume, spatial/mouse toggles, and live stats.
struct MenuBarPopoverView: View {
    @Bindable var coordinator: AppCoordinator
    var onOpenSettings: () -> Void
    var onQuit: () -> Void

    private let switchColumns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    private var activeAccent: Color {
        Color(hex: coordinator.activeAccentHex)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if !coordinator.hasInputMonitoringPermission {
                permissionBanner
            }

            if let audioError = coordinator.audioErrorMessage {
                audioWarningBanner(audioError)
            }

            switchGridSection

            tonePadSection

            volumeSection

            featureChipsSection

            Divider()
                .opacity(0.6)

            footerSection
        }
        .padding(14)
        .frame(width: 356)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 10) {
            statusPill

            Spacer()

            Text(coordinator.settings.hotkeyBinding.displayString)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                )

            Toggle("", isOn: Binding(
                get: { coordinator.settings.isEnabled },
                set: { coordinator.setEnabled($0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(activeAccent)
            .accessibilityLabel("Enable keyboard sounds")
        }
    }

    private var statusPill: some View {
        let muted = coordinator.isEffectivelyMuted
        let dotColor: Color = muted ? .orange : .green
        let label = muted
            ? (coordinator.primaryMuteReason?.displayLabel ?? "Paused")
            : "Active"

        return HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
                .shadow(color: dotColor.opacity(0.55), radius: muted ? 0 : 4)

            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(muted ? .secondary : .primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(dotColor.opacity(muted ? 0.12 : 0.14))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(dotColor.opacity(0.28), lineWidth: 0.75)
        )
    }

    // MARK: - Permission & Error Banners

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("Input Monitoring Required")
                    .font(.system(size: 12, weight: .semibold))
            }

            Text("Allow KeyboardSounder in Privacy & Security to hear keystrokes across all apps.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("Grant Access") {
                    coordinator.requestInputMonitoringPermission()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(.orange)

                Button("Open Settings") {
                    coordinator.openInputMonitoringSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 1)
        )
    }

    private func audioWarningBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .font(.caption)
            Text(message)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.yellow.opacity(0.1))
        )
    }

    // MARK: - Switch Selector Cards

    private var switchGridSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Switch Profile")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.4)

                Spacer()

                Button {
                    coordinator.auditionKey(category: .alpha)
                } label: {
                    Label("Test Key", systemImage: "play.fill")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Audition the active keyboard switch")
            }

            if coordinator.keyboardPacks.isEmpty {
                HStack {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading sound packs…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80)
            } else if coordinator.keyboardPacks.count > 8 {
                ScrollView(.vertical, showsIndicators: true) {
                    switchCardsGrid
                }
                .frame(maxHeight: 224)
            } else {
                switchCardsGrid
            }
        }
    }

    private var switchCardsGrid: some View {
        LazyVGrid(columns: switchColumns, spacing: 8) {
            ForEach(coordinator.keyboardPacks) { pack in
                SwitchSelectorCard(
                    pack: pack,
                    isSelected: pack.id == coordinator.settings.selectedKeyboardPackID
                ) {
                    Task {
                        await coordinator.selectKeyboardPack(id: pack.id, audition: true)
                    }
                }
            }
        }
    }

    // MARK: - Tone Pad

    private var tonePadSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Tone & Pitch")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.4)

                Spacer()

                if abs(coordinator.settings.toneX) > 0.01 || abs(coordinator.settings.toneY) > 0.01 {
                    Button("Reset") {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                            coordinator.resetTone()
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(activeAccent)
                } else {
                    Text("Double-click to center")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }

            TonePadView(
                toneX: Binding(
                    get: { coordinator.settings.toneX },
                    set: { coordinator.setTone(x: $0, y: coordinator.settings.toneY) }
                ),
                toneY: Binding(
                    get: { coordinator.settings.toneY },
                    set: { coordinator.setTone(x: coordinator.settings.toneX, y: $0) }
                ),
                accentColor: activeAccent,
                height: 108
            )
        }
    }

    // MARK: - Volume

    private var volumeSection: some View {
        HStack(spacing: 8) {
            Image(systemName: volumeIconName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 16)

            Slider(
                value: Binding(
                    get: { coordinator.settings.masterVolume },
                    set: { coordinator.setMasterVolume($0) }
                ),
                in: 0...1
            )
            .tint(activeAccent)
            .accessibilityLabel("Master Volume")

            Text("\(Int(round(coordinator.settings.masterVolume * 100)))%")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
    }

    private var volumeIconName: String {
        if coordinator.settings.masterVolume <= 0.01 || coordinator.isEffectivelyMuted {
            return "speaker.slash.fill"
        } else if coordinator.settings.masterVolume < 0.45 {
            return "speaker.wave.1.fill"
        } else {
            return "speaker.wave.2.fill"
        }
    }

    // MARK: - Feature Chips & Mouse Menu

    private var featureChipsSection: some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                FeatureToggleChip(
                    title: "Spatial Audio",
                    systemImage: "headphones",
                    isOn: coordinator.settings.spatialAudioEnabled,
                    accent: activeAccent
                ) {
                    coordinator.setSpatialEnabled(!coordinator.settings.spatialAudioEnabled)
                }

                FeatureToggleChip(
                    title: "Mouse Sounds",
                    systemImage: "computermouse",
                    isOn: coordinator.settings.mouseSoundsEnabled,
                    accent: activeAccent
                ) {
                    coordinator.setMouseSoundsEnabled(!coordinator.settings.mouseSoundsEnabled)
                }
            }

            if !coordinator.mousePacks.isEmpty {
                HStack(spacing: 8) {
                    Text("Mouse Profile")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)

                    Spacer()

                    Menu {
                        Picker("Mouse Profile", selection: Binding(
                            get: { coordinator.settings.selectedMousePackID },
                            set: { newID in
                                Task {
                                    await coordinator.selectMousePack(id: newID, audition: true)
                                }
                            }
                        )) {
                            ForEach(coordinator.mousePacks) { mousePack in
                                Text("\(mousePack.name) — \(mousePack.subtitle)")
                                    .tag(mousePack.id)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        HStack(spacing: 4) {
                            Text(coordinator.selectedMousePack?.name ?? "Select Profile")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .frame(maxWidth: 185, alignment: .trailing)
                    .help(coordinator.selectedMousePack?.name ?? "Select Profile")
                    .opacity(coordinator.settings.mouseSoundsEnabled ? 1.0 : 0.6)

                    Button {
                        coordinator.auditionMouse()
                    } label: {
                        Image(systemName: "play.circle")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Audition selected mouse click sound")
                }
                .padding(.horizontal, 2)
            }
        }
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Text("\(coordinator.statsSnapshot.todayKeystrokes.formatted()) keys")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                Text("·")
                    .foregroundStyle(.tertiary)
                Text("\(Int(round(coordinator.statsSnapshot.currentWPM))) WPM")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(.secondary)

            Spacer()

            Button {
                onOpenSettings()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "gearshape")
                    Text("Settings")
                }
                .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .keyboardShortcut(",", modifiers: .command)
            .help("Open Settings (⌘,)")

            Button {
                onQuit()
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .keyboardShortcut("q", modifiers: .command)
            .help("Quit KeyboardSounder (⌘Q)")
            .accessibilityLabel("Quit KeyboardSounder")
        }
    }
}

// MARK: - Subviews

private struct SwitchSelectorCard: View {
    let pack: SoundPackSummary
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovering = false

    private var stemColor: Color {
        Color(hex: pack.accentHex)
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                // Mechanical MX-inspired switch stem indicator.
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(stemColor.opacity(0.2))
                        .frame(width: 22, height: 22)

                    Circle()
                        .fill(stemColor)
                        .frame(width: 11, height: 11)
                        .overlay(
                            Image(systemName: "plus")
                                .font(.system(size: 6.5, weight: .heavy))
                                .foregroundStyle(.white.opacity(0.85))
                        )
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4) {
                        Text(pack.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if !pack.isBuiltIn {
                            Circle()
                                .fill(stemColor)
                                .frame(width: 4.5, height: 4.5)
                                .help("Custom imported pack")
                        }
                    }

                    Text(pack.subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? stemColor.opacity(0.14)
                            : Color(nsColor: .controlBackgroundColor).opacity(isHovering ? 0.85 : 0.55)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? stemColor.opacity(0.8)
                            : Color.primary.opacity(isHovering ? 0.16 : 0.08),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct FeatureToggleChip: View {
    let title: String
    let systemImage: String
    let isOn: Bool
    let accent: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isOn ? accent : .secondary)

                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isOn ? .primary : .secondary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                Circle()
                    .fill(isOn ? accent : Color.primary.opacity(0.18))
                    .frame(width: 6, height: 6)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isOn ? accent.opacity(0.13) : Color(nsColor: .controlBackgroundColor).opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isOn ? accent.opacity(0.55) : Color.primary.opacity(0.08),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
    }
}
