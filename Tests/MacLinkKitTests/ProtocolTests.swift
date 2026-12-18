import XCTest
@testable import MacLinkKit

final class ProtocolTests: XCTestCase {
    func testWholeFrameEncodingMatchesSpecExamples() {
        let handshake = WireFraming.encode(Packet(command: CommandID.handshake, sequence: 1))
        XCTAssertEqual(handshake, [[0xAA, 0x07, 0x00, 0x00, 0x00, 0x01, 0x01, 0x00, 0x00]])

        let ancOff = WireFraming.encode(
            Packet(command: CommandID.ancWrite, sequence: 6, payload: CommandPayload.ancSetMask(0x01))
        )
        XCTAssertEqual(ancOff, [[0xAA, 0x0A, 0x00, 0x00, 0x04, 0x04, 0x06, 0x03, 0x00, 0x01, 0x01, 0x01]])

        let longPayload = Array(repeating: UInt8(0x2A), count: 124)
        let longFrames = WireFraming.encode(Packet(command: 0x0418, sequence: 3, payload: longPayload))
        XCTAssertEqual(Array(longFrames[0].prefix(3)), [0xAA, 0x83, 0x01])
    }

    func testSliceReassemblyAndNoiseResync() {
        let payload = Array(0..<40).map { UInt8($0) }
        let original = Packet(command: 0x0418, sequence: 9, payload: payload)
        let frames = WireFraming.encode(original, budget: 18)
        XCTAssertGreaterThan(frames.count, 2)

        var decoder = FrameDecoder()
        // Feed noisy bytes before first frame, then chunk by 3 bytes.
        let noise: [UInt8] = [0x11, 0x22, 0x33]
        let flatFrames: [UInt8] = frames.flatMap { $0 }
        let stream: [UInt8] = noise + flatFrames
        var decoded = [Packet]()
        for idx in stride(from: 0, to: stream.count, by: 3) {
            let chunk = Array(stream[idx..<min(idx + 3, stream.count)])
            decoded.append(contentsOf: decoder.feed(chunk))
        }
        XCTAssertEqual(decoded, [original])
    }

    func testRealmeT310FlaggedPushDecoding() {
        // Captured T310 fit test push with Slice = 0x08
        let frame: [UInt8] = [0xAA, 0x0C, 0x08, 0x00, 0x04, 0x02, 0x42, 0x05, 0x00, 0x04, 0x01, 0x01, 0x02, 0x01]
        var decoder = FrameDecoder()
        let packets = decoder.feed(frame)
        XCTAssertEqual(packets.count, 1)
        let msg = ProtocolDecoder.decode(packets[0])
        XCTAssertEqual(msg, .fitTest(left: 1, right: 1))
    }

    func testBatteryAndBassBandsDecoding() {
        let batteryReply = Packet(command: 0x8106, sequence: 1, payload: [0x00, 0x03, 0x01, 0x64, 0x02, 0xE4, 0x03, 0x55])
        XCTAssertEqual(
            ProtocolDecoder.decode(batteryReply),
            .battery([
                BatteryCell(part: 1, level: 100, charging: false),
                BatteryCell(part: 2, level: 100, charging: true),
                BatteryCell(part: 3, level: 85, charging: false),
            ])
        )

        // Captured T310 0x812C reply: +3 low, -3 mid, +2 high
        let bassReply = Packet(
            command: 0x812C,
            sequence: 2,
            payload: [0x00, 0x03, 0xFB, 0x05, 0x03, 0x01, 0xFB, 0x05, 0xFD, 0x02, 0xFB, 0x05, 0x02, 0x03]
        )
        if case .bassBands(let bands) = ProtocolDecoder.decode(bassReply) {
            XCTAssertEqual(bands.count, 3)
            XCTAssertEqual(bands[0].band, 1)
            XCTAssertEqual(bands[0].level, 3)
            XCTAssertEqual(bands[1].band, 2)
            XCTAssertEqual(bands[1].level, -3)
            XCTAssertEqual(bands[2].band, 3)
            XCTAssertEqual(bands[2].level, 2)
        } else {
            XCTFail("Failed to decode bass bands")
        }
    }

    func testRealmeANCProfileMapping() {
        let t310 = EarbudProfile.realmeBudsT310
        XCTAssertEqual(t310.ancSetMask(mode: .off, depth: .deep), 0x01)
        XCTAssertEqual(t310.ancSetMask(mode: .transparency, depth: .deep), 0x02)
        XCTAssertEqual(t310.ancSetMask(mode: .anc, depth: .light), 0x04)
        XCTAssertEqual(t310.ancSetMask(mode: .anc, depth: .deep), 0x08)
        XCTAssertEqual(t310.ancSetMask(mode: .anc, depth: .medium), 0x10)

        XCTAssertEqual(t310.decodeANC(mask: 0x08).mode, .anc)
        XCTAssertEqual(t310.decodeANC(mask: 0x08).depth, .deep)
        XCTAssertEqual(t310.decodeANC(mask: 0x02).mode, .transparency)
        XCTAssertEqual(t310.decodeANC(mask: 0x01).mode, .off)
    }

    func testDualDeviceDecodingAndActionPayload() {
        let name = Array("Pixel 10a".utf8)
        let rawMac: [UInt8] = [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]
        let payload: [UInt8] = [0x00, 0x01] + rawMac + [UInt8(3 + name.count), 0x02, 0x01, UInt8(name.count)] + name
        if case .dualDevices(let devices) = ProtocolDecoder.decode(Packet(command: 0x8112, sequence: 4, payload: payload)) {
            XCTAssertEqual(devices.count, 1)
            XCTAssertEqual(devices[0].name, "Pixel 10a")
            XCTAssertTrue(devices[0].connected)
            XCTAssertTrue(devices[0].isThisDevice)
            XCTAssertEqual(devices[0].displayMac, "AA:BB:CC:DD:EE:FF")
            XCTAssertEqual(
                CommandPayload.deviceAction(rawMac: devices[0].rawMac, action: .disconnect),
                [0x01, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 0x00]
            )
        } else {
            XCTFail("Failed to decode dual devices")
        }
    }

    @MainActor
    func testSingleBudInBoxHidesDockedBud() {
        let controller = BudsController()
        controller.enterPreviewMode()

        // 1. Both buds out + lid open -> both L and R visible
        controller.applyBattery([
            BatteryCell(part: 1, level: 95, charging: false),
            BatteryCell(part: 2, level: 100, charging: false),
            BatteryCell(part: 3, level: 40, charging: false),
        ])
        controller.applyWearing([
            WearEntry(part: 1, state: 1),
            WearEntry(part: 2, state: 1),
        ])
        XCTAssertEqual(controller.visibleLeftBatteryText, "L 95%")
        XCTAssertEqual(controller.visibleRightBatteryText, "R 100%")
        XCTAssertEqual(controller.visibleCaseBatteryText, "Case 40%")
        XCTAssertEqual(controller.menuBarBatteryLabel, "95%")

        // 2. Left bud placed in open box -> Left disappears, only Right + Case shown
        controller.applyBattery([
            BatteryCell(part: 1, level: 95, charging: true),
            BatteryCell(part: 2, level: 100, charging: false),
            BatteryCell(part: 3, level: 40, charging: false),
        ])
        controller.applyWearing([
            WearEntry(part: 1, state: 4),
            WearEntry(part: 2, state: 1),
        ])
        XCTAssertNil(controller.visibleLeftBatteryText)
        XCTAssertEqual(controller.visibleRightBatteryText, "R 100%")
        XCTAssertEqual(controller.visibleCaseBatteryText, "Case 40%")
        XCTAssertEqual(controller.menuBarBatteryLabel, "100%")

        // 3. Lid closed -> Left omitted, Case level 0 -> only Right bud remains
        controller.applyBattery([
            BatteryCell(part: 2, level: 100, charging: false),
            BatteryCell(part: 3, level: 0, charging: false),
        ])
        XCTAssertNil(controller.visibleLeftBatteryText)
        XCTAssertEqual(controller.visibleRightBatteryText, "R 100%")
        XCTAssertNil(controller.visibleCaseBatteryText)
        XCTAssertEqual(controller.menuBarBatteryLabel, "100%")
        XCTAssertFalse(controller.isExpanded)
        controller.isExpanded.toggle()
        XCTAssertTrue(controller.isExpanded)
    }
}
