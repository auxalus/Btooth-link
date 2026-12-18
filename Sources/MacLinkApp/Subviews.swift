import SwiftUI
import MacLinkKit

// MARK: - EQ Mode View

struct EQModeView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var controller: BudsController

    @State private var isEditingCustom = false
    @State private var draftName = "Custom 1"
    @State private var draftGains: [Int8] = [0, 0, 0, 0, 0, 0]
    @State private var editingPresetID: UInt8 = 0

    private let customFreqs: [UInt16] = [62, 250, 1000, 4000, 8000, 16000]

    var body: some View {
        VStack(spacing: 12) {
            SubviewHeader(title: "EQ mode") {
                if isEditingCustom {
                    isEditingCustom = false
                } else {
                    controller.activeScreen = .main
                }
            }

            if isEditingCustom {
                customEQEditor
            } else {
                builtInPresetsCard

                if controller.profile.hasDynamicSoundBands {
                    dynamicSoundBandsCard
                }

                if controller.profile.hasCustomEQ {
                    customPresetsCard
                }
            }
        }
    }

    private var builtInPresetsCard: some View {
        GlassCard(padding: 12, spacing: 6) {
            Text("Sound effects")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                .padding(.bottom, 2)

            ForEach(controller.profile.eqPresets) { preset in
                let isSelected = controller.customEQPresets.allSatisfy({ !$0.selected })
                    && controller.selectedEQPresetID == preset.id

                Button {
                    controller.selectEQPreset(preset.id)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: preset.iconName)
                            .font(.system(size: 13.5))
                            .foregroundStyle(
                                isSelected
                                    ? MacLinkTheme.primaryText(scheme)
                                    : MacLinkTheme.onSurfaceVariant(scheme)
                            )
                            .frame(width: 20)

                        Text(preset.name)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(MacLinkTheme.onSurface(scheme))

                        Spacer()

                        radioDot(selected: isSelected)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSelected ? MacLinkTheme.pillBackground(scheme) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var dynamicSoundBandsCard: some View {
        GlassCard(padding: 12, spacing: 8) {
            HStack {
                Text("Dynamic sound tuning")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                Spacer()
                Text("-5 to +5")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
            }

            bandSliderRow(title: "Low", band: 1, index: 0)
            bandSliderRow(title: "Mid", band: 2, index: 1)
            bandSliderRow(title: "High", band: 3, index: 2)
        }
    }

    private func bandSliderRow(title: String, band: Int, index: Int) -> some View {
        let current = controller.bassBandLevels[index]
        return HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(MacLinkTheme.onSurface(scheme))
                .frame(width: 34, alignment: .leading)

            Slider(
                value: Binding(
                    get: { Double(controller.bassBandLevels[index]) },
                    set: { controller.setBassBand(band: band, level: Int8($0.rounded())) }
                ),
                in: -5...5,
                step: 1
            )
            .tint(MacLinkTheme.primaryContainer(scheme))

            Text(current > 0 ? "+\(current)" : "\(current)")
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(MacLinkTheme.primaryText(scheme))
                .frame(width: 24, alignment: .trailing)
        }
    }

    private var customPresetsCard: some View {
        GlassCard(padding: 12, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Custom Equalizer")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MacLinkTheme.onSurface(scheme))
                    Text("Create a 6-band personal curve")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                }

                Spacer()

                Button {
                    editingPresetID = 0
                    draftName = "Custom \(controller.customEQPresets.count + 1)"
                    draftGains = [0, 0, 0, 0, 0, 0]
                    isEditingCustom = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(MacLinkTheme.onPrimaryContainer(scheme))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(MacLinkTheme.primaryContainer(scheme)))
                }
                .buttonStyle(.plain)
                .disabled(controller.customEQPresets.count >= 3)
            }

            if !controller.customEQPresets.isEmpty {
                Divider().opacity(0.3)
                ForEach(controller.customEQPresets) { custom in
                    HStack(spacing: 8) {
                        Button {
                            var selectedCopy = custom
                            selectedCopy.selected = true
                            controller.createOrSaveCustomEQ(selectedCopy)
                        } label: {
                            HStack(spacing: 8) {
                                radioDot(selected: custom.selected)
                                Text(custom.name)
                                    .font(.system(size: 12.5, weight: custom.selected ? .semibold : .regular))
                                    .foregroundStyle(MacLinkTheme.onSurface(scheme))
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            editingPresetID = custom.id
                            draftName = custom.name
                            draftGains = custom.bands.map(\.gainDb)
                            isEditingCustom = true
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 11.5))
                                .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                        }
                        .buttonStyle(.plain)

                        Button {
                            controller.deleteCustomEQ(custom)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11.5))
                                .foregroundStyle(MacLinkTheme.error)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private var customEQEditor: some View {
        GlassCard(padding: 14, spacing: 12) {
            TextField("Preset name", text: $draftName)
                .textFieldStyle(.roundedBorder)

            ForEach(0..<customFreqs.count, id: \.self) { idx in
                let freq = customFreqs[idx]
                let label = freq >= 1000 ? "\(freq / 1000)kHz" : "\(freq)Hz"
                HStack(spacing: 8) {
                    Text(label)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                        .frame(width: 44, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { Double(draftGains[idx]) },
                            set: { draftGains[idx] = Int8($0.rounded()) }
                        ),
                        in: -6...6,
                        step: 1
                    )
                    .tint(MacLinkTheme.primaryContainer(scheme))

                    Text(draftGains[idx] > 0 ? "+\(draftGains[idx])" : "\(draftGains[idx])")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(MacLinkTheme.primaryText(scheme))
                        .frame(width: 24, alignment: .trailing)
                }
            }

            HStack {
                Button("Cancel") {
                    isEditingCustom = false
                }
                .buttonStyle(.plain)
                .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))

                Spacer()

                Button {
                    let bands = zip(customFreqs, draftGains).map { CustomEQBand(frequencyHz: $0, gainDb: $1) }
                    let preset = CustomEQPreset(
                        id: editingPresetID,
                        name: draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Custom" : draftName,
                        selected: true,
                        minGain: -6,
                        maxGain: 6,
                        bands: bands
                    )
                    controller.createOrSaveCustomEQ(preset)
                    isEditingCustom = false
                } label: {
                    Text("Save & Apply")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(MacLinkTheme.onPrimaryContainer(scheme))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(MacLinkTheme.primaryContainer(scheme)))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func radioDot(selected: Bool) -> some View {
        Circle()
            .strokeBorder(
                selected ? MacLinkTheme.primaryContainer(scheme) : MacLinkTheme.outline(scheme),
                lineWidth: selected ? 5 : 2
            )
            .background(
                Circle().fill(selected ? Color.white : Color.clear)
            )
            .frame(width: 16, height: 16)
    }
}

// MARK: - Spatial Audio View

struct SpatialAudioView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var controller: BudsController
    @ObservedObject var audioEngine: AmbientAudioEngine

    var body: some View {
        VStack(spacing: 12) {
            SubviewHeader(title: "Spatial Audio") {
                controller.activeScreen = .main
            }

            GlassCard(padding: 16, spacing: 14) {
                VStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(MacLinkTheme.pillBackground(scheme))
                            .overlay(
                                Circle().strokeBorder(MacLinkTheme.cardBorder(scheme), lineWidth: 1)
                            )
                            .frame(width: 78, height: 78)

                        Image(systemName: controller.spatialAudioEnabled ? "person.wave.2.fill" : "cube.transparent")
                            .font(.system(size: 30, weight: .medium))
                            .foregroundStyle(MacLinkTheme.primaryText(scheme))
                    }

                    Button {
                        audioEngine.playSpatialDemo()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: audioEngine.isSpatialPreviewPlaying ? "stop.fill" : "waveform")
                                .font(.system(size: 12.5))
                            Text(audioEngine.isSpatialPreviewPlaying ? "Stop demo" : "Listen")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .foregroundStyle(MacLinkTheme.onSurface(scheme))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(MacLinkTheme.pillBackground(scheme)))
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 8) {
                        spatialOptionButton(title: "Off", icon: "speaker.slash", enabled: false)
                        spatialOptionButton(title: "Turn on", icon: "person.wave.2", enabled: true)
                    }
                }
                .frame(maxWidth: .infinity)
            }

            Text("Spatial audio rendering places you in an immersive 360° sound environment for supported music, video, and game apps.")
                .font(.system(size: 12))
                .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                .padding(.horizontal, 4)
        }
    }

    private func spatialOptionButton(title: String, icon: String, enabled: Bool) -> some View {
        let active = controller.spatialAudioEnabled == enabled
        return Button {
            controller.setSpatialAudio(enabled)
        } label: {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(
                active
                    ? MacLinkTheme.onPrimaryContainer(scheme)
                    : MacLinkTheme.onSurfaceVariant(scheme)
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(active ? MacLinkTheme.primaryContainer(scheme) : MacLinkTheme.pillBackground(scheme))
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Dual-Device Connection View

struct DualDeviceView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var controller: BudsController

    var body: some View {
        VStack(spacing: 12) {
            SubviewHeader(title: "Dual-device connection") {
                controller.activeScreen = .main
            }

            GlassCard(padding: 13, spacing: 0) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Dual-device connection")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(MacLinkTheme.onSurface(scheme))
                        Text("Switch audio seamlessly between 2 devices")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                    }
                    Spacer()
                    PillToggle(isOn: controller.dualDeviceEnabled, accessibilityLabel: "Dual-device connection") {
                        controller.toggleDualDevice()
                    }
                }
            }

            GlassCard(padding: 13, spacing: 8) {
                Text("Connection history")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))

                if controller.dualDevices.isEmpty {
                    Text("No paired device history reported yet.")
                        .font(.system(size: 12))
                        .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                        .padding(.vertical, 6)
                } else {
                    ForEach(controller.dualDevices) { entry in
                        HStack(spacing: 10) {
                            Image(systemName: entry.deviceIconName)
                                .font(.system(size: 14))
                                .foregroundStyle(
                                    entry.isThisDevice
                                        ? MacLinkTheme.primaryText(scheme)
                                        : MacLinkTheme.onSurfaceVariant(scheme)
                                )
                                .frame(width: 20)

                            Text(entry.name.isEmpty ? entry.displayMac : entry.name)
                                .font(.system(size: 13))
                                .foregroundStyle(MacLinkTheme.onSurface(scheme))
                                .lineLimit(1)

                            Spacer()

                            if entry.isThisDevice {
                                Text("This device")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(MacLinkTheme.primaryText(scheme))
                            } else {
                                Text(entry.connected ? "Connected" : "Not connected")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(
                                        entry.connected
                                            ? MacLinkTheme.success
                                            : MacLinkTheme.onSurfaceVariant(scheme)
                                    )

                                Menu {
                                    if entry.connected {
                                        Button("Disconnect") {
                                            controller.performDualDeviceAction(entry, action: .disconnect)
                                        }
                                    } else {
                                        Button("Connect") {
                                            controller.performDualDeviceAction(entry, action: .connect)
                                        }
                                    }
                                    Divider()
                                    Button("Forget", role: .destructive) {
                                        controller.performDualDeviceAction(entry, action: .forget)
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .font(.system(size: 13))
                                        .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
    }
}

// MARK: - MindFlow Mode View

struct MindFlowView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var controller: BudsController
    @ObservedObject var audioEngine: AmbientAudioEngine

    private let tracks = ["Rain & Thunder", "Ocean Waves", "Forest Night", "White Noise"]

    var body: some View {
        VStack(spacing: 12) {
            SubviewHeader(title: "MindFlow Mode") {
                controller.activeScreen = .main
            }

            GlassCard(padding: 15, spacing: 12) {
                Text("Ambient soundscapes tuned for deep focus and calm rest on Mac.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(tracks, id: \.self) { track in
                        let playing = audioEngine.playingTrack == track
                        Button {
                            controller.activeMindFlowTrack = track
                            audioEngine.toggleTrack(track)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: playing ? "pause.fill" : "play.fill")
                                    .font(.system(size: 10.5))
                                Text(track)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(
                                playing
                                    ? MacLinkTheme.onPrimaryContainer(scheme)
                                    : MacLinkTheme.onSurface(scheme)
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .padding(.horizontal, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(playing ? MacLinkTheme.primaryContainer(scheme) : MacLinkTheme.pillBackground(scheme))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let current = audioEngine.playingTrack {
                    HStack {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacLinkTheme.primaryText(scheme))
                        Text("Playing \(current)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                        Spacer()
                        Button("Stop") {
                            audioEngine.stop()
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(MacLinkTheme.primaryText(scheme))
                    }
                    .padding(.top, 2)
                }
            }
        }
    }
}

// MARK: - Earbud Fit Test View

struct FitTestView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var controller: BudsController

    var body: some View {
        VStack(spacing: 12) {
            SubviewHeader(title: "Earbud fit test") {
                controller.stopFitTest()
                controller.activeScreen = .main
            }

            GlassCard(padding: 16, spacing: 14) {
                VStack(spacing: 14) {
                    Image(systemName: "ear.badge.checkmark")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(MacLinkTheme.primaryText(scheme))

                    switch controller.fitTestStatus {
                    case .idle:
                        Text("Ensure both earbuds are seated snugly to verify acoustic seal and bass response.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                            .multilineTextAlignment(.center)

                        Button {
                            controller.startFitTest()
                        } label: {
                            Text("Start Fit Test")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(MacLinkTheme.onPrimaryContainer(scheme))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 9)
                                .background(Capsule().fill(MacLinkTheme.primaryContainer(scheme)))
                        }
                        .buttonStyle(.plain)

                    case .running:
                        ProgressView()
                            .controlSize(.regular)
                        Text("Playing acoustic test tone… keep both earbuds in your ears.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                            .multilineTextAlignment(.center)

                        Button {
                            controller.stopFitTest()
                        } label: {
                            Text("Cancel")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(MacLinkTheme.onSurface(scheme))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(MacLinkTheme.pillBackground(scheme)))
                        }
                        .buttonStyle(.plain)

                    case .completed(let left, let right):
                        HStack(spacing: 12) {
                            fitBadge(ear: "Left", code: left)
                            fitBadge(ear: "Right", code: right)
                        }

                        Button {
                            controller.startFitTest()
                        } label: {
                            Text("Test Again")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(MacLinkTheme.onPrimaryContainer(scheme))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(MacLinkTheme.primaryContainer(scheme)))
                        }
                        .buttonStyle(.plain)

                    case .failed(let message):
                        Text(message)
                            .font(.system(size: 12))
                            .foregroundStyle(MacLinkTheme.error)
                            .multilineTextAlignment(.center)

                        Button {
                            controller.startFitTest()
                        } label: {
                            Text("Retry Fit Test")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(MacLinkTheme.onPrimaryContainer(scheme))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(MacLinkTheme.primaryContainer(scheme)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func fitBadge(ear: String, code: FitResultCode?) -> some View {
        let (label, color): (String, Color) = switch code {
        case .good: ("Good fit", MacLinkTheme.success)
        case .average: ("Adjust fit", MacLinkTheme.warning)
        case .poor: ("Poor seal", MacLinkTheme.error)
        case nil: ("No result", MacLinkTheme.onSurfaceVariant(scheme))
        }

        return VStack(spacing: 4) {
            Text(ear)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(MacLinkTheme.pillBackground(scheme))
        )
    }
}

// MARK: - Gestures & Button Settings View

struct GesturesView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var controller: BudsController
    @State private var selectedSide: UInt8 = 1 // 1 Left, 2 Right

    var body: some View {
        VStack(spacing: 12) {
            SubviewHeader(title: "Gestures") {
                controller.activeScreen = .main
            }

            HStack(spacing: 8) {
                sideTab(side: 1, title: "Left earbud")
                sideTab(side: 2, title: "Right earbud")
            }

            GlassCard(padding: 13, spacing: 8) {
                ForEach(GestureActionKind.allCases) { kind in
                    let currentCode = controller.gestureFunction(device: selectedSide, action: kind)
                    let options = GestureFunction.allowedFunctions(for: kind, profile: controller.profile)

                    HStack {
                        Text(kind.title)
                            .font(.system(size: 13))
                            .foregroundStyle(MacLinkTheme.onSurface(scheme))
                        Spacer()
                        Menu {
                            ForEach(options) { fn in
                                Button {
                                    controller.updateGesture(device: selectedSide, action: kind, function: fn)
                                } label: {
                                    HStack {
                                        Text(fn.title)
                                        if fn.rawValue == currentCode {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(GestureFunction.label(for: currentCode))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(MacLinkTheme.primaryText(scheme))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10))
                                    .foregroundStyle(MacLinkTheme.primaryText(scheme))
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    .padding(.vertical, 3)
                }
            }

            GlassCard(padding: 13, spacing: 9) {
                Text("Touch & hold noise cycle")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))

                HStack(spacing: 8) {
                    holdCycleToggle(label: "ANC", bit: 3)
                    holdCycleToggle(label: "Off", bit: 0)
                    holdCycleToggle(label: "Transparency", bit: 1)
                }
            }

            GlassCard(padding: 12, spacing: 0) {
                HStack {
                    Button {
                        controller.toggleFindEarbuds()
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: controller.isRingingBuds ? "bell.slash.fill" : "bell.and.waves.left.and.right.fill")
                                .font(.system(size: 13))
                            Text(controller.isRingingBuds ? "Stop ringing" : "Find my earbuds")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(controller.isRingingBuds ? MacLinkTheme.error : MacLinkTheme.primaryText(scheme))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    if let fw = controller.firmwareVersion {
                        Text("FW \(fw)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                    }
                }
            }
        }
    }

    private func sideTab(side: UInt8, title: String) -> some View {
        let active = selectedSide == side
        return Button {
            selectedSide = side
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(
                    active
                        ? MacLinkTheme.onPrimaryContainer(scheme)
                        : MacLinkTheme.onSurfaceVariant(scheme)
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(active ? MacLinkTheme.primaryContainer(scheme) : MacLinkTheme.pillBackground(scheme))
                )
        }
        .buttonStyle(.plain)
    }

    private func holdCycleToggle(label: String, bit: Int) -> some View {
        let bitMask = UInt32(1 << bit)
        let active = (controller.holdCycleMask & bitMask) != 0
        return Button {
            let next = active ? (controller.holdCycleMask & ~bitMask) : (controller.holdCycleMask | bitMask)
            // Enforce at least 1 mode selected
            if next != 0 {
                controller.setHoldCycleMask(next)
            }
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(
                    active
                        ? MacLinkTheme.onPrimaryContainer(scheme)
                        : MacLinkTheme.onSurfaceVariant(scheme)
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(active ? MacLinkTheme.primaryContainer(scheme) : MacLinkTheme.pillBackground(scheme))
                )
        }
        .buttonStyle(.plain)
    }
}
