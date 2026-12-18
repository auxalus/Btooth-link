import Foundation

/// A single decoded or outbound OPPO/OnePlus/realme protocol packet.
public struct Packet: Equatable, Sendable {
    public let command: UInt16
    public let sequence: UInt8
    public let payload: [UInt8]

    public init(command: UInt16, sequence: UInt8, payload: [UInt8] = []) {
        self.command = command
        self.sequence = sequence
        self.payload = payload
    }

    public var isResponse: Bool { command & 0x8000 != 0 }
    public var baseCommand: UInt16 { command & 0x7FFF }
}

/// Encodes packets into `0xAA`-delimited wire frames (with LEB128 length and optional slicing).
public enum WireFraming {
    public static let defaultBudget = 660
    public static let maxFrameLength = 4096

    public static func encode(_ packet: Packet, budget: Int = defaultBudget) -> [[UInt8]] {
        var inner = [UInt8]()
        inner.reserveCapacity(5 + packet.payload.count)
        inner.append(UInt8(packet.command & 0xFF))
        inner.append(UInt8(packet.command >> 8))
        inner.append(packet.sequence)
        let payLen = UInt16(clamping: packet.payload.count)
        inner.append(UInt8(payLen & 0xFF))
        inner.append(UInt8(payLen >> 8))
        inner.append(contentsOf: packet.payload.prefix(Int(payLen)))

        if frameSize(dataCount: inner.count, fragmented: false) <= budget {
            return [buildFrame(slice: 0x00, fsn: nil, data: inner[...])]
        }

        let perSlice = (1...max(1, budget)).reversed().first {
            frameSize(dataCount: $0, fragmented: true) <= budget
        } ?? 1

        var frames = [[UInt8]]()
        var offset = 0
        var fsn: UInt8 = 0
        while offset < inner.count {
            let end = min(offset + perSlice, inner.count)
            let sliceType: UInt8
            if offset == 0 {
                sliceType = 0x01
            } else if end == inner.count {
                sliceType = 0x03
            } else {
                sliceType = 0x02
            }
            frames.append(buildFrame(slice: sliceType, fsn: fsn, data: inner[offset..<end]))
            offset = end
            fsn &+= 1
        }
        return frames
    }

    private static func buildFrame(slice: UInt8, fsn: UInt8?, data: ArraySlice<UInt8>) -> [UInt8] {
        let bodyLen = 2 + (fsn != nil ? 1 : 0) + data.count
        var out = [UInt8]()
        out.reserveCapacity(1 + varintSize(bodyLen) + bodyLen)
        out.append(0xAA)
        appendVarint(bodyLen, to: &out)
        out.append(slice)
        out.append(0x00)
        if let fsn { out.append(fsn) }
        out.append(contentsOf: data)
        return out
    }

    private static func frameSize(dataCount: Int, fragmented: Bool) -> Int {
        let bodyLen = (fragmented ? 3 : 2) + dataCount
        return 1 + varintSize(bodyLen) + bodyLen
    }

    private static func varintSize(_ value: Int) -> Int {
        var v = value
        var count = 0
        repeat {
            count += 1
            v >>= 7
        } while v > 0
        return count
    }

    private static func appendVarint(_ value: Int, to out: inout [UInt8]) {
        var v = value
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v > 0 { byte |= 0x80 }
            out.append(byte)
        } while v > 0
    }
}

/// Reassembles byte streams from RFCOMM into complete protocol packets.
public struct FrameDecoder: Sendable {
    private var buffer = [UInt8]()
    private var sliceAccumulator: [UInt8]?

    public init() {}

    public mutating func feed(_ bytes: [UInt8]) -> [Packet] {
        buffer.append(contentsOf: bytes)
        var packets = [Packet]()

        while true {
            guard let startIdx = buffer.firstIndex(of: 0xAA) else {
                buffer.removeAll(keepingCapacity: true)
                break
            }
            if startIdx > 0 {
                buffer.removeFirst(startIdx)
            }

            guard let (bodyLength, varintBytes) = readVarint(from: buffer.dropFirst()) else {
                // Three continuation length bytes without termination indicates noise; drop 0xAA and resync.
                if buffer.count >= 4 {
                    buffer.removeFirst()
                    continue
                }
                break
            }

            guard bodyLength >= 2, bodyLength <= WireFraming.maxFrameLength else {
                buffer.removeFirst()
                continue
            }

            let totalFrameBytes = 1 + varintBytes + bodyLength
            guard buffer.count >= totalFrameBytes else {
                break
            }

            let body = Array(buffer[(1 + varintBytes)..<totalFrameBytes])
            buffer.removeFirst(totalFrameBytes)

            if let packet = decodeBody(body) {
                packets.append(packet)
            }
        }

        return packets
    }

    private mutating func decodeBody(_ body: [UInt8]) -> Packet? {
        guard body.count >= 2 else { return nil }
        let slice = body[0]
        switch slice {
        case 0x00, 0x08:
            // Bit 3 (0x08) marks unsolicited pushes on realme Buds T310; PayLen still bounds the payload.
            sliceAccumulator = nil
            return parseInner(body.dropFirst(2))
        case 0x01:
            guard body.count >= 3 else { return nil }
            sliceAccumulator = Array(body.dropFirst(3))
            return nil
        case 0x02:
            guard body.count >= 3, sliceAccumulator != nil else { return nil }
            sliceAccumulator?.append(contentsOf: body.dropFirst(3))
            return nil
        case 0x03:
            guard body.count >= 3, var acc = sliceAccumulator else { return nil }
            acc.append(contentsOf: body.dropFirst(3))
            sliceAccumulator = nil
            return parseInner(acc[...])
        default:
            return nil
        }
    }

    private func parseInner(_ data: ArraySlice<UInt8>) -> Packet? {
        guard data.count >= 5 else { return nil }
        let i = data.startIndex
        let cmd = UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
        let seq = data[i + 2]
        let payLen = Int(UInt16(data[i + 3]) | (UInt16(data[i + 4]) << 8))
        let rest = data.dropFirst(5)
        let payload = Array(rest.prefix(min(payLen, rest.count)))
        return Packet(command: cmd, sequence: seq, payload: payload)
    }

    private func readVarint(from slice: ArraySlice<UInt8>) -> (Int, Int)? {
        var value = 0
        var count = 0
        for byte in slice.prefix(3) {
            value |= Int(byte & 0x7F) << (7 * count)
            count += 1
            if byte & 0x80 == 0 {
                return (value, count)
            }
        }
        return nil
    }
}
