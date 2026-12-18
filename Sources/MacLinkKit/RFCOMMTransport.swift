import Foundation
import IOBluetooth

public enum TransportError: LocalizedError, Sendable {
    case deviceNotFound
    case serviceNotFound
    case openFailed(IOReturn)
    case notConnected
    case timeout(UInt16)
    case rejected(command: UInt16, status: UInt8)

    public var errorDescription: String? {
        switch self {
        case .deviceNotFound:
            "No supported earbuds found paired on this Mac."
        case .serviceNotFound:
            "Control RFCOMM service was not found on the earbuds."
        case .openFailed(let code):
            String(format: "Failed to open RFCOMM channel (0x%08X).", code)
        case .notConnected:
            "Earbuds are not connected."
        case .timeout(let cmd):
            String(format: "Timed out waiting for response to 0x%04X.", cmd)
        case .rejected(let cmd, let status):
            if cmd == CommandID.ancWrite && status == 0x0E {
                "Put at least one earbud in your ear to switch Noise Control."
            } else {
                String(format: "Earbuds returned status 0x%02X for 0x%04X.", status, cmd)
            }
        }
    }
}

public enum RFCOMMServiceUUID {
    /// Primary OPPO / OnePlus / realme control SPP UUID (`0000079A-D102-11E1-9B23-00025B00A5A5`).
    public static let primary: [UInt8] = [
        0x00, 0x00, 0x07, 0x9A, 0xD1, 0x02, 0x11, 0xE1,
        0x9B, 0x23, 0x00, 0x02, 0x5B, 0x00, 0xA5, 0xA5,
    ]
    /// Secondary vendor control SPP UUID (`00001107-D102-11E1-9B23-00025B00A5A5`).
    public static let secondary: [UInt8] = [
        0x00, 0x00, 0x11, 0x07, 0xD1, 0x02, 0x11, 0xE1,
        0x9B, 0x23, 0x00, 0x02, 0x5B, 0x00, 0xA5, 0xA5,
    ]
    /// Plain SPP UUID (`00001101-0000-1000-8000-00805F9B34FB`).
    public static let plainSPP: [UInt8] = [
        0x00, 0x00, 0x11, 0x01, 0x00, 0x00, 0x10, 0x00,
        0x80, 0x00, 0x00, 0x80, 0x5F, 0x9B, 0x34, 0xFB,
    ]
    /// Google Fast Pair Message Stream (`DF21FE2C-2515-4FDB-8886-F12C4D67927C`) for read-only battery fallback.
    public static let fastPairStream: [UInt8] = [
        0xDF, 0x21, 0xFE, 0x2C, 0x25, 0x15, 0x4F, 0xDB,
        0x88, 0x86, 0xF1, 0x2C, 0x4D, 0x67, 0x92, 0x7C,
    ]
}

/// Discovers paired earbuds and provides async request/response + unsolicited packet transport over IOBluetooth RFCOMM.
@MainActor
public final class RFCOMMTransport: NSObject, IOBluetoothRFCOMMChannelDelegate {
    public private(set) var device: IOBluetoothDevice?
    private var channel: IOBluetoothRFCOMMChannel?
    private var fastPairChannel: IOBluetoothRFCOMMChannel?
    private var decoder = FrameDecoder()
    private var nextSequence: UInt8 = 1
    private var pending: [UInt8: (command: UInt16, continuation: CheckedContinuation<[UInt8], Error>)] = [:]
    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotification: IOBluetoothUserNotification?

    public var onPacket: ((Packet) -> Void)?
    public var onFastPairBattery: (([BatteryCell]) -> Void)?
    public var onDisconnected: (() -> Void)?
    public var onDeviceConnected: ((IOBluetoothDevice) -> Void)?

    public static let debugLogEnabled = ProcessInfo.processInfo.arguments.contains("--log-packets")

    public var isOpen: Bool { channel?.isOpen() ?? false }

    public override init() {
        super.init()
        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(handleAnyDeviceConnected(_:device:))
        )
    }

    deinit {
        connectNotification?.unregister()
        disconnectNotification?.unregister()
    }

    public static func findPreferredConnectedDevice() -> IOBluetoothDevice? {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return nil }
        let connected = paired.filter { $0.isConnected() }
        if let exact = connected.first(where: { ($0.name ?? "").localizedCaseInsensitiveContains("T310") }) {
            return exact
        }
        let keywords = ["realme", "oneplus", "oppo", "enco", "nord", "buds"]
        return connected.first { dev in
            let name = (dev.name ?? "").lowercased()
            return keywords.contains { name.contains($0) }
        }
    }

    public static func findKnownPairedDevice() -> IOBluetoothDevice? {
        if let connected = findPreferredConnectedDevice() { return connected }
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return nil }
        let keywords = ["t310", "realme", "oneplus", "oppo", "enco", "nord", "buds"]
        return paired.first { dev in
            let name = (dev.name ?? "").lowercased()
            return keywords.contains { name.contains($0) }
        }
    }

    public func open(device: IOBluetoothDevice) async throws {
        close()
        self.device = device
        disconnectNotification?.unregister()
        disconnectNotification = device.register(
            forDisconnectNotification: self,
            selector: #selector(handleDeviceDisconnected(_:device:))
        )

        var candidates = findServiceChannels(on: device)
        if candidates.isEmpty {
            let queryUUIDs = [RFCOMMServiceUUID.primary, RFCOMMServiceUUID.secondary, RFCOMMServiceUUID.plainSPP].map {
                var b = $0
                return IOBluetoothSDPUUID(bytes: &b, length: 16)
            }
            device.performSDPQuery(nil, uuids: queryUUIDs)
            for _ in 0..<25 where candidates.isEmpty {
                try await Task.sleep(for: .milliseconds(200))
                candidates = findServiceChannels(on: device)
            }
        }

        guard !candidates.isEmpty else {
            throw TransportError.serviceNotFound
        }

        var lastError: IOReturn = kIOReturnError
        for (label, channelID) in candidates {
            var opened: IOBluetoothRFCOMMChannel?
            let status = device.openRFCOMMChannelSync(&opened, withChannelID: channelID, delegate: self)
            if status == kIOReturnSuccess, let opened {
                self.channel = opened
                log("Opened RFCOMM channel \(channelID) (\(label)) on \(device.name ?? "Unknown")")
                return
            }
            lastError = status
            log(String(format: "RFCOMM channel %d (%@) failed: 0x%08X", channelID, label, status))
        }

        // Control link unavailable (for example, held exclusively); try read-only Fast Pair stream if present.
        tryOpenFastPairBatteryStream(on: device)
        throw TransportError.openFailed(lastError)
    }

    public func close() {
        channel?.close()
        channel = nil
        fastPairChannel?.close()
        fastPairChannel = nil
        decoder = FrameDecoder()
        failAll(TransportError.notConnected)
    }

    public func request(_ command: UInt16, payload: [UInt8] = [], timeout: Duration = .seconds(3)) async throws -> [UInt8] {
        guard let channel, channel.isOpen() else {
            throw TransportError.notConnected
        }
        let seq = allocateSequence()
        let packet = Packet(command: command, sequence: seq, payload: payload)
        logPacket("TX", packet)

        let rawReply: [UInt8] = try await withCheckedThrowingContinuation { continuation in
            pending[seq] = (command, continuation)
            write(packet, on: channel)
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.resolve(seq, with: .failure(TransportError.timeout(command)))
            }
        }

        guard let status = rawReply.first else { return [] }
        if status != 0x00 {
            throw TransportError.rejected(command: command, status: status)
        }
        return rawReply
    }

    /// Sends a request where the full response payload (including status byte) is returned by `request(...)`,
    /// or returns the status-stripped slice.
    public func requestBody(_ command: UInt16, payload: [UInt8] = [], timeout: Duration = .seconds(3)) async throws -> [UInt8] {
        let full = try await request(command, payload: payload, timeout: timeout)
        return Array(full.dropFirst())
    }

    public func sendReply(to packet: Packet, payload: [UInt8]) {
        guard let channel, channel.isOpen() else { return }
        let reply = Packet(command: packet.command | 0x8000, sequence: packet.sequence, payload: payload)
        logPacket("TX reply", reply)
        write(reply, on: channel)
    }

    // MARK: - Private

    private func allocateSequence() -> UInt8 {
        let seq = nextSequence
        nextSequence = nextSequence >= 0xBF ? 1 : nextSequence + 1
        return seq
    }

    private func findServiceChannels(on device: IOBluetoothDevice) -> [(String, BluetoothRFCOMMChannelID)] {
        var found = [(String, BluetoothRFCOMMChannelID)]()
        let ordered: [(String, [UInt8])] = [
            ("079A", RFCOMMServiceUUID.primary),
            ("1107", RFCOMMServiceUUID.secondary),
        ]
        for (label, uuidBytes) in ordered {
            if let ch = channelID(for: uuidBytes, on: device) {
                found.append((label, ch))
            }
        }
        // Only fall back to plain SPP (1101) if neither vendor UUID was advertised, or as last resort.
        if let sppCh = channelID(for: RFCOMMServiceUUID.plainSPP, on: device) {
            found.append(("1101", sppCh))
        }
        return found
    }

    private func channelID(for uuidBytes: [UInt8], on device: IOBluetoothDevice) -> BluetoothRFCOMMChannelID? {
        var mutable = uuidBytes
        let uuid = IOBluetoothSDPUUID(bytes: &mutable, length: 16)
        guard let record = device.getServiceRecord(for: uuid) else {
            return nil
        }
        var ch: BluetoothRFCOMMChannelID = 0
        guard record.getRFCOMMChannelID(&ch) == kIOReturnSuccess else {
            return nil
        }
        return ch
    }

    private func tryOpenFastPairBatteryStream(on device: IOBluetoothDevice) {
        guard let chID = channelID(for: RFCOMMServiceUUID.fastPairStream, on: device) else { return }
        var ch: IOBluetoothRFCOMMChannel?
        if device.openRFCOMMChannelSync(&ch, withChannelID: chID, delegate: self) == kIOReturnSuccess, let ch {
            fastPairChannel = ch
            log("Opened Fast Pair Message Stream fallback on channel \(chID)")
        }
    }

    private func write(_ packet: Packet, on channel: IOBluetoothRFCOMMChannel) {
        let mtu = Int(channel.getMTU())
        let budget = min(WireFraming.defaultBudget, max(64, mtu))
        for var frame in WireFraming.encode(packet, budget: budget) {
            _ = frame.withUnsafeMutableBytes { ptr in
                channel.writeSync(ptr.baseAddress, length: UInt16(ptr.count))
            }
        }
    }

    private func resolve(_ seq: UInt8, with result: Result<[UInt8], Error>) {
        guard let entry = pending.removeValue(forKey: seq) else { return }
        entry.continuation.resume(with: result)
    }

    private func failAll(_ error: Error) {
        let entries = pending
        pending.removeAll()
        for entry in entries.values {
            entry.continuation.resume(throwing: error)
        }
    }

    private func handleIncoming(_ bytes: [UInt8], on incomingChannel: IOBluetoothRFCOMMChannel) {
        if incomingChannel == fastPairChannel {
            handleFastPairStream(bytes)
            return
        }

        for packet in decoder.feed(bytes) {
            logPacket("RX", packet)
            if packet.isResponse, let entry = pending[packet.sequence], entry.command == packet.baseCommand {
                resolve(packet.sequence, with: .success(packet.payload))
            } else if packet.isResponse,
                      let matchingSeq = pending.first(where: { $0.value.command == packet.baseCommand })?.key,
                      pending.count == 1 {
                // Fallback for seqless firmwares if exactly one matching command is in flight.
                resolve(matchingSeq, with: .success(packet.payload))
            } else {
                onPacket?(packet)
            }
        }
    }

    private func handleFastPairStream(_ bytes: [UInt8]) {
        // Message format: <group> <code> <len u16 BE> <data...>
        var idx = 0
        while idx + 4 <= bytes.count {
            let group = bytes[idx]
            let code = bytes[idx + 1]
            let len = (Int(bytes[idx + 2]) << 8) | Int(bytes[idx + 3])
            idx += 4
            guard idx + len <= bytes.count else { break }
            let data = Array(bytes[idx..<(idx + len)])
            idx += len
            if group == 0x03 && code == 0x03 && data.count >= 3 {
                let cells = [
                    BatteryCell(part: 1, level: data[0] & 0x7F, charging: (data[0] & 0x80) != 0),
                    BatteryCell(part: 2, level: data[1] & 0x7F, charging: (data[1] & 0x80) != 0),
                    BatteryCell(part: 3, level: data[2] & 0x7F, charging: (data[2] & 0x80) != 0),
                ]
                onFastPairBattery?(cells)
            }
        }
    }

    // MARK: - IOBluetooth Notifications & Delegate

    @objc private func handleAnyDeviceConnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let name = (device.name ?? "").lowercased()
        let keywords = ["t310", "realme", "oneplus", "oppo", "enco", "nord", "buds"]
        guard keywords.contains(where: { name.contains($0) }) else { return }
        log("Bluetooth device connected: \(device.name ?? "Unknown")")
        onDeviceConnected?(device)
    }

    @objc private func handleDeviceDisconnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        if device == self.device {
            log("Bluetooth device disconnected: \(device.name ?? "Unknown")")
            close()
            onDisconnected?()
        }
    }

    nonisolated public func rfcommChannelData(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        data dataPointer: UnsafeMutableRawPointer!,
        length dataLength: Int
    ) {
        guard let dataPointer, dataLength > 0 else { return }
        let bytes = Array(UnsafeBufferPointer(
            start: dataPointer.assumingMemoryBound(to: UInt8.self),
            count: dataLength
        ))
        MainActor.assumeIsolated {
            self.handleIncoming(bytes, on: rfcommChannel)
        }
    }

    nonisolated public func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        MainActor.assumeIsolated {
            if rfcommChannel == self.fastPairChannel {
                self.fastPairChannel = nil
                return
            }
            self.channel = nil
            self.failAll(TransportError.notConnected)
            self.onDisconnected?()
        }
    }

    private func log(_ msg: String) {
        guard Self.debugLogEnabled else { return }
        fputs("[MacLink] \(msg)\n", stderr)
    }

    private func logPacket(_ dir: String, _ packet: Packet) {
        guard Self.debugLogEnabled else { return }
        let hex = packet.payload.map { String(format: "%02X", $0) }.joined(separator: " ")
        fputs(String(format: "[MacLink] %@ cmd=0x%04X seq=0x%02X [%@]\n", dir, packet.command, packet.sequence, hex), stderr)
    }
}
