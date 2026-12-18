import SwiftUI
import AppKit

enum MacLinkTheme {
    // Design tokens aligned with main.html & screenshot
    static func surfaceOverlay(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x1C / 255, green: 0x20 / 255, blue: 0x27 / 255).opacity(0.86)
            : Color(red: 0xF9 / 255, green: 0xF9 / 255, blue: 0xFF / 255).opacity(0.88)
    }

    static func cardBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x26 / 255, green: 0x2A / 255, blue: 0x32 / 255).opacity(0.68)
            : Color.white.opacity(0.72)
    }

    static func pillBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x31 / 255, green: 0x35 / 255, blue: 0x3D / 255).opacity(0.62)
            : Color(red: 0xE5 / 255, green: 0xE8 / 255, blue: 0xF2 / 255).opacity(0.78)
    }

    static func cardBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x41 / 255, green: 0x47 / 255, blue: 0x54 / 255).opacity(0.45)
            : Color(red: 0xC0 / 255, green: 0xC6 / 255, blue: 0xD6 / 255).opacity(0.55)
    }

    static func primaryContainer(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x3E / 255, green: 0x90 / 255, blue: 0xFF / 255)
            : Color(red: 0x00 / 255, green: 0x5A / 255, blue: 0xB3 / 255)
    }

    static func onPrimaryContainer(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x00 / 255, green: 0x1E / 255, blue: 0x43 / 255)
            : Color.white
    }

    static func primaryText(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0xAA / 255, green: 0xC7 / 255, blue: 0xFF / 255)
            : Color(red: 0x00 / 255, green: 0x5A / 255, blue: 0xB3 / 255)
    }

    static func onSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0xE0 / 255, green: 0xE2 / 255, blue: 0xED / 255)
            : Color(red: 0x18 / 255, green: 0x1C / 255, blue: 0x23 / 255)
    }

    static func onSurfaceVariant(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0xC0 / 255, green: 0xC6 / 255, blue: 0xD6 / 255)
            : Color(red: 0x41 / 255, green: 0x47 / 255, blue: 0x54 / 255)
    }

    static func outline(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x8B / 255, green: 0x91 / 255, blue: 0xA0 / 255)
            : Color(red: 0x71 / 255, green: 0x77 / 255, blue: 0x86 / 255)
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
                .strokeBorder(MacLinkTheme.cardBorder(scheme), lineWidth: 1)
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
        // Safe Bundle.module lookup only if resource bundle exists on disk.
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
                .aspectRatio(contentMode: .fill)
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black.opacity(0.35))
                Image(systemName: "earbuds.case")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .frame(width: 60, height: 60)
        }
    }
}
