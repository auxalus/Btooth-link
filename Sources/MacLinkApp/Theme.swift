import SwiftUI
import AppKit

enum MacLinkTheme {
    static func cardBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.075)
            : Color.white.opacity(0.32)
    }

    static func pillBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.11)
            : Color.black.opacity(0.065)
    }

    static func cardBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.15)
            : Color.white.opacity(0.48)
    }

    static func primaryContainer(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x3E / 255, green: 0x90 / 255, blue: 0xFF / 255).opacity(0.92)
            : Color(red: 0x00 / 255, green: 0x6A / 255, blue: 0xFF / 255).opacity(0.92)
    }

    static func onPrimaryContainer(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x00 / 255, green: 0x1E / 255, blue: 0x43 / 255)
            : Color.white
    }

    static func primaryText(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x9C / 255, green: 0xC2 / 255, blue: 0xFF / 255)
            : Color(red: 0x00 / 255, green: 0x56 / 255, blue: 0xCC / 255)
    }

    static func onSurface(_ scheme: ColorScheme) -> Color {
        Color.primary
    }

    static func onSurfaceVariant(_ scheme: ColorScheme) -> Color {
        Color.primary.opacity(scheme == .dark ? 0.72 : 0.68)
    }

    static func outline(_ scheme: ColorScheme) -> Color {
        Color.primary.opacity(0.42)
    }

    static let success = Color(red: 0x34 / 255, green: 0xC7 / 255, blue: 0x59 / 255)
    static let warning = Color(red: 0xFF / 255, green: 0xB6 / 255, blue: 0x91 / 255)
    static let error = Color(red: 0xFF / 255, green: 0xB4 / 255, blue: 0xAB / 255)
}

struct GlassCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let padding: CGFloat
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(padding: CGFloat = 14, spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.padding = padding
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(padding)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(MacLinkTheme.cardBackground(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(MacLinkTheme.cardBorder(scheme), lineWidth: 0.75)
        )
    }
}

struct PillToggle: View {
    @Environment(\.colorScheme) private var scheme
    let isOn: Bool
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? MacLinkTheme.primaryContainer(scheme) : MacLinkTheme.pillBackground(scheme))
                    .frame(width: 44, height: 24)
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isOn ? Color.clear : MacLinkTheme.cardBorder(scheme),
                                lineWidth: 0.75
                            )
                    )

                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                    .frame(width: 16, height: 16)
                    .padding(.horizontal, 4)
            }
            .animation(.easeOut(duration: 0.14), value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

struct SubviewHeader: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onBack) {
                Image(systemName: "arrow.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MacLinkTheme.onSurface(scheme))
                    .frame(width: 30, height: 30)
                    .background(
                        Circle()
                            .fill(MacLinkTheme.pillBackground(scheme))
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to main controls")

            Text(title)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(MacLinkTheme.onSurface(scheme))

            Spacer()
        }
    }
}

struct ProductThumbnailView: View {
    private static let loadedImage: NSImage? = {
        if let url = Bundle.main.url(forResource: "buds_t310", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        let bundleName = "MacLink_MacLinkApp.bundle"
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent(bundleName),
            Bundle.main.bundleURL.appendingPathComponent(bundleName),
        ].compactMap { $0 }
        for url in candidates {
            if let b = Bundle(url: url),
               let imgURL = b.url(forResource: "buds_t310", withExtension: "png"),
               let img = NSImage(contentsOf: imgURL) {
                return img
            }
        }
        return nil
    }()

    var body: some View {
        if let nsImage = Self.loadedImage {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 60, height: 60)
                .shadow(color: .black.opacity(0.32), radius: 5, y: 2)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.12))
                Image(systemName: "earbuds.case")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .frame(width: 60, height: 60)
        }
    }
}
