import Foundation

/// Protocol command identifiers from the OPPO / OnePlus / realme RFCOMM wire specification.
public enum CommandID {
    public static let handshake: UInt16 = 0x0100
    public static let remoteMTU: UInt16 = 0x0101
    public static let remoteVendorID: UInt16 = 0x0102
    public static let productID: UInt16 = 0x0103
    public static let protocolVersion: UInt16 = 0x0104
    public static let firmware: UInt16 = 0x0105
    public static let battery: UInt16 = 0x0106
    public static let gestures: UInt16 = 0x0108
    public static let wearing: UInt16 = 0x0109
    public static let colorID: UInt16 = 0x010B
    public static let ancRead: UInt16 = 0x010C
    public static let featuresRead: UInt16 = 0x010D
    public static let eqCurrent: UInt16 = 0x010F
    public static let devicesRead: UInt16 = 0x0112
    public static let codecCurrent: UInt16 = 0x0114
    public static let eqCustomList: UInt16 = 0x0122
    public static let codecsOffered: UInt16 = 0x0123
    public static let bassLevelRead: UInt16 = 0x0124
    public static let spatialRead: UInt16 = 0x012A
    public static let gameSoundRead: UInt16 = 0x012B
    public static let bassBandsRead: UInt16 = 0x012C
    public static let batchQuery: UInt16 = 0x012F

    public static let broadcastQuery: UInt16 = 0x0200
    public static let registerOne: UInt16 = 0x0201
    public static let pushEvent: UInt16 = 0x0204
    public static let subscribe: UInt16 = 0x0205

    public static let findBuds: UInt16 = 0x0400
    public static let gesturesWrite: UInt16 = 0x0401
    public static let featureWrite: UInt16 = 0x0403
    public static let ancWrite: UInt16 = 0x0404
    public static let fitTest: UInt16 = 0x0405
    public static let eqSelect: UInt16 = 0x0406
    public static let volumeEnhancer: UInt16 = 0x0407
    public static let deviceAction: UInt16 = 0x040B
    public static let dualFollowup: UInt16 = 0x0413
    public static let eqCustomSave: UInt16 = 0x0418
    public static let bassSet: UInt16 = 0x041B
    public static let spatialSource: UInt16 = 0x041E
    public static let spatialWrite: UInt16 = 0x0422
    public static let gameSoundWrite: UInt16 = 0x0423
    public static let deviceManager: UInt16 = 0x0429

    public static let reqTime: UInt16 = 0x0500
    public static let pushFeatureSync: UInt16 = 0x0503
    public static let pushEqChanged: UInt16 = 0x0504
    public static let pushCustomEqChanged: UInt16 = 0x0506
    public static let pushMultiConnectChanged: UInt16 = 0x0507
    public static let pushBassBandChanged: UInt16 = 0x0508
    public static let reqAppList: UInt16 = 0x050C
    public static let pushSpatialChanged: UInt16 = 0x0510
    public static let reqCapabilities: UInt16 = 0x051C
    public static let reqSpatialMode: UInt16 = 0x051D
}

/// Feature switch identifiers used by `0x010D` and `0x0403`.
public enum FeatureSwitchID {
    public static let wearDetection: UInt8 = 0x04
    public static let legacyPlaceholder: UInt8 = 0x05
    public static let gameMode: UInt8 = 0x06
    public static let vocalEnhance: UInt8 = 0x09
    public static let dualConnection: UInt8 = 0x11
    public static let lostReminder: UInt8 = 0x16
    public static let hiRes: UInt8 = 0x18
    public static let windNoise: UInt8 = 0x1A
    public static let spatialAudio: UInt8 = 0x1B
    public static let smartVolume: UInt8 = 0x1C
    public static let dynamicAudio: UInt8 = 0x1D
    public static let gameModeMain: UInt8 = 0x28
}

/// Push event codes carried inside `0x0204` (`payload[0]`).
public enum PushEventCode {
    public static let battery: UInt8 = 0x01
    public static let wearing: UInt8 = 0x02
    public static let anc: UInt8 = 0x03
    public static let fitTest: UInt8 = 0x04
    public static let gameMode: UInt8 = 0x05
    public static let dualDevices: UInt8 = 0x06
    public static let gestureFired: UInt8 = 0xF1
    public static let linkedDevices: UInt8 = 0xF2
    public static let diagnosticJSON: UInt8 = 0xF4
}

/// Parsed command bitmap returned by `0x0100` handshake.
public struct CommandBitmap: Equatable, Sendable {
    public let rawBytes: [UInt8]
    public let supportedCommands: Set<UInt16>

    public static let alwaysEnabled: Set<UInt16> = [
        0x0100, 0x0101, 0x0102, 0x0103, 0x0104,
        0x0106, 0x010B, 0x010D, 0x0F00, 0x0F03, 0x0F04,
    ]

    public static let bitTable: [Int: [UInt16]] = [
        0: [0x0105],
        1: [0x0106],
        2: [0x0107],
        3: [0x0108, 0x0401, 0x0416],
        4: [0x0109],
        5: [0x0400],
        6: [0x0402],
        7: [0x0403],
        8: [0x010C, 0x0404],
        9: [0x0405],
        10: [0x0406, 0x010F],
        11: [0x0407],
        13: [0x0408],
        14: [0x0409],
        17: [0x0114],
        19: [0x040E, 0x040D, 0x0115, 0x0116],
        20: [0x040F],
        21: [0x0410, 0x0119],
        22: [0x0205],
        23: [0x0F00],
        25: [0x0118, 0x0411],
        26: [0x011A, 0x0412],
        27: [0x011C, 0x0413],
        29: [0x0112, 0x040B],
        30: [0x011E, 0x011F, 0x0415],
        31: [0x040D],
        33: [0x0121, 0x0417],
        34: [0x0122, 0x0418],
        35: [0x0419],
        36: [0x011D, 0x0414],
        37: [0x0123, 0x041A],
        38: [0x0124, 0x041B],
        39: [0x0125, 0x041C, 0x0127, 0x041D, 0x041F],
        40: [0x0421, 0x0023, 0x0024, 0x0022, 0x0126, 0x0129],
        41: [0xEF01],
        42: [0xEF02],
        43: [0xEF03, 0x041E],
        44: [0x0420],
        45: [0x001C],
        47: [0x0422, 0x012A],
        48: [0xEF04],
        49: [0x0423, 0x012B],
        51: [0x0424],
        52: [0xEF06],
        54: [0x012C],
        55: [0x0425, 0x012E, 0x0426],
        56: [0x012F],
        57: [0x0427, 0x0130],
        58: [0x0131, 0x0428],
        59: [0x0429, 0x0132],
        60: [0x0014],
        61: [0x042D, 0x0133],
        62: [0x042E],
        63: [0xEF07],
        64: [0xEF08, 0x0136, 0x0433],
        65: [0xEF09],
        66: [0x0431, 0x0134],
        67: [0x0432, 0x0135, 0x0435],
        68: [0x0117],
    ]

    public init(rawBytes: [UInt8]) {
        self.rawBytes = rawBytes
        var cmds = Self.alwaysEnabled
        for (byteIndex, byte) in rawBytes.enumerated() {
            for bitInByte in 0..<8 where (byte & (1 << bitInByte)) != 0 {
                let bit = byteIndex * 8 + bitInByte
                if let mapped = Self.bitTable[bit] {
                    cmds.formUnion(mapped)
                }
            }
        }
        self.supportedCommands = cmds
    }

    public func supports(_ command: UInt16) -> Bool {
        supportedCommands.contains(command)
    }
}

public enum EQSaveAction: UInt8, Sendable {
    case create = 1
    case save = 2
    case delete = 3
}

public enum DualDeviceAction: UInt8, Sendable {
    case disconnect = 0
    case connect = 1
    case forget = 2
}

/// Command payload builders matching `OPPO-PROTOCOL.md`.
public enum CommandPayload {
    public static func subscribe(_ codes: [UInt8]) -> [UInt8] {
        [UInt8(codes.count)] + codes
    }

    public static func ancRead(what: UInt8, arg: UInt8) -> [UInt8] {
        [what, arg]
    }

    public static func ancSetMask(_ mask: UInt16) -> [UInt8] {
        let lo = UInt8(mask & 0xFF)
        let hi = UInt8(mask >> 8)
        return hi == 0 ? [0x01, 0x01, lo] : [0x01, 0x01, lo, hi]
    }

    public static func ancSetBit(_ bit: Int) -> [UInt8] {
        let mask = UInt16(1 << bit)
        return ancSetMask(mask)
    }

    public static func holdCycle(kind: UInt8 = 0x01, mask: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [0x02, kind]
        var byteCount = 1
        for n in stride(from: 4, through: 2, by: -1) {
            if ((mask >> ((n - 1) * 8)) & 0xFF) != 0 {
                byteCount = n
                break
            }
        }
        for i in 0..<byteCount {
            bytes.append(UInt8((mask >> (i * 8)) & 0xFF))
        }
        return bytes
    }

    public static func features(_ ids: [UInt8]) -> [UInt8] {
        [UInt8(ids.count)] + ids
    }

    public static func setFeature(_ id: UInt8, on: Bool) -> [UInt8] {
        [id, on ? 0x01 : 0x00]
    }

    public static func eqSelect(_ id: UInt8) -> [UInt8] {
        [id]
    }

    public static func eqCustom(action: EQSaveAction, preset: CustomEQPreset) -> [UInt8] {
        let nameBytes = Array(preset.name.utf8.prefix(255))
        var out: [UInt8] = [
            action.rawValue,
            UInt8(bitPattern: preset.minGain),
            UInt8(bitPattern: preset.maxGain),
            action == .create ? 0x00 : preset.id,
            UInt8(nameBytes.count),
        ]
        out.append(contentsOf: nameBytes)
        out.append(UInt8(preset.bands.count))
        for band in preset.bands {
            out.append(UInt8(band.frequencyHz & 0xFF))
            out.append(UInt8(band.frequencyHz >> 8))
            out.append(UInt8(bitPattern: band.gainDb))
        }
        return out
    }

    public static func bassBand(level: Int8, band: UInt8?) -> [UInt8] {
        var out: [UInt8] = [0xFB, 0x05, UInt8(bitPattern: level)]
        if let band, band > 0 {
            out.append(band)
        }
        return out
    }

    public static func gestureTable(_ bindings: [GestureBinding]) -> [UInt8] {
        var out: [UInt8] = [UInt8(bindings.count)]
        for b in bindings {
            out.append(contentsOf: [b.device, b.button, b.action, b.function])
        }
        return out
    }

    public static func deviceAction(rawMac: [UInt8], action: DualDeviceAction) -> [UInt8] {
        [0x01] + Array(rawMac.prefix(6)) + [action.rawValue]
    }

    public static func deviceManager(rawMac: [UInt8], action: DualDeviceAction) -> [UInt8] {
        let code: UInt8 = switch action {
        case .connect: 0x01
        case .disconnect: 0x02
        case .forget: 0x03
        }
        return [code] + Array(rawMac.prefix(6).reversed())
    }

    public static func dualFollowup(autoSwitchOff: Bool) -> [UInt8] {
        [0x08, 0x00, autoSwitchOff ? 0x01 : 0x00]
    }

    public static func batch(_ queries: [(UInt16, [UInt8])]) -> [UInt8] {
        var out: [UInt8] = [UInt8(queries.count)]
        for (cmd, payload) in queries {
            out.append(UInt8(cmd & 0xFF))
            out.append(UInt8(cmd >> 8))
            let len = UInt16(payload.count)
            out.append(UInt8(len & 0xFF))
            out.append(UInt8(len >> 8))
            out.append(contentsOf: payload)
        }
        return out
    }
}
