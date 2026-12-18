import Foundation

public struct BatteryCell: Equatable, Sendable {
    /// `1` = left, `2` = right, `3` = case.
    public let part: UInt8
    public let level: UInt8
    public let charging: Bool

    public init(part: UInt8, level: UInt8, charging: Bool) {
        self.part = part
        self.level = level
        self.charging = charging
    }
}

public struct WearEntry: Equatable, Sendable {
    public let part: UInt8
    public let state: UInt8

    public var isOutOfCase: Bool { (state & 0x01) != 0 }
    public var isInEar: Bool { (state & 0x02) != 0 }
    public var isLidOpen: Bool { (state & 0x04) != 0 }
}

public struct CustomEQBand: Equatable, Identifiable, Sendable {
    public var id: UInt16 { frequencyHz }
    public let frequencyHz: UInt16
    public var gainDb: Int8

    public init(frequencyHz: UInt16, gainDb: Int8) {
        self.frequencyHz = frequencyHz
        self.gainDb = gainDb
    }

    public var label: String {
        frequencyHz >= 1000 ? "\(frequencyHz / 1000)k" : "\(frequencyHz)"
    }
}

public struct CustomEQPreset: Equatable, Identifiable, Sendable {
    public let id: UInt8
    public var name: String
    public var selected: Bool
    public let minGain: Int8
    public let maxGain: Int8
    public var bands: [CustomEQBand]

    public init(
        id: UInt8,
        name: String,
        selected: Bool,
        minGain: Int8 = -6,
        maxGain: Int8 = 6,
        bands: [CustomEQBand]
    ) {
        self.id = id
        self.name = name
        self.selected = selected
        self.minGain = minGain
        self.maxGain = maxGain
        self.bands = bands
    }
}

public struct GestureBinding: Equatable, Sendable {
    public let device: UInt8
    public let button: UInt8
    public let action: UInt8
    public var function: UInt8

    public init(device: UInt8, button: UInt8, action: UInt8, function: UInt8) {
        self.device = device
        self.button = button
        self.action = action
        self.function = function
    }
}

public struct DualDeviceEntry: Equatable, Identifiable, Sendable {
    public let rawMac: [UInt8]
    public let name: String
    public let connected: Bool
    public let flags: UInt8

    public var id: String { displayMac }
    public var isThisDevice: Bool { (flags & 0x01) != 0 }
    public var isPrimaryAudio: Bool { (flags & 0x02) != 0 }
    public var isPlaying: Bool { (flags & 0x04) != 0 }

    public var displayMac: String {
        // Realme models report MAC bytes in forward order; OnePlus/Nord models often reverse them.
        rawMac.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    public var deviceIconName: String {
        let lower = name.lowercased()
        if lower.contains("mac") || lower.contains("book") || lower.contains("pc") || lower.contains("notebook") {
            return "laptopcomputer"
        }
        return "smartphone"
    }
}

public enum ANCPacketValue: Equatable, Sendable {
    case mode(UInt32)
    case holdCycle(kind: UInt8, mask: UInt32)
    case smartLevel(UInt32)
}

public enum DeviceRequestKind: Equatable, Sendable {
    case time
    case appList
    case capabilities
    case spatialMode
    case findPhone(action: UInt8)
    case diagnosticJSON
    case linkedDevices
    case unknown(UInt16)
}

public enum FitResultCode: UInt8, Equatable, Sendable {
    case average = 0
    case good = 1
    case poor = 6
}

public enum DecodedMessage: Equatable, Sendable {
    case bitmap(CommandBitmap)
    case productID(String)
    case firmware([(device: UInt8, type: UInt8, version: String)])
    case offeredCodes([UInt8])
    case registered
    case ack(command: UInt16, status: UInt8, data: [UInt8])
    case battery([BatteryCell])
    case wearing([WearEntry], fallen: Bool)
    case anc(ANCPacketValue)
    case features([(id: UInt8, value: UInt8)])
    case featurePush([UInt8: UInt8])
    case eqCurrent(UInt8)
    case eqCustom([CustomEQPreset])
    case bassLevel(Int8)
    case bassBands([(band: UInt8, level: Int8)])
    case spatial(UInt8)
    case gameMode(at1: UInt8?, at3: UInt8?)
    case dualDevices([DualDeviceEntry])
    case multiConnectChanged
    case fitTest(left: UInt8?, right: UInt8?)
    case gestures([GestureBinding])
    case gestureEvent(side: UInt8, button: UInt8, action: UInt8, function: UInt8)
    case request(DeviceRequestKind)
    case batchReplies([Packet])

    public static func == (lhs: DecodedMessage, rhs: DecodedMessage) -> Bool {
        switch (lhs, rhs) {
        case (.bitmap(let a), .bitmap(let b)): return a == b
        case (.productID(let a), .productID(let b)): return a == b
        case (.firmware(let a), .firmware(let b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }
        case (.offeredCodes(let a), .offeredCodes(let b)): return a == b
        case (.registered, .registered): return true
        case (.ack(let c1, let s1, let d1), .ack(let c2, let s2, let d2)): return c1 == c2 && s1 == s2 && d1 == d2
        case (.battery(let a), .battery(let b)): return a == b
        case (.wearing(let a, let f1), .wearing(let b, let f2)): return a == b && f1 == f2
        case (.anc(let a), .anc(let b)): return a == b
        case (.features(let a), .features(let b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        case (.featurePush(let a), .featurePush(let b)): return a == b
        case (.eqCurrent(let a), .eqCurrent(let b)): return a == b
        case (.eqCustom(let a), .eqCustom(let b)): return a == b
        case (.bassLevel(let a), .bassLevel(let b)): return a == b
        case (.bassBands(let a), .bassBands(let b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        case (.spatial(let a), .spatial(let b)): return a == b
        case (.gameMode(let a1, let a3), .gameMode(let b1, let b3)): return a1 == b1 && a3 == b3
        case (.dualDevices(let a), .dualDevices(let b)): return a == b
        case (.multiConnectChanged, .multiConnectChanged): return true
        case (.fitTest(let l1, let r1), .fitTest(let l2, let r2)): return l1 == l2 && r1 == r2
        case (.gestures(let a), .gestures(let b)): return a == b
        case (.gestureEvent(let s1, let b1, let a1, let f1), .gestureEvent(let s2, let b2, let a2, let f2)):
            return s1 == s2 && b1 == b2 && a1 == a2 && f1 == f2
        case (.request(let a), .request(let b)): return a == b
        case (.batchReplies(let a), .batchReplies(let b)): return a == b
        default: return false
        }
    }
}

public enum ProtocolDecoder {
    public static func decode(_ packet: Packet) -> DecodedMessage? {
        let p = packet.payload
        if packet.command == CommandID.pushEvent {
            return decodePush(p)
        }

        switch packet.command {
        case 0x8100:
            guard p.first == 0x00 else { return nil }
            return .bitmap(CommandBitmap(rawBytes: Array(p.dropFirst())))

        case 0x8103:
            guard p.count >= 4, p[0] == 0x00 else { return nil }
            // 3 bytes LE -> formatted 6-char hex string (e.g. [0x12, 0x3C, 0x06] -> "063C12").
            let hex = String(format: "%02X%02X%02X", p[3], p[2], p[1])
            return .productID(hex)

        case 0x8105:
            return parseFirmware(p).map { .firmware($0) }

        case 0x8200:
            guard p.count >= 2, p[0] == 0x00 else { return nil }
            let count = Int(p[1])
            let codes = Array(p.dropFirst(2).prefix(count))
            return .offeredCodes(codes)

        case 0x8205, 0x8201:
            return .registered

        case 0x8106:
            guard let body = okBody(p), let cells = parseBattery(body) else { return nil }
            return .battery(cells)

        case 0x8109:
            // Wearing reply can have `<count> <pairs>` or `<00> <count> <pairs>`.
            if let pairs = parsePairs(p), pairs.allSatisfy({ (1...3).contains($0.0) }) {
                return decodeWear(pairs)
            }
            if let body = okBody(p), let pairs = parsePairs(body), pairs.allSatisfy({ (1...3).contains($0.0) }) {
                return decodeWear(pairs)
            }
            return nil

        case 0x810C:
            guard let body = okBody(p), let anc = parseANC(body) else { return nil }
            return .anc(anc)

        case 0x8108:
            guard p.count >= 2, p[0] == 0x00 else { return nil }
            let count = Int(p[1])
            let rest = Array(p.dropFirst(2))
            var bindings = [GestureBinding]()
            for i in 0..<count {
                let offset = i * 4
                guard offset + 3 < rest.count else { break }
                bindings.append(GestureBinding(
                    device: rest[offset],
                    button: rest[offset + 1],
                    action: rest[offset + 2],
                    function: rest[offset + 3]
                ))
            }
            return bindings.isEmpty ? nil : .gestures(bindings)

        case 0x810D:
            guard let body = okBody(p), let pairs = parsePairs(body) else { return nil }
            return .features(pairs.map { (id: $0.0, value: $0.1) })

        case 0x810F:
            guard let body = okBody(p), let id = body.first else { return nil }
            return .eqCurrent(id)

        case 0x8122:
            guard let body = okBody(p), let presets = parseCustomPresets(body) else { return nil }
            return .eqCustom(presets)

        case 0x8124:
            guard let body = okBody(p), body.count >= 3 else { return nil }
            return .bassLevel(Int8(bitPattern: body[2]))

        case 0x812C:
            guard let body = okBody(p), let bands = parseBassBands(body) else { return nil }
            return .bassBands(bands)

        case 0x812A:
            guard let body = okBody(p), let v = body.first else { return nil }
            return .spatial(v)

        case 0x8112:
            guard let body = okBody(p), let list = parseDevices(body) else { return nil }
            return .dualDevices(list)

        case 0x812F:
            guard let body = okBody(p), let count = body.first else { return nil }
            var cursor = 1
            var unpacked = [Packet]()
            for _ in 0..<count {
                guard cursor + 4 <= body.count else { break }
                let subCmd = UInt16(body[cursor]) | (UInt16(body[cursor + 1]) << 8)
                let len = Int(UInt16(body[cursor + 2]) | (UInt16(body[cursor + 3]) << 8))
                cursor += 4
                guard cursor + len <= body.count else { break }
                let subPayload = Array(body[cursor..<(cursor + len)])
                cursor += len
                if subPayload.first == 0x00 {
                    unpacked.append(Packet(command: subCmd | 0x8000, sequence: packet.sequence, payload: subPayload))
                }
            }
            return .batchReplies(unpacked)

        case CommandID.pushFeatureSync:
            guard let pairs = parsePairs(p) else { return nil }
            var map = [UInt8: UInt8]()
            for (k, v) in pairs { map[k] = v }
            return .featurePush(map)

        case CommandID.pushEqChanged:
            guard let id = p.first else { return nil }
            return .eqCurrent(id)

        case CommandID.pushCustomEqChanged:
            guard let presets = parseCustomPresets(p) else { return nil }
            return .eqCustom(presets)

        case CommandID.pushMultiConnectChanged:
            return .multiConnectChanged

        case CommandID.pushBassBandChanged:
            guard p.count >= 4 else { return nil }
            return .bassBands([(band: p[3], level: Int8(bitPattern: p[2]))])

        case CommandID.pushSpatialChanged:
            guard let v = p.first else { return nil }
            return .spatial(v)

        case CommandID.reqTime:
            return .request(.time)
        case CommandID.reqAppList:
            return .request(.appList)
        case CommandID.reqCapabilities:
            return .request(.capabilities)
        case CommandID.reqSpatialMode:
            return .request(.spatialMode)
        case 0x0502:
            return .request(.findPhone(action: p.first ?? 0))

        case let c where (c & 0xFF00) == 0x8400:
            guard let status = p.first else { return nil }
            return .ack(command: c & 0x7FFF, status: status, data: Array(p.dropFirst()))

        case let c where (c & 0x8000) == 0 && c != CommandID.pushEvent:
            return .request(.unknown(c))

        default:
            return nil
        }
    }

    private static func decodePush(_ p: [UInt8]) -> DecodedMessage? {
        guard let code = p.first else { return nil }
        let rest = Array(p.dropFirst())

        switch code {
        case PushEventCode.battery:
            guard let cells = parseBattery(rest) else { return nil }
            return .battery(cells)

        case PushEventCode.wearing:
            guard let pairs = parsePairs(rest), pairs.allSatisfy({ (1...3).contains($0.0) }) else { return nil }
            return decodeWear(pairs)

        case PushEventCode.anc:
            guard let anc = parseANC(rest) else { return nil }
            return .anc(anc)

        case PushEventCode.fitTest:
            var left: UInt8?
            var right: UInt8?
            var idx = 0
            while idx + 1 < rest.count {
                let dev = rest[idx]
                let res = rest[idx + 1]
                if dev == 0x01 { left = res }
                if dev == 0x02 { right = res }
                idx += 2
            }
            return (left != nil || right != nil) ? .fitTest(left: left, right: right) : nil

        case PushEventCode.gameMode:
            guard let first = rest.first else { return nil }
            let third = rest.count >= 3 ? rest[2] : nil
            return .gameMode(at1: first, at3: third)

        case PushEventCode.dualDevices:
            guard let list = parseDevices(rest) else { return nil }
            return .dualDevices(list)

        case PushEventCode.gestureFired:
            guard rest.count >= 4 else { return nil }
            return .gestureEvent(side: rest[0], button: rest[1], action: rest[2], function: rest[3])

        case PushEventCode.linkedDevices:
            return .request(.linkedDevices)

        case PushEventCode.diagnosticJSON:
            return .request(.diagnosticJSON)

        default:
            return nil
        }
    }

    private static func okBody(_ p: [UInt8]) -> [UInt8]? {
        guard p.first == 0x00 else { return nil }
        return Array(p.dropFirst())
    }

    private static func parsePairs(_ bytes: [UInt8]) -> [(UInt8, UInt8)]? {
        guard let countByte = bytes.first else { return nil }
        let count = Int(countByte)
        guard count > 0, bytes.count >= 1 + count * 2 else { return nil }
        var out = [(UInt8, UInt8)]()
        out.reserveCapacity(count)
        for i in 0..<count {
            let offset = 1 + i * 2
            out.append((bytes[offset], bytes[offset + 1]))
        }
        return out
    }

    private static func parseBattery(_ bytes: [UInt8]) -> [BatteryCell]? {
        guard let pairs = parsePairs(bytes) else { return nil }
        return pairs.map { part, raw in
            BatteryCell(part: part, level: raw & 0x7F, charging: (raw & 0x80) != 0)
        }
    }

    private static func decodeWear(_ pairs: [(UInt8, UInt8)]) -> DecodedMessage {
        let fallen = pairs.contains { ($0.1 & 0x08) != 0 }
        let entries = pairs.map { WearEntry(part: $0.0, state: $0.1 & 0x07) }
        return .wearing(entries, fallen: fallen)
    }

    private static func parseANC(_ bytes: [UInt8]) -> ANCPacketValue? {
        guard bytes.count >= 3 else { return nil }
        let what = bytes[0]
        let kind = bytes[1]
        let valueBytes = Array(bytes.dropFirst(2))
        let value = decodeLEMask(valueBytes)

        switch (what, kind) {
        case (0x01, 0x01):
            return .mode(value)
        case (0x02, _):
            return .holdCycle(kind: kind, mask: value)
        case (0x04, 0x01):
            return .smartLevel(value)
        default:
            return nil
        }
    }

    private static func decodeLEMask(_ bytes: [UInt8]) -> UInt32 {
        var result: UInt32 = 0
        for (idx, b) in bytes.prefix(4).enumerated() {
            result |= UInt32(b) << (idx * 8)
        }
        return result
    }

    private static func parseFirmware(_ p: [UInt8]) -> [(device: UInt8, type: UInt8, version: String)]? {
        guard p.count >= 2, p[0] == 0x00 else { return nil }
        let text = String(decoding: p.dropFirst(2), as: UTF8.self)
        let tokens = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var out = [(UInt8, UInt8, String)]()
        var idx = 0
        while idx + 2 < tokens.count {
            if let dev = UInt8(tokens[idx]), let type = UInt8(tokens[idx + 1]) {
                out.append((dev, type, tokens[idx + 2]))
            }
            idx += 3
        }
        return out.isEmpty ? nil : out
    }

    private static func parseBassBands(_ bytes: [UInt8]) -> [(band: UInt8, level: Int8)]? {
        guard let countByte = bytes.first else { return nil }
        let count = Int(countByte)
        guard count > 0, bytes.count >= 1 + count * 4 else { return nil }
        var out = [(UInt8, Int8)]()
        for i in 0..<count {
            let offset = 1 + i * 4
            // Layout: <min> <max> <level> <band>
            let level = Int8(bitPattern: bytes[offset + 2])
            let band = bytes[offset + 3]
            out.append((band, level))
        }
        return out
    }

    private static func parseCustomPresets(_ bytes: [UInt8]) -> [CustomEQPreset]? {
        guard let countByte = bytes.first else { return nil }
        let count = Int(countByte)
        var cursor = 1
        var out = [CustomEQPreset]()
        for _ in 0..<count {
            guard cursor + 5 <= bytes.count else { return nil }
            let selected = bytes[cursor] == 0x01
            let minGain = Int8(bitPattern: bytes[cursor + 1])
            let maxGain = Int8(bitPattern: bytes[cursor + 2])
            let id = bytes[cursor + 3]
            let nameLen = Int(bytes[cursor + 4])
            cursor += 5
            guard cursor + nameLen < bytes.count else { return nil }
            let name = String(decoding: bytes[cursor..<(cursor + nameLen)], as: UTF8.self)
            cursor += nameLen
            let bandCount = Int(bytes[cursor])
            cursor += 1
            guard cursor + bandCount * 3 <= bytes.count else { return nil }
            var bands = [CustomEQBand]()
            for _ in 0..<bandCount {
                let freq = UInt16(bytes[cursor]) | (UInt16(bytes[cursor + 1]) << 8)
                let gain = Int8(bitPattern: bytes[cursor + 2])
                bands.append(CustomEQBand(frequencyHz: freq, gainDb: gain))
                cursor += 3
            }
            out.append(CustomEQPreset(id: id, name: name, selected: selected, minGain: minGain, maxGain: maxGain, bands: bands))
        }
        return out
    }

    private static func parseDevices(_ bytes: [UInt8]) -> [DualDeviceEntry]? {
        guard let countByte = bytes.first else { return nil }
        let count = Int(countByte)
        var cursor = 1
        var out = [DualDeviceEntry]()
        for _ in 0..<count {
            guard cursor + 10 <= bytes.count else { return nil }
            let mac = Array(bytes[cursor..<(cursor + 6)])
            let state = bytes[cursor + 7]
            let flags = bytes[cursor + 8]
            let nameLen = Int(bytes[cursor + 9])
            cursor += 10
            guard cursor + nameLen <= bytes.count else { return nil }
            let name = String(decoding: bytes[cursor..<(cursor + nameLen)], as: UTF8.self)
            cursor += nameLen
            out.append(DualDeviceEntry(rawMac: mac, name: name, connected: state == 0x02, flags: flags))
        }
        return out
    }
}
