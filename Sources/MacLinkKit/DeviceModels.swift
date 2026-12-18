import Foundation

public enum NoiseMode: String, CaseIterable, Identifiable, Sendable {
    case anc = "ANC"
    case off = "Off"
    case transparency = "Transparency"

    public var id: String { rawValue }
}

public enum ANCDepth: String, CaseIterable, Identifiable, Sendable {
    case light = "Light"
    case medium = "Medium"
    case deep = "Deep"

    public var id: String { rawValue }

    /// realme slot bit for `0x0404 01 01 <mask>` (T310: Light=bit 2 `0x04`, Deep=bit 3 `0x08`, Medium=bit 4 `0x10`).
    public var realmeSlotBit: Int {
        switch self {
        case .light: 2
        case .deep: 3
        case .medium: 4
        }
    }

    public var onePlusSlotBit: Int {
        switch self {
        case .light: 6
        case .medium: 5
        case .deep: 4
        }
    }
}

public struct EQPresetOption: Equatable, Identifiable, Sendable {
    public let id: UInt8
    public let name: String
    public let subtitle: String
    public let iconName: String

    public init(id: UInt8, name: String, subtitle: String, iconName: String) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.iconName = iconName
    }
}

public enum GestureActionKind: UInt8, CaseIterable, Identifiable, Sendable {
    case doubleTap = 2
    case tripleTap = 3
    case touchAndHold = 4

    public var id: UInt8 { rawValue }

    public var title: String {
        switch self {
        case .doubleTap: "Double tap"
        case .tripleTap: "Triple tap"
        case .touchAndHold: "Touch & hold (2s)"
        }
    }
}

public enum GestureFunction: UInt8, CaseIterable, Identifiable, Sendable {
    case none = 0x00
    case playPause = 0x01
    case voiceAssistant = 0x03
    case previousTrack = 0x05
    case nextTrack = 0x06
    case switchNoiseControl = 0x08
    case gameMode = 0x11

    public var id: UInt8 { rawValue }

    public var title: String {
        switch self {
        case .none: "None"
        case .playPause: "Play / Pause"
        case .voiceAssistant: "Voice Assistant"
        case .previousTrack: "Previous track"
        case .nextTrack: "Next track"
        case .switchNoiseControl: "Switch Noise Control"
        case .gameMode: "Game mode"
        }
    }

    public static func label(for code: UInt8) -> String {
        if let known = GestureFunction(rawValue: code) {
            return known.title
        }
        return switch code {
        case 0x0B: "Volume up"
        case 0x0C: "Volume down"
        case 0x0D: "Switch devices"
        case 0x1C: "Decline call"
        case 0x1D: "Answer / End call"
        default: String(format: "Action 0x%02X", code)
        }
    }

    public static func allowedFunctions(for action: GestureActionKind, profile: EarbudProfile) -> [GestureFunction] {
        switch action {
        case .doubleTap:
            return profile.isRealmeT310Like
                ? [.none, .playPause, .previousTrack, .nextTrack, .voiceAssistant]
                : GestureFunction.allCases
        case .tripleTap:
            return profile.isRealmeT310Like
                ? [.none, .playPause, .previousTrack, .nextTrack, .voiceAssistant, .gameMode]
                : GestureFunction.allCases
        case .touchAndHold:
            return [.none, .switchNoiseControl, .voiceAssistant, .gameMode]
        }
    }
}

/// Hardware capability profile (calibrated primarily for realme Buds T310 `063C12`, with fallback for sibling models).
public struct EarbudProfile: Equatable, Sendable {
    public let productID: String
    public let displayName: String
    public let statusQueryIDs: [UInt8]
    public let isRealmeModel: Bool
    public let hasWindNoise: Bool
    public let hasDynamicSoundBands: Bool
    public let hasVolumeEnhancer: Bool
    public let hasCustomEQ: Bool
    public let hasSpatialToggle: Bool
    public let usesDeviceActionCommand: Bool
    public let gameConfirmByRead: Bool
    public let eqPresets: [EQPresetOption]

    public var isRealmeT310Like: Bool {
        productID == "063C12" || displayName.localizedCaseInsensitiveContains("T310")
    }

    public static let realmeBudsT310 = EarbudProfile(
        productID: "063C12",
        displayName: "realme Buds T310",
        statusQueryIDs: [0x05, 0x06, 0x09, 0x11, 0x1B, 0x1D, 0x1A],
        isRealmeModel: true,
        hasWindNoise: true,
        hasDynamicSoundBands: true,
        hasVolumeEnhancer: true,
        hasCustomEQ: true,
        hasSpatialToggle: true,
        usesDeviceActionCommand: true,
        gameConfirmByRead: true,
        eqPresets: [
            EQPresetOption(id: 0, name: "Original sound", subtitle: "Nature Balance", iconName: "slider.horizontal.3"),
            EQPresetOption(id: 1, name: "Deep Bass", subtitle: "Bass Boost", iconName: "speaker.wave.3.fill"),
            EQPresetOption(id: 2, name: "Serenade", subtitle: "Clear Vocals", iconName: "mic.fill"),
            EQPresetOption(id: 3, name: "Clear Bass", subtitle: "Punchy low-end", iconName: "waveform"),
        ]
    )

    public static func resolve(productID: String?, bluetoothName: String?) -> EarbudProfile {
        if productID == "063C12" || (bluetoothName ?? "").localizedCaseInsensitiveContains("T310") {
            return .realmeBudsT310
        }
        let isRealme = (bluetoothName ?? "").localizedCaseInsensitiveContains("realme") || (productID?.hasSuffix("12") ?? false) || (productID?.hasSuffix("52") ?? false)
        return EarbudProfile(
            productID: productID ?? "063C12",
            displayName: bluetoothName ?? "realme Buds T310",
            statusQueryIDs: isRealme
                ? [0x05, 0x06, 0x09, 0x11, 0x1B, 0x1D, 0x1A]
                : [0x05, 0x04, 0x0B, 0x11, 0x18, 0x06, 0x1B, 0x1D],
            isRealmeModel: isRealme,
            hasWindNoise: isRealme,
            hasDynamicSoundBands: isRealme,
            hasVolumeEnhancer: isRealme,
            hasCustomEQ: true,
            hasSpatialToggle: isRealme,
            usesDeviceActionCommand: isRealme,
            gameConfirmByRead: isRealme,
            eqPresets: isRealme
                ? Self.realmeBudsT310.eqPresets
                : [
                    EQPresetOption(id: 0, name: "Balanced", subtitle: "Default tuning", iconName: "slider.horizontal.3"),
                    EQPresetOption(id: 1, name: "Clear Vocals", subtitle: "Crisp midrange", iconName: "mic.fill"),
                    EQPresetOption(id: 2, name: "Bass", subtitle: "Enhanced low-end", iconName: "speaker.wave.3.fill"),
                ]
        )
    }

    public func ancSetMask(mode: NoiseMode, depth: ANCDepth) -> UInt16 {
        if isRealmeModel {
            switch mode {
            case .off: return 1 << 0          // 0x01
            case .transparency: return 1 << 1 // 0x02
            case .anc: return UInt16(1 << depth.realmeSlotBit) // Light 0x04, Deep 0x08, Medium 0x10
            }
        } else {
            switch mode {
            case .off: return 1 << 0          // 0x01
            case .anc: return UInt16(1 << depth.onePlusSlotBit)
            case .transparency: return 1 << 2 // 0x04
            }
        }
    }

    public func decodeANC(mask: UInt32) -> (mode: NoiseMode, depth: ANCDepth?) {
        if isRealmeModel {
            if (mask & 0x02) != 0 { return (.transparency, nil) }
            if (mask & 0x04) != 0 { return (.anc, .light) }
            if (mask & 0x10) != 0 { return (.anc, .medium) }
            if (mask & 0x08) != 0 { return (.anc, .deep) }
            return (.off, nil)
        } else {
            if (mask & 0x0100) != 0 || (mask & 0x0200) != 0 || (mask & 0x0004) != 0 { return (.transparency, nil) }
            if (mask & 0x0040) != 0 { return (.anc, .light) }
            if (mask & 0x0020) != 0 { return (.anc, .medium) }
            if (mask & 0x0010) != 0 || (mask & 0x0002) != 0 || (mask & 0x0080) != 0 || (mask & 0x0800) != 0 {
                return (.anc, .deep)
            }
            return (.off, nil)
        }
    }
}
