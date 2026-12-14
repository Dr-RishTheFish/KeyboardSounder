import AppKit
import KeyboardSounderCore
import SwiftUI

/// Multi-tab native macOS Settings window for General, Audio & Tone, Smart Rules,
/// Sound Packs management/audition, and Typing Statistics.
struct SettingsWindowView: View {
    @Bindable var coordinator: AppCoordinator

    var body: some View {
        TabView {
            GeneralSettingsTab(coordinator: coordinator)
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }

            AudioAndToneSettingsTab(coordinator: coordinator)
                .tabItem {
                    Label("Audio & Tone", systemImage: "speaker.wave.3")
                }

            SmartRulesSettingsTab(coordinator: coordinator)
                .tabItem {
                    Label("Smart Rules", systemImage: "wand.and.stars")
                }

            SoundPacksSettingsTab(coordinator: coordinator)
                .tabItem {
                    Label("Sound Packs", systemImage: "square.stack.3d.up")
                }

            StatsSettingsTab(coordinator: coordinator)
                .tabItem {
                    Label("Stats", systemImage: "chart.bar")
                }
        }
        .frame(minWidth: 620, minHeight: 460)
    }
}

// MARK: - General Tab

private struct GeneralSettingsTab: View {
    @Bindable var coordinator: AppCoordinator

    var body: some View {
        Form {
            Section("Sound Status") {
                Toggle("Enable Keyboard Sounder", isOn: Binding(
                    get: { coordinator.settings.isEnabled },
                    set: { coordinator.setEnabled($0) }
                ))

                Toggle("Play Sound on Key Repeat", isOn: Binding(
                    get: { coordinator.settings.keyRepeatSoundEnabled },
                    set: { coordinator.setKeyRepeatSoundEnabled($0) }
                ))
                .help("Trigger sound repeatedly when a key is held down.")
            }

            Section("Startup & Menu Bar") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Launch at Login", isOn: Binding(
                        get: { coordinator.isLaunchAtLoginEnabled },
                        set: { coordinator.setLaunchAtLogin($0) }
                    ))
                    if let error = coordinator.launchAtLoginErrorMessage {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Picker("Menu Bar Style", selection: Binding(
                    get: { coordinator.settings.menuBarIconStyle },
                    set: { coordinator.setMenuBarIconStyle($0) }
                )) {
                    ForEach(MenuBarIconStyle.allCases, id: \.self) { style in
                        Text(style.displayLabel).tag(style)
                    }
                }
            }

            Section("Global Shortcut") {
                HStack {
                    Text("Toggle Sound Hotkey")
                    Spacer()
                    HotkeyRecorderView(
                        binding: coordinator.settings.hotkeyBinding,
                        errorMessage: coordinator.hotkeyErrorMessage,
                        onChange: { coordinator.setHotkeyBinding($0) },
                        onResetDefault: { coordinator.resetHotkeyBinding() }
                    )
                }
            }

            Section("Permissions") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Input Monitoring")
                        Text("Required for global keyboard and mouse sound triggers.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if coordinator.hasInputMonitoringPermission {
                        Label("Granted", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.callout.weight(.medium))
                    } else {
                        HStack(spacing: 8) {
                            Button("Grant") {
                                coordinator.requestInputMonitoringPermission()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button("Open Settings") {
                                coordinator.openInputMonitoringSettings()
                            }
                            .controlSize(.small)
                        }
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accessibility")
                        Text("Optional system-level diagnostic access.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if coordinator.hasAccessibilityPermission {
                        Label("Granted", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.callout.weight(.medium))
                    } else {
                        Button("Open Settings") {
                            coordinator.openAccessibilitySettings()
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("Automation & URL Scheme") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Control KeyboardSounder from Shortcuts, Raycast, or terminal:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("keyboardsounder://toggle · pack/<id> · volume/<0-100> · spatial/on|off · mouse/on|off")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            coordinator.refreshPermissions()
        }
    }
}

// MARK: - Audio & Tone Tab

private struct AudioAndToneSettingsTab: View {
    @Bindable var coordinator: AppCoordinator

    private var activeAccent: Color {
        Color(hex: coordinator.activeAccentHex)
    }

    var body: some View {
        Form {
            Section("Output Routing") {
                Picker("Output Device", selection: Binding(
                    get: { coordinator.settings.selectedOutputDeviceUID },
                    set: { coordinator.setOutputDevice(uid: $0) }
                )) {
                    Text("System Default").tag(String?.none)
                    ForEach(coordinator.outputDevices) { device in
                        Text("\(device.name) (\(device.transportType))")
                            .tag(Optional(device.uid))
                    }
                    if let currentUID = coordinator.settings.selectedOutputDeviceUID,
                       !coordinator.outputDevices.contains(where: { $0.uid == currentUID }) {
                        Text("Disconnected Device (\(currentUID))")
                            .tag(Optional(currentUID))
                    }
                }
            }

            Section("Levels & Organic Variation") {
                sliderRow(
                    title: "Master Volume",
                    value: Binding(
                        get: { coordinator.settings.masterVolume },
                        set: { coordinator.setMasterVolume($0) }
                    ),
                    range: 0...1,
                    display: "\(Int(round(coordinator.settings.masterVolume * 100)))%"
                )

                sliderRow(
                    title: "Key-Up Volume Ratio",
                    value: Binding(
                        get: { coordinator.settings.keyUpVolumeRatio },
                        set: { coordinator.setKeyUpVolumeRatio($0) }
                    ),
                    range: 0...1,
                    display: "\(Int(round(coordinator.settings.keyUpVolumeRatio * 100)))%"
                )

                sliderRow(
                    title: "Pitch Randomization",
                    value: Binding(
                        get: { coordinator.settings.pitchJitter },
                        set: { coordinator.setPitchJitter($0) }
                    ),
                    range: 0...0.12,
                    display: String(format: "±%.1f%%", coordinator.settings.pitchJitter * 100)
                )
            }

            Section("2D Tone & Pitch Shaping") {
                VStack(alignment: .leading, spacing: 10) {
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
                        height: 164
                    )

                    HStack {
                        Text(String(format: "Pitch: %+d%%   EQ: %+d%%", Int(round(coordinator.settings.toneX * 100)), Int(round(coordinator.settings.toneY * 100))))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                        Spacer()

                        Button("Reset Tone") {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                                coordinator.resetTone()
                            }
                        }
                        .controlSize(.small)
                        .disabled(abs(coordinator.settings.toneX) < 0.01 && abs(coordinator.settings.toneY) < 0.01)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Spatial Audio & Mouse") {
                Toggle("Binaural Spatial Audio", isOn: Binding(
                    get: { coordinator.settings.spatialAudioEnabled },
                    set: { coordinator.setSpatialEnabled($0) }
                ))

                sliderRow(
                    title: "Stereo Width",
                    value: Binding(
                        get: { coordinator.settings.spatialWidth },
                        set: { coordinator.setSpatialWidth($0) }
                    ),
                    range: 0...1,
                    display: "\(Int(round(coordinator.settings.spatialWidth * 100)))%"
                )
                .disabled(!coordinator.settings.spatialAudioEnabled)

                Toggle("Mouse Click Sounds", isOn: Binding(
                    get: { coordinator.settings.mouseSoundsEnabled },
                    set: { coordinator.setMouseSoundsEnabled($0) }
                ))

                HStack {
                    Picker("Mouse Switch Profile", selection: Binding(
                        get: { coordinator.settings.selectedMousePackID },
                        set: { newID in
                            Task {
                                await coordinator.selectMousePack(id: newID, audition: true)
                            }
                        }
                    )) {
                        ForEach(coordinator.mousePacks) { pack in
                            Text("\(pack.name) — \(pack.subtitle)").tag(pack.id)
                        }
                    }

                    Button("Test Click") {
                        coordinator.auditionMouse()
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            coordinator.refreshAutomationConditions()
        }
    }

    private func sliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        display: String
    ) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .frame(width: 155, alignment: .leading)
            Slider(value: value, in: range)
                .tint(activeAccent)
            Text(display)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
        }
    }
}

// MARK: - Smart Rules Tab

private struct SmartRulesSettingsTab: View {
    @Bindable var coordinator: AppCoordinator
    @State private var manualBundleID = ""

    var body: some View {
        Form {
            Section("Active Status") {
                HStack {
                    if coordinator.activeMuteReasons.isEmpty {
                        Label("Active — Sounds are playing normally", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Label(
                            coordinator.activeMuteReasons.map(\.displayLabel).sorted().joined(separator: " · "),
                            systemImage: "speaker.slash.circle.fill"
                        )
                        .foregroundStyle(.orange)
                    }

                    Spacer()

                    Button("Refresh") {
                        coordinator.refreshAutomationConditions()
                    }
                    .controlSize(.small)
                }
            }

            Section("Automatic Muting Rules") {
                Toggle("Mute When Microphone Is Active", isOn: Binding(
                    get: { coordinator.settings.muteWhenMicActive },
                    set: { coordinator.setMuteWhenMicActive($0) }
                ))
                .help("Automatically mutes during calls, meetings, and voice recordings.")

                Toggle("Require Headphones or External Audio", isOn: Binding(
                    get: { coordinator.settings.requireHeadphones },
                    set: { coordinator.setRequireHeadphones($0) }
                ))
                .help("Only play sounds when headphones, Bluetooth, or external speakers are active.")

                Toggle("Mute When External Keyboard Active", isOn: Binding(
                    get: { coordinator.settings.muteOnExternalKeyboard },
                    set: { coordinator.setMuteOnExternalKeyboard($0) }
                ))
                .help("Silence software sounds while typing on a physical external mechanical keyboard.")

                Toggle("Pause When Mac Sleeps", isOn: Binding(
                    get: { coordinator.settings.pauseOnSleep },
                    set: { coordinator.setPauseOnSleep($0) }
                ))
            }

            Section("Detected Keyboards") {
                if coordinator.connectedKeyboards.isEmpty {
                    Text("No HID keyboards detected yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(coordinator.connectedKeyboards) { keyboard in
                        HStack {
                            Image(systemName: keyboard.isBuiltIn ? "laptopcomputer" : "keyboard")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(keyboard.name)
                                Text(keyboard.transport)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(keyboard.isBuiltIn ? "Built-in" : "External")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill((keyboard.isBuiltIn ? Color.secondary : Color.accentColor).opacity(0.14))
                                )
                        }
                    }
                }
            }

            Section("Excluded Applications") {
                HStack(spacing: 8) {
                    TextField("Bundle ID (e.g. com.apple.Terminal)", text: $manualBundleID)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            addManualBundleID()
                        }

                    Button("Add") {
                        addManualBundleID()
                    }
                    .disabled(manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Menu("Add Running App") {
                        let apps = runningSelectableApps
                        if apps.isEmpty {
                            Text("No other running apps available")
                        } else {
                            ForEach(apps, id: \.bundleID) { app in
                                Button(app.name) {
                                    coordinator.addExcludedBundleIdentifier(app.bundleID)
                                }
                            }
                        }
                    }
                    .fixedSize()
                }

                let excluded = coordinator.settings.excludedBundleIdentifiers.sorted()
                if excluded.isEmpty {
                    Text("No apps excluded. Keyboard sounds play in all apps.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(excluded, id: \.self) { bundleID in
                        HStack {
                            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                                    .resizable()
                                    .frame(width: 18, height: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(appURL.deletingPathExtension().lastPathComponent)
                                    Text(bundleID)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                Image(systemName: "app.dashed")
                                    .foregroundStyle(.secondary)
                                Text(bundleID)
                                    .font(.callout.monospaced())
                            }

                            Spacer()

                            Button(role: .destructive) {
                                coordinator.removeExcludedBundleIdentifier(bundleID)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove exclusion")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            coordinator.refreshAutomationConditions()
        }
    }

    private var runningSelectableApps: [(bundleID: String, name: String)] {
        let ownBundleID = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        var results: [(bundleID: String, name: String)] = []

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  let bundleID = app.bundleIdentifier,
                  bundleID != ownBundleID,
                  !coordinator.settings.excludedBundleIdentifiers.contains(bundleID),
                  seen.insert(bundleID).inserted else {
                continue
            }
            results.append((bundleID: bundleID, name: app.localizedName ?? bundleID))
        }

        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func addManualBundleID() {
        let trimmed = manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        coordinator.addExcludedBundleIdentifier(trimmed)
        manualBundleID = ""
    }
}

// MARK: - Sound Packs Tab

private struct SoundPacksSettingsTab: View {
    @Bindable var coordinator: AppCoordinator

    private var activeAccent: Color {
        Color(hex: coordinator.activeAccentHex)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Button {
                        Task {
                            await coordinator.importPackInteractive(.keyboard)
                        }
                    } label: {
                        Label("Import Keyboard…", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(coordinator.isImportingPack)

                    Button {
                        Task { await coordinator.importPackInteractive(.mouse) }
                    } label: {
                        Label("Import Mouse…", systemImage: "computermouse")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(coordinator.isImportingPack)

                    Button {
                        coordinator.revealCustomPacksFolder()
                    } label: {
                        Label("Open Packs Folder", systemImage: "folder")
                    }

                    if coordinator.isImportingPack {
                        ProgressView()
                            .controlSize(.small)
                    }

                    Spacer()
                }

                if let message = coordinator.packActionMessage {
                    HStack(spacing: 6) {
                        Image(systemName: coordinator.packActionIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(coordinator.packActionIsError ? .red : .green)
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(coordinator.packActionIsError ? .red : .secondary)
                        Spacer()
                        Button {
                            coordinator.packActionMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill((coordinator.packActionIsError ? Color.red : Color.green).opacity(0.1))
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Live Category Audition")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .tracking(0.4)

                    TestKeyboardStripView(
                        accentColor: activeAccent,
                        isMuted: coordinator.isEffectivelyMuted
                    ) { category in
                        coordinator.auditionKey(category: category)
                    }
                }
            }
            .padding(16)

            Divider()

            List {
                ForEach(coordinator.keyboardPacks) { pack in
                    let isSelected = pack.id == coordinator.settings.selectedKeyboardPackID
                    let stemColor = Color(hex: pack.accentHex)

                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(stemColor.opacity(0.2))
                                .frame(width: 26, height: 26)
                            Circle()
                                .fill(stemColor)
                                .frame(width: 12, height: 12)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(pack.name)
                                    .font(.headline)
                                Text(pack.isBuiltIn ? "Built-in" : "Custom")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        Capsule()
                                            .fill(Color.primary.opacity(0.08))
                                    )
                            }
                            Text(pack.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if isSelected {
                            Label("Active", systemImage: "checkmark.circle.fill")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(stemColor)
                        } else {
                            Button("Select") {
                                Task {
                                    await coordinator.selectKeyboardPack(id: pack.id, audition: true)
                                }
                            }
                            .controlSize(.small)
                        }

                        if !pack.isBuiltIn {
                            Button(role: .destructive) {
                                Task {
                                    await coordinator.deleteCustomKeyboardPack(id: pack.id)
                                }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Delete custom sound pack")
                        }
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Task {
                            await coordinator.selectKeyboardPack(id: pack.id, audition: true)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Stats Tab

private struct StatsSettingsTab: View {
    @Bindable var coordinator: AppCoordinator
    @State private var showResetConfirmation = false

    private var sortedUsage: [(packID: String, count: Int)] {
        coordinator.switchUsage
            .map { (packID: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
    }

    private var totalUsageCount: Int {
        max(1, sortedUsage.reduce(0) { $0 + $1.count })
    }

    var body: some View {
        Form {
            Section {
                Label(
                    "All metrics are aggregate counts stored locally. Zero typed characters or text are ever recorded.",
                    systemImage: "lock.shield"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section("Velocity & Volume") {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    spacing: 10
                ) {
                    StatMetricCard(
                        title: "Current WPM",
                        value: "\(Int(round(coordinator.statsSnapshot.currentWPM)))",
                        subtitle: "Peak \(Int(round(coordinator.statsSnapshot.peakWPM))) WPM"
                    )
                    StatMetricCard(
                        title: "Session Keystrokes",
                        value: coordinator.statsSnapshot.sessionKeystrokes.formatted(),
                        subtitle: "Since launch"
                    )
                    StatMetricCard(
                        title: "Today Keystrokes",
                        value: coordinator.statsSnapshot.todayKeystrokes.formatted(),
                        subtitle: "All-time \(coordinator.statsSnapshot.totalKeystrokes.formatted())"
                    )
                    StatMetricCard(
                        title: "Today Mouse Clicks",
                        value: coordinator.statsSnapshot.todayMouseClicks.formatted(),
                        subtitle: "All-time \(coordinator.statsSnapshot.totalMouseClicks.formatted())"
                    )
                }
                .padding(.vertical, 4)
            }

            Section("Switch Usage Breakdown") {
                if sortedUsage.isEmpty {
                    Text("Start typing to build your switch usage breakdown.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(sortedUsage, id: \.packID) { entry in
                        let summary = coordinator.keyboardPacks.first(where: { $0.id == entry.packID })
                        let name = summary?.name ?? entry.packID
                        let barColor = Color(hex: summary?.accentHex ?? "#9B6BFF")
                        let fraction = Double(entry.count) / Double(totalUsageCount)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Circle()
                                    .fill(barColor)
                                    .frame(width: 8, height: 8)
                                Text(name)
                                    .font(.callout.weight(.medium))
                                Spacer()
                                Text("\(entry.count.formatted()) (\(Int(round(fraction * 100)))%)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.primary.opacity(0.08))
                                    Capsule()
                                        .fill(barColor)
                                        .frame(width: max(6, proxy.size.width * fraction))
                                }
                            }
                            .frame(height: 6)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }

            Section {
                HStack {
                    Spacer()
                    Button("Reset All Stats", role: .destructive) {
                        showResetConfirmation = true
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Reset all typing statistics?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset All Stats", role: .destructive) {
                coordinator.resetStats()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This clears today, all-time, WPM peak, and switch usage counters.")
        }
    }
}

private struct StatMetricCard: View {
    let title: String
    let value: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
            Text(subtitle)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}
