import SwiftUI
import MacLinkKit

struct MainControlView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var controller: BudsController

    var body: some View {
        VStack(spacing: 12) {
            if let banner = controller.statusBanner {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(MacLinkTheme.primaryText(scheme))
                    Text(banner)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(MacLinkTheme.onSurface(scheme))
                        .lineLimit(2)
                    Spacer()
                    Button {
                        controller.statusBanner = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(MacLinkTheme.pillBackground(scheme))
                )
            }

            deviceHeaderCard
            noiseControlCard

            if controller.isExpanded {
                VStack(spacing: 12) {
                    soundEffectsCard
                    deviceAndModesCard
                }
                .clipped()
                .transition(.opacity)
            }

            expandCollapseBar
        }
    }

    private var expandCollapseBar: some View {
        Button {
            withAnimation(.easeOut(duration: 0.18)) {
                controller.isExpanded.toggle()
            }
        } label: {
            HStack {
                Spacer()
                Image(systemName: controller.isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                Spacer()
            }
            .frame(height: 24)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(MacLinkTheme.cardBackground(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(MacLinkTheme.cardBorder(scheme), lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(controller.isExpanded ? "Show fewer controls" : "Show more controls")
    }

    // MARK: - Device Header Card

    private var deviceHeaderCard: some View {
        GlassCard(padding: 12, spacing: 0) {
            HStack(spacing: 12) {
                ProductThumbnailView()

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(controller.deviceName)
                            .font(.system(size: 16.5, weight: .medium))
                            .foregroundStyle(MacLinkTheme.onSurface(scheme))
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        statusPill
                    }

                    HStack(spacing: 12) {
                        if let left = controller.visibleLeftBatteryText {
                            Text(left)
                        }
                        if let right = controller.visibleRightBatteryText {
                            Text(right)
                        }
                        if let caseText = controller.visibleCaseBatteryText {
                            Text(caseText)
                        }
                        if controller.visibleLeftBatteryText == nil
                            && controller.visibleRightBatteryText == nil
                            && controller.visibleCaseBatteryText == nil {
                            Text(controller.connectionStatus == .connected ? "Active" : "Not connected")
                        }
                        if controller.connectionStatus == .disconnected {
                            Spacer(minLength: 4)
                            Button("Preview") {
                                controller.enterPreviewMode()
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(MacLinkTheme.primaryText(scheme))
                            .buttonStyle(.plain)
                        }
                    }
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                }
            }
        }
    }

    private var statusPill: some View {
        Button {
            switch controller.connectionStatus {
            case .disconnected:
                controller.connectIfAvailable()
            case .preview:
                controller.exitPreviewAndReconnect()
            case .connected, .connecting:
                controller.connectIfAvailable()
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
                Text(controller.connectionStatus.label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(MacLinkTheme.onSurface(scheme))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(MacLinkTheme.pillBackground(scheme))
            )
        }
        .buttonStyle(.plain)
        .help(controller.connectionStatus == .preview ? "Click to exit preview and reconnect" : "Click to refresh connection")
    }

    private var statusDotColor: Color {
        switch controller.connectionStatus {
        case .connected: MacLinkTheme.success
        case .connecting: MacLinkTheme.primaryContainer(scheme)
        case .preview: MacLinkTheme.warning
        case .disconnected: MacLinkTheme.outline(scheme)
        }
    }

    // MARK: - Noise Control Card

    private var noiseControlCard: some View {
        GlassCard(padding: 13, spacing: 11) {
            HStack {
                Text("Noise control")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                Spacer()
                Text(controller.ancStatusSubtitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MacLinkTheme.primaryText(scheme))
            }

            HStack(spacing: 8) {
                ancSegmentButton(mode: .anc, icon: "waveform.circle", label: "ANC")
                ancSegmentButton(mode: .off, icon: "minus.circle", label: "Off")
                ancSegmentButton(mode: .transparency, icon: "ear", label: "Transparency")
            }

            if controller.noiseMode == .anc || controller.noiseMode == .transparency {
                HStack(spacing: 6) {
                    if controller.noiseMode == .anc {
                        ForEach(ANCDepth.allCases) { depth in
                            let selected = controller.ancDepth == depth
                            Button {
                                controller.setNoiseMode(.anc, depth: depth)
                            } label: {
                                Text(depth.rawValue)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(
                                        selected
                                            ? MacLinkTheme.onPrimaryContainer(scheme)
                                            : MacLinkTheme.onSurfaceVariant(scheme)
                                    )
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule()
                                            .fill(
                                                selected
                                                    ? MacLinkTheme.primaryContainer(scheme)
                                                    : MacLinkTheme.pillBackground(scheme)
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Spacer()

                    if controller.profile.hasWindNoise {
                        Button {
                            controller.toggleWindNoiseReduction()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "wind")
                                    .font(.system(size: 10.5))
                                Text("Wind")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(
                                controller.windNoiseReduction
                                    ? MacLinkTheme.onPrimaryContainer(scheme)
                                    : MacLinkTheme.onSurfaceVariant(scheme)
                            )
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(
                                        controller.windNoiseReduction
                                            ? MacLinkTheme.primaryContainer(scheme)
                                            : MacLinkTheme.pillBackground(scheme)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .help("Wind noise reduction")
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.16), value: controller.noiseMode)
    }

    private func ancSegmentButton(mode: NoiseMode, icon: String, label: String) -> some View {
        let active = controller.noiseMode == mode
        return Button {
            controller.setNoiseMode(mode)
        } label: {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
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

    // MARK: - Sound Effects Card

    private var soundEffectsCard: some View {
        GlassCard(padding: 13, spacing: 11) {
            Text("Sound effects")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))

            // Dynamic audio toggle
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 14))
                    .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                    .frame(width: 20)
                Text("Dynamic audio")
                    .font(.system(size: 13))
                    .foregroundStyle(MacLinkTheme.onSurface(scheme))
                Spacer()
                PillToggle(isOn: controller.dynamicAudioEnabled, accessibilityLabel: "Dynamic audio") {
                    controller.toggleDynamicAudio()
                }
            }
            .padding(.vertical, 2)

            // EQ mode subview trigger
            navRow(
                icon: "chart.bar.fill",
                title: "EQ mode",
                subtitle: controller.eqSubtitle,
                subtitleAccent: true
            ) {
                controller.activeScreen = .eq
            }

            // Spatial Audio subview trigger
            navRow(
                icon: "person.wave.2",
                title: "Spatial Audio",
                subtitle: controller.spatialSubtitle,
                subtitleAccent: controller.spatialAudioEnabled
            ) {
                controller.activeScreen = .spatial
            }

            // Volume enhancer toggle
            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.2")
                    .font(.system(size: 14))
                    .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                    .frame(width: 20)
                Text("Volume enhancer")
                    .font(.system(size: 13))
                    .foregroundStyle(MacLinkTheme.onSurface(scheme))
                Spacer()
                PillToggle(isOn: controller.volumeEnhancerEnabled, accessibilityLabel: "Volume enhancer") {
                    controller.toggleVolumeEnhancer()
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Device & Modes Card

    private var deviceAndModesCard: some View {
        GlassCard(padding: 13, spacing: 11) {
            Text("Device & modes")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))

            navRow(
                icon: "rectangle.on.rectangle",
                title: "Dual-device connection",
                subtitle: controller.dualDeviceSubtitle,
                subtitleAccent: true
            ) {
                controller.activeScreen = .dualDevice
            }

            HStack(spacing: 10) {
                Image(systemName: "gamecontroller")
                    .font(.system(size: 14))
                    .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Game mode")
                        .font(.system(size: 13))
                        .foregroundStyle(MacLinkTheme.onSurface(scheme))
                    Text("Low-latency audio sync")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                }
                Spacer()
                PillToggle(isOn: controller.gameModeEnabled, accessibilityLabel: "Game mode") {
                    controller.toggleGameMode()
                }
            }
            .padding(.vertical, 2)

            HStack(spacing: 8) {
                utilityPill(icon: "waveform", label: "MindFlow") {
                    controller.activeScreen = .mindFlow
                }
                utilityPill(icon: "ear.badge.checkmark", label: "Fit test") {
                    controller.activeScreen = .fitTest
                }
                utilityPill(icon: "hand.tap", label: "Gestures") {
                    controller.activeScreen = .gestures
                }
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Shared Row Helpers

    private func navRow(
        icon: String,
        title: String,
        subtitle: String,
        subtitleAccent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14))
                    .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundStyle(MacLinkTheme.onSurface(scheme))
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(
                            subtitleAccent
                                ? MacLinkTheme.primaryText(scheme)
                                : MacLinkTheme.onSurfaceVariant(scheme)
                        )
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MacLinkTheme.onSurfaceVariant(scheme))
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func utilityPill(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(MacLinkTheme.onSurface(scheme))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(MacLinkTheme.pillBackground(scheme))
            )
        }
        .buttonStyle(.plain)
    }
}
