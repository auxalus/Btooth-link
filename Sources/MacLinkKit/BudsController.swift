import Foundation
import IOBluetooth

public enum ConnectionStatus: Equatable, Sendable {
    case connected
    case connecting
    case preview
    case disconnected

    public var label: String {
        switch self {
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .preview: "Preview"
        case .disconnected: "Disconnected"
        }
    }
}

public enum FitTestStatus: Equatable, Sendable {
    case idle
    case running
    case completed(left: FitResultCode?, right: FitResultCode?)
    case failed(String)
}

public enum AppScreen: Hashable, Sendable {
    case main
    case eq
    case spatial
    case dualDevice
    case mindFlow
    case fitTest
    case gestures
}

/// Coordinates Bluetooth RFCOMM telemetry, command writes, and UI state for realme Buds T310.
@MainActor
public final class BudsController: ObservableObject {
    @Published public var activeScreen: AppScreen = .main
    @Published public var isExpanded: Bool = false
    @Published public private(set) var connectionStatus: ConnectionStatus = .disconnected
    @Published public var isPreviewMode: Bool = false
    @Published public var statusBanner: String?

    @Published public private(set) var profile: EarbudProfile = .realmeBudsT310
    @Published public private(set) var bitmap: CommandBitmap = CommandBitmap(rawBytes: [])
    @Published public var deviceName: String = "realme Buds T310"
    @Published public var firmwareVersion: String?

    // Battery & wear
    @Published public var leftBattery: Int?
    @Published public var leftCharging: Bool = false
    @Published public var rightBattery: Int?
    @Published public var rightCharging: Bool = false
    @Published public var caseBattery: Int?
    @Published public var caseCharging: Bool = false
    @Published public var wearEntries: [WearEntry] = []

    // Noise control
    @Published public var noiseMode: NoiseMode = .off
    @Published public var ancDepth: ANCDepth = .deep
    @Published public var windNoiseReduction: Bool = false
    @Published public var holdCycleMask: UInt32 = 0x0B // Off + Transparency + ANC

    // Sound effects
    @Published public var dynamicAudioEnabled: Bool = false
    @Published public var bassBandLevels: [Int8] = [0, 0, 0] // Low, Mid, High (-5..+5)
    @Published public var selectedEQPresetID: UInt8 = 3 // Clear Bass
    @Published public var customEQPresets: [CustomEQPreset] = []
    @Published public var spatialAudioEnabled: Bool = false
    @Published public var volumeEnhancerEnabled: Bool = false

    // Device & modes
    @Published public var dualDeviceEnabled: Bool = true
    @Published public var dualDevices: [DualDeviceEntry] = []
    @Published public var gameModeEnabled: Bool = false
    @Published public var gestureBindings: [GestureBinding] = []
    @Published public var fitTestStatus: FitTestStatus = .idle
    @Published public var isRingingBuds: Bool = false
    @Published public var activeMindFlowTrack: String? = "Rain & Thunder"

    private let transport = RFCOMMTransport()
    private var connectTask: Task<Void, Never>?
    private var fitTimeoutTask: Task<Void, Never>?
    private var bannerTask: Task<Void, Never>?
    private var wearRefreshTask: Task<Void, Never>?
    private var pollTimer: Timer?

    public init() {
        wireTransport()
    }

    public var menuBarBatteryLabel: String {
        if connectionStatus == .preview {
            let visible = [visibleLeftBatteryValue, visibleRightBatteryValue].compactMap { $0 }
            if let minBud = visible.min() { return "\(minBud)%" }
            return "\(leftBattery ?? 100)%"
        }
        guard connectionStatus == .connected else {
            return ""
        }
        let budLevels = [visibleLeftBatteryValue, visibleRightBatteryValue].compactMap { $0 }
        if let minBud = budLevels.min() {
            return "\(minBud)%"
        }
        return ""
    }

    public var ancStatusSubtitle: String {
        switch noiseMode {
        case .anc: "ANC · \(ancDepth.rawValue)"
        case .off: "Off"
        case .transparency: "Transparency"
        }
    }

    public var eqSubtitle: String {
        if let activeCustom = customEQPresets.first(where: { $0.selected }) {
            return activeCustom.name
        }
        return profile.eqPresets.first(where: { $0.id == selectedEQPresetID })?.name ?? "Clear Bass"
    }

    public var spatialSubtitle: String {
        spatialAudioEnabled ? "On · 360° surround" : "Off · 360° surround"
    }

    public var dualDeviceSubtitle: String {
        let connectedNames = dualDevices.filter { $0.connected }.map { shortDeviceName($0.name) }
        if !connectedNames.isEmpty {
            return connectedNames.prefix(2).joined(separator: " & ")
        }
        return dualDeviceEnabled ? "Enabled" : "Off"
    }

    public var visibleLeftBatteryValue: Int? {
        guard let leftBattery, leftBattery > 0 else { return nil }
        let leftInBox = isBudInBox(part: 1, charging: leftCharging)
        let rightOut = (rightBattery ?? 0) > 0 && !isBudInBox(part: 2, charging: rightCharging)
        if leftInBox && rightOut { return nil }
        return leftBattery
    }

    public var visibleRightBatteryValue: Int? {
        guard let rightBattery, rightBattery > 0 else { return nil }
        let rightInBox = isBudInBox(part: 2, charging: rightCharging)
        let leftOut = (leftBattery ?? 0) > 0 && !isBudInBox(part: 1, charging: leftCharging)
        if rightInBox && leftOut { return nil }
        return rightBattery
    }

    public var visibleLeftBatteryText: String? {
        guard let value = visibleLeftBatteryValue else { return nil }
        return leftCharging ? "L \(value)%⚡" : "L \(value)%"
    }

    public var visibleRightBatteryText: String? {
        guard let value = visibleRightBatteryValue else { return nil }
        return rightCharging ? "R \(value)%⚡" : "R \(value)%"
    }

    public var visibleCaseBatteryText: String? {
        guard let caseBattery, caseBattery > 0 else { return nil }
        return caseCharging ? "Case \(caseBattery)%⚡" : "Case \(caseBattery)%"
    }

    private func isBudInBox(part: UInt8, charging: Bool) -> Bool {
        if charging { return true }
        guard !wearEntries.isEmpty else { return false }
        if let entry = wearEntries.first(where: { $0.part == part }) {
            return !(entry.isOutOfCase || entry.isInEar)
        }
        return true
    }

    // MARK: - Lifecycle

    public func refreshLiveStatus() {
        guard !isPreviewMode, transport.isOpen else { return }
        Task { [weak self] in
            guard let self else { return }
            await self.refreshBatteryIfConnected()
            await self.readWearing()
            await self.readANCMode()
        }
    }

    public func start() {
        connectIfAvailable()
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshBatteryIfConnected()
            }
        }
    }

    public func connectIfAvailable() {
        connectTask?.cancel()
        connectTask = Task { [weak self] in
            await self?.performConnect()
        }
    }

    public func enterPreviewMode() {
        isPreviewMode = true
        connectionStatus = .preview
        deviceName = "realme Buds T310"
        profile = .realmeBudsT310
        leftBattery = 100
        leftCharging = false
        rightBattery = 100
        rightCharging = false
        caseBattery = 85
        caseCharging = false
        noiseMode = .off
        ancDepth = .deep
        dynamicAudioEnabled = false
        bassBandLevels = [3, -2, 2]
        selectedEQPresetID = 3
        customEQPresets = []
        spatialAudioEnabled = false
        volumeEnhancerEnabled = false
        dualDeviceEnabled = true
        dualDevices = [
            DualDeviceEntry(rawMac: [0x11, 0x22, 0x33, 0x44, 0x55, 0x66], name: "MacBook Air", connected: true, flags: 0x03),
            DualDeviceEntry(rawMac: [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF], name: "Pixel 10a", connected: true, flags: 0x00),
            DualDeviceEntry(rawMac: [0x10, 0x20, 0x30, 0x40, 0x50, 0x60], name: "realme 7", connected: false, flags: 0x00),
            DualDeviceEntry(rawMac: [0x70, 0x80, 0x90, 0xA0, 0xB0, 0xC0], name: "NOTEBOOK", connected: false, flags: 0x00),
        ]
        gameModeEnabled = false
        gestureBindings = [
            GestureBinding(device: 1, button: 1, action: 2, function: GestureFunction.playPause.rawValue),
            GestureBinding(device: 1, button: 1, action: 3, function: GestureFunction.nextTrack.rawValue),
            GestureBinding(device: 1, button: 1, action: 4, function: GestureFunction.switchNoiseControl.rawValue),
            GestureBinding(device: 2, button: 1, action: 2, function: GestureFunction.playPause.rawValue),
            GestureBinding(device: 2, button: 1, action: 3, function: GestureFunction.nextTrack.rawValue),
            GestureBinding(device: 2, button: 1, action: 4, function: GestureFunction.switchNoiseControl.rawValue),
        ]
        showBanner("Preview mode active — UI controls simulated")
    }

    public func exitPreviewAndReconnect() {
        isPreviewMode = false
        connectIfAvailable()
    }

    // MARK: - Actions

    public func setNoiseMode(_ mode: NoiseMode, depth: ANCDepth? = nil) {
        let targetDepth = depth ?? ancDepth
        let prevMode = noiseMode
        let prevDepth = ancDepth
        noiseMode = mode
        ancDepth = targetDepth

        guard !isPreviewMode else { return }
        guard transport.isOpen else {
            showBanner("Not connected to earbuds")
            noiseMode = prevMode
            ancDepth = prevDepth
            return
        }

        let mask = profile.ancSetMask(mode: mode, depth: targetDepth)
        Task {
            do {
                _ = try await transport.request(CommandID.ancWrite, payload: CommandPayload.ancSetMask(mask))
                try? await Task.sleep(for: .milliseconds(120))
                await readANCMode()
            } catch {
                noiseMode = prevMode
                ancDepth = prevDepth
                showBanner(error.localizedDescription)
            }
        }
    }

    public func setHoldCycleMask(_ mask: UInt32) {
        // Ensure at least one mode remains in the cycle.
        let safeMask = mask == 0 ? 0x01 : mask
        holdCycleMask = safeMask
        guard !isPreviewMode, transport.isOpen else { return }
        Task {
            do {
                _ = try await transport.request(CommandID.ancWrite, payload: CommandPayload.holdCycle(kind: 0x01, mask: safeMask))
                try? await Task.sleep(for: .milliseconds(100))
                await readHoldCycle()
            } catch {
                showBanner(error.localizedDescription)
            }
        }
    }

    public func toggleDynamicAudio() {
        setFeatureSwitch(FeatureSwitchID.dynamicAudio, enabled: !dynamicAudioEnabled) { [weak self] val in
            self?.dynamicAudioEnabled = val
        }
    }

    public func setBassBand(band: Int, level: Int8) {
        guard (1...3).contains(band) else { return }
        let clamped = max(-5, min(5, level))
        bassBandLevels[band - 1] = clamped
        guard !isPreviewMode, transport.isOpen else { return }
        Task {
            do {
                _ = try await transport.request(
                    CommandID.bassSet,
                    payload: CommandPayload.bassBand(level: clamped, band: UInt8(band))
                )
            } catch {
                showBanner(error.localizedDescription)
            }
        }
    }

    public func selectEQPreset(_ presetID: UInt8) {
        let previous = selectedEQPresetID
        selectedEQPresetID = presetID
        for i in customEQPresets.indices {
            customEQPresets[i].selected = false
        }

        guard !isPreviewMode, transport.isOpen else { return }
        Task {
            do {
                _ = try await transport.request(CommandID.eqSelect, payload: CommandPayload.eqSelect(presetID))
                try? await Task.sleep(for: .milliseconds(100))
                await readEQState()
            } catch {
                selectedEQPresetID = previous
                showBanner(error.localizedDescription)
            }
        }
    }

    public func createOrSaveCustomEQ(_ preset: CustomEQPreset) {
        let isNew = preset.id == 0
        if isNew {
            var next = preset
            next.selected = true
            for i in customEQPresets.indices { customEQPresets[i].selected = false }
            customEQPresets.append(next)
        } else if let idx = customEQPresets.firstIndex(where: { $0.id == preset.id }) {
            for i in customEQPresets.indices { customEQPresets[i].selected = false }
            var updated = preset
            updated.selected = true
            customEQPresets[idx] = updated
        }

        guard !isPreviewMode, transport.isOpen else { return }
        Task {
            do {
                let action: EQSaveAction = isNew ? .create : .save
                _ = try await transport.request(CommandID.eqCustomSave, payload: CommandPayload.eqCustom(action: action, preset: preset))
                try? await Task.sleep(for: .milliseconds(120))
                await readEQState()
            } catch {
                showBanner(error.localizedDescription)
            }
        }
    }

    public func deleteCustomEQ(_ preset: CustomEQPreset) {
        customEQPresets.removeAll { $0.id == preset.id }
        guard !isPreviewMode, transport.isOpen else { return }
        Task {
            do {
                _ = try await transport.request(CommandID.eqCustomSave, payload: CommandPayload.eqCustom(action: .delete, preset: preset))
                try? await Task.sleep(for: .milliseconds(120))
                await readEQState()
            } catch {
                showBanner(error.localizedDescription)
            }
        }
    }

    public func setSpatialAudio(_ enabled: Bool) {
        setFeatureSwitch(FeatureSwitchID.spatialAudio, enabled: enabled) { [weak self] val in
            self?.spatialAudioEnabled = val
        }
    }

    public func toggleVolumeEnhancer() {
        let next = !volumeEnhancerEnabled
        volumeEnhancerEnabled = next
        guard !isPreviewMode else { return }
        guard transport.isOpen else {
            volumeEnhancerEnabled = !next
            showBanner("Not connected to earbuds")
            return
        }
        Task {
            do {
                _ = try await transport.request(CommandID.volumeEnhancer, payload: [next ? 0x01 : 0x00])
            } catch {
                volumeEnhancerEnabled = !next
                showBanner(error.localizedDescription)
            }
        }
    }

    public func toggleWindNoiseReduction() {
        setFeatureSwitch(FeatureSwitchID.windNoise, enabled: !windNoiseReduction) { [weak self] val in
            self?.windNoiseReduction = val
        }
    }

    public func toggleDualDevice() {
        let next = !dualDeviceEnabled
        setFeatureSwitch(FeatureSwitchID.dualConnection, enabled: next) { [weak self] val in
            self?.dualDeviceEnabled = val
        }
        guard !isPreviewMode, transport.isOpen else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            if bitmap.supports(CommandID.dualFollowup) {
                _ = try? await transport.request(
                    CommandID.dualFollowup,
                    payload: CommandPayload.dualFollowup(autoSwitchOff: !next)
                )
            }
            await readDualDevices()
        }
    }

    public func performDualDeviceAction(_ device: DualDeviceEntry, action: DualDeviceAction) {
        if isPreviewMode {
            switch action {
            case .connect:
                dualDevices = dualDevices.map {
                    $0.id == device.id ? DualDeviceEntry(rawMac: $0.rawMac, name: $0.name, connected: true, flags: $0.flags) : $0
                }
            case .disconnect:
                dualDevices = dualDevices.map {
                    $0.id == device.id ? DualDeviceEntry(rawMac: $0.rawMac, name: $0.name, connected: false, flags: $0.flags) : $0
                }
            case .forget:
                dualDevices.removeAll { $0.id == device.id }
            }
            return
        }

        guard transport.isOpen else {
            showBanner("Not connected to earbuds")
            return
        }

        Task {
            do {
                if profile.usesDeviceActionCommand && bitmap.supports(CommandID.deviceAction) {
                    _ = try await transport.request(
                        CommandID.deviceAction,
                        payload: CommandPayload.deviceAction(rawMac: device.rawMac, action: action)
                    )
                } else if bitmap.supports(CommandID.deviceManager) {
                    _ = try await transport.request(
                        CommandID.deviceManager,
                        payload: CommandPayload.deviceManager(rawMac: device.rawMac, action: action)
                    )
                }
                try? await Task.sleep(for: .milliseconds(300))
                await readDualDevices()
            } catch {
                showBanner(error.localizedDescription)
            }
        }
    }

    public func toggleGameMode() {
        let next = !gameModeEnabled
        gameModeEnabled = next
        guard !isPreviewMode else { return }
        guard transport.isOpen else {
            gameModeEnabled = !next
            showBanner("Not connected to earbuds")
            return
        }

        Task {
            do {
                _ = try await transport.request(
                    CommandID.featureWrite,
                    payload: CommandPayload.setFeature(FeatureSwitchID.gameMode, on: next)
                )
                // T310 applies game mode after ~350-1000ms and does not push event 05.
                try? await Task.sleep(for: .milliseconds(600))
                await readFeatures([FeatureSwitchID.gameMode])
            } catch {
                gameModeEnabled = !next
                showBanner(error.localizedDescription)
            }
        }
    }

    public func startFitTest() {
        fitTimeoutTask?.cancel()
        fitTestStatus = .running

        if isPreviewMode {
            fitTimeoutTask = Task {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                fitTestStatus = .completed(left: .good, right: .good)
            }
            return
        }

        guard transport.isOpen else {
            fitTestStatus = .failed("Not connected to earbuds")
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.transport.request(CommandID.fitTest, payload: [0x01])
                self.fitTimeoutTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled, let self else { return }
                    if case .running = self.fitTestStatus {
                        _ = try? await self.transport.request(CommandID.fitTest, payload: [0x00])
                        self.fitTestStatus = .failed("Fit test timed out. Make sure both earbuds are in your ears.")
                    }
                }
            } catch {
                self.fitTestStatus = .failed(error.localizedDescription)
            }
        }
    }

    public func stopFitTest() {
        fitTimeoutTask?.cancel()
        if case .running = fitTestStatus {
            fitTestStatus = .idle
        }
        guard !isPreviewMode, transport.isOpen else { return }
        Task {
            _ = try? await transport.request(CommandID.fitTest, payload: [0x00])
        }
    }

    public func updateGesture(device side: UInt8, action: GestureActionKind, function: GestureFunction) {
        let updated: [GestureBinding]
        if gestureBindings.contains(where: { $0.device == side && $0.button == 1 && $0.action == action.rawValue }) {
            updated = gestureBindings.map { binding in
                var copy = binding
                if copy.device == side && copy.button == 1 && copy.action == action.rawValue {
                    copy.function = function.rawValue
                }
                return copy
            }
        } else {
            updated = gestureBindings + [GestureBinding(device: side, button: 1, action: action.rawValue, function: function.rawValue)]
        }

        let previous = gestureBindings
        gestureBindings = updated

        guard !isPreviewMode, transport.isOpen else { return }
        Task {
            do {
                _ = try await transport.request(CommandID.gesturesWrite, payload: CommandPayload.gestureTable(updated))
                try? await Task.sleep(for: .milliseconds(120))
                await readGestures()
            } catch {
                gestureBindings = previous
                showBanner(error.localizedDescription)
            }
        }
    }

    public func gestureFunction(device side: UInt8, action: GestureActionKind) -> UInt8 {
        gestureBindings.first(where: { $0.device == side && $0.button == 1 && $0.action == action.rawValue })?.function
            ?? GestureFunction.none.rawValue
    }

    public func toggleFindEarbuds() {
        let next = !isRingingBuds
        isRingingBuds = next
        guard !isPreviewMode, transport.isOpen else { return }
        Task {
            do {
                _ = try await transport.request(CommandID.findBuds, payload: [next ? 0x01 : 0x00])
            } catch {
                isRingingBuds = !next
                showBanner(error.localizedDescription)
            }
        }
    }

    // MARK: - Connection & Init Sequence

    private func wireTransport() {
        transport.onPacket = { [weak self] packet in
            self?.handleUnsolicited(packet)
        }
        transport.onFastPairBattery = { [weak self] cells in
            self?.applyBattery(cells)
        }
        transport.onDisconnected = { [weak self] in
            guard let self else { return }
            if !self.isPreviewMode {
                self.connectionStatus = .disconnected
            }
        }
        transport.onDeviceConnected = { [weak self] _ in
            guard let self, !self.isPreviewMode else { return }
            self.connectIfAvailable()
        }
    }

    private func performConnect() async {
        guard !isPreviewMode else { return }
        guard let device = RFCOMMTransport.findPreferredConnectedDevice() else {
            connectionStatus = .disconnected
            return
        }

        connectionStatus = .connecting
        let btName = device.name ?? "realme Buds T310"
        deviceName = btName
        profile = EarbudProfile.resolve(productID: nil, bluetoothName: btName)

        do {
            try await transport.open(device: device)
            try await Task.sleep(for: .milliseconds(250))

            // 1. Handshake (0x0100)
            let bitmapBytes = try await transport.requestBody(CommandID.handshake)
            bitmap = CommandBitmap(rawBytes: bitmapBytes)

            // 2. Product ID (0x0103)
            if let pidBytes = try? await transport.request(CommandID.productID),
               case .productID(let pid) = ProtocolDecoder.decode(Packet(command: 0x8103, sequence: 0, payload: pidBytes)) {
                profile = EarbudProfile.resolve(productID: pid, bluetoothName: btName)
            }

            // 3. Query offered broadcast codes & subscribe (0x0200 -> 0x0205 / 0x0201)
            await subscribeToNotifications()

            connectionStatus = .connected

            // 4. Initial state reads (spaced smoothly per OPPO-PROTOCOL.md section 6)
            await readFeatures(profile.statusQueryIDs)
            await readANCMode()
            await readHoldCycle()
            await refreshBatteryIfConnected()
            await readWearing()
            await readEQState()
            await readDualDevices()
            await readGestures()
            await readFirmware()

            // Spatial source on realme models (0x041E 00 = earbuds render 3D audio)
            if profile.isRealmeModel && bitmap.supports(CommandID.spatialSource) {
                _ = try? await transport.request(CommandID.spatialSource, payload: [0x00])
            }
        } catch {
            if !isPreviewMode {
                connectionStatus = .disconnected
                showBanner(error.localizedDescription)
            }
        }
    }

    private func subscribeToNotifications() async {
        var offered = [UInt8]()
        if let raw = try? await transport.request(CommandID.broadcastQuery),
           case .offeredCodes(let codes) = ProtocolDecoder.decode(Packet(command: 0x8200, sequence: 0, payload: raw)) {
            offered = codes
        }

        var wanted: [UInt8] = [PushEventCode.battery, PushEventCode.wearing, PushEventCode.anc]
        if bitmap.supports(CommandID.fitTest) { wanted.append(PushEventCode.fitTest) }
        if bitmap.supports(CommandID.devicesRead) { wanted.append(PushEventCode.dualDevices) }
        let toSubscribe = offered.isEmpty ? wanted : wanted.filter { offered.contains($0) }
        guard !toSubscribe.isEmpty else { return }

        if bitmap.supports(CommandID.subscribe) {
            _ = try? await transport.request(CommandID.subscribe, payload: CommandPayload.subscribe(toSubscribe))
        } else {
            for code in toSubscribe {
                _ = try? await transport.request(CommandID.registerOne, payload: [code])
            }
        }
    }

    private func readFeatures(_ ids: [UInt8]) async {
        guard transport.isOpen, !ids.isEmpty else { return }
        if let raw = try? await transport.request(CommandID.featuresRead, payload: CommandPayload.features(ids)),
           case .features(let pairs) = ProtocolDecoder.decode(Packet(command: 0x810D, sequence: 0, payload: raw)) {
            applyFeaturePairs(pairs)
        }
    }

    private func readANCMode() async {
        guard transport.isOpen, bitmap.supports(CommandID.ancRead) else { return }
        if let raw = try? await transport.request(CommandID.ancRead, payload: CommandPayload.ancRead(what: 0x01, arg: 0x01)),
           case .anc(let ancVal) = ProtocolDecoder.decode(Packet(command: 0x810C, sequence: 0, payload: raw)) {
            applyANC(ancVal)
        }
    }

    private func readHoldCycle() async {
        guard transport.isOpen, bitmap.supports(CommandID.ancRead) else { return }
        if let raw = try? await transport.request(CommandID.ancRead, payload: CommandPayload.ancRead(what: 0x02, arg: 0x01)),
           case .anc(let ancVal) = ProtocolDecoder.decode(Packet(command: 0x810C, sequence: 0, payload: raw)) {
            applyANC(ancVal)
        }
    }

    private func refreshBatteryIfConnected() async {
        guard !isPreviewMode, transport.isOpen else { return }
        if let raw = try? await transport.request(CommandID.battery),
           case .battery(let cells) = ProtocolDecoder.decode(Packet(command: 0x8106, sequence: 0, payload: raw)) {
            applyBattery(cells)
        }
    }

    private func readWearing() async {
        guard transport.isOpen, bitmap.supports(CommandID.wearing) else { return }
        if let raw = try? await transport.request(CommandID.wearing),
           case .wearing(let entries, _) = ProtocolDecoder.decode(Packet(command: 0x8109, sequence: 0, payload: raw)) {
            applyWearing(entries)
        }
    }

    private func readEQState() async {
        guard transport.isOpen else { return }
        if bitmap.supports(CommandID.eqCurrent),
           let raw = try? await transport.request(CommandID.eqCurrent),
           case .eqCurrent(let id) = ProtocolDecoder.decode(Packet(command: 0x810F, sequence: 0, payload: raw)) {
            selectedEQPresetID = id
        }
        if bitmap.supports(CommandID.eqCustomList),
           let raw = try? await transport.request(CommandID.eqCustomList),
           case .eqCustom(let list) = ProtocolDecoder.decode(Packet(command: 0x8122, sequence: 0, payload: raw)) {
            customEQPresets = list
        }
        if bitmap.supports(CommandID.bassBandsRead),
           let raw = try? await transport.request(CommandID.bassBandsRead),
           case .bassBands(let bands) = ProtocolDecoder.decode(Packet(command: 0x812C, sequence: 0, payload: raw)) {
            applyBassBands(bands)
        }
    }

    private func readDualDevices() async {
        guard transport.isOpen, bitmap.supports(CommandID.devicesRead) else { return }
        if let raw = try? await transport.request(CommandID.devicesRead),
           case .dualDevices(let list) = ProtocolDecoder.decode(Packet(command: 0x8112, sequence: 0, payload: raw)) {
            dualDevices = list
        }
    }

    private func readGestures() async {
        guard transport.isOpen, bitmap.supports(CommandID.gestures) else { return }
        if let raw = try? await transport.request(CommandID.gestures),
           case .gestures(let list) = ProtocolDecoder.decode(Packet(command: 0x8108, sequence: 0, payload: raw)) {
            gestureBindings = list
        }
    }

    private func readFirmware() async {
        guard transport.isOpen, bitmap.supports(CommandID.firmware) else { return }
        if let raw = try? await transport.request(CommandID.firmware),
           case .firmware(let triples) = ProtocolDecoder.decode(Packet(command: 0x8105, sequence: 0, payload: raw)) {
            let v2 = triples.filter { $0.type == 2 }.map { $0.version }
            if !v2.isEmpty {
                firmwareVersion = v2.joined(separator: ".")
            }
        }
    }

    // MARK: - Helpers & State Application

    private func setFeatureSwitch(_ id: UInt8, enabled: Bool, applyLocal: @escaping (Bool) -> Void) {
        applyLocal(enabled)
        guard !isPreviewMode else { return }
        guard transport.isOpen else {
            applyLocal(!enabled)
            showBanner("Not connected to earbuds")
            return
        }
        Task {
            do {
                _ = try await transport.request(CommandID.featureWrite, payload: CommandPayload.setFeature(id, on: enabled))
                try? await Task.sleep(for: .milliseconds(100))
                await readFeatures([id])
            } catch {
                applyLocal(!enabled)
                showBanner(error.localizedDescription)
            }
        }
    }

    private func handleUnsolicited(_ packet: Packet) {
        guard let decoded = ProtocolDecoder.decode(packet) else { return }
        switch decoded {
        case .battery(let cells):
            applyBattery(cells)
        case .wearing(let entries, _):
            applyWearing(entries)
            schedulePostWearRefresh()
        case .anc(let ancVal):
            applyANC(ancVal)
        case .featurePush(let map):
            applyFeaturePairs(map.map { ($0.key, $0.value) })
        case .eqCurrent(let id):
            selectedEQPresetID = id
            for i in customEQPresets.indices {
                customEQPresets[i].selected = (customEQPresets[i].id == id)
            }
        case .eqCustom(let list):
            customEQPresets = list
        case .bassBands(let bands):
            applyBassBands(bands)
        case .spatial(let val):
            spatialAudioEnabled = val != 0
        case .gameMode(let at1, _):
            if let at1 { gameModeEnabled = at1 != 0 }
        case .dualDevices(let list):
            dualDevices = list
        case .multiConnectChanged:
            Task { await readDualDevices() }
        case .fitTest(let left, let right):
            fitTimeoutTask?.cancel()
            fitTestStatus = .completed(
                left: left.flatMap { FitResultCode(rawValue: $0) },
                right: right.flatMap { FitResultCode(rawValue: $0) }
            )
        case .request(let req):
            handleDeviceRequest(req, packet: packet)
        default:
            break
        }
    }

    private func handleDeviceRequest(_ req: DeviceRequestKind, packet: Packet) {
        switch req {
        case .time:
            let sec = UInt32(max(0, Date().timeIntervalSince1970))
            let payload: [UInt8] = [
                0x00,
                UInt8(sec & 0xFF),
                UInt8((sec >> 8) & 0xFF),
                UInt8((sec >> 16) & 0xFF),
                UInt8((sec >> 24) & 0xFF),
            ]
            transport.sendReply(to: packet, payload: payload)
        case .appList:
            transport.sendReply(to: packet, payload: [0x00, 0x01, 0x00])
        case .capabilities:
            transport.sendReply(to: packet, payload: [0x00, 0x00, 0x00])
        case .spatialMode:
            transport.sendReply(to: packet, payload: [0x01])
        case .linkedDevices:
            transport.sendReply(to: packet, payload: [0x00, 0xF2])
        case .diagnosticJSON:
            let ackStr = "{\"cmd\":\(packet.command)}"
            transport.sendReply(to: packet, payload: [0x00, 0xF4] + Array(ackStr.utf8))
        case .findPhone, .unknown:
            break
        }
    }

    public func applyWearing(_ entries: [WearEntry]) {
        wearEntries = entries
    }

    private func schedulePostWearRefresh() {
        wearRefreshTask?.cancel()
        wearRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            await self.refreshBatteryIfConnected()
        }
    }

    public func applyBattery(_ cells: [BatteryCell]) {
        var leftSeen = false
        var rightSeen = false
        var caseSeen = false

        for cell in cells {
            switch cell.part {
            case 1:
                leftSeen = true
                leftBattery = cell.level > 0 ? Int(cell.level) : nil
                leftCharging = cell.level > 0 ? cell.charging : false
            case 2:
                rightSeen = true
                rightBattery = cell.level > 0 ? Int(cell.level) : nil
                rightCharging = cell.level > 0 ? cell.charging : false
            case 3:
                caseSeen = true
                caseBattery = cell.level > 0 ? Int(cell.level) : nil
                caseCharging = cell.level > 0 ? cell.charging : false
            default:
                break
            }
        }

        if !leftSeen {
            leftBattery = nil
            leftCharging = false
        }
        if !rightSeen {
            rightBattery = nil
            rightCharging = false
        }
        if !caseSeen {
            caseBattery = nil
            caseCharging = false
        }
    }

    private func applyANC(_ val: ANCPacketValue) {
        switch val {
        case .mode(let mask):
            let decoded = profile.decodeANC(mask: mask)
            noiseMode = decoded.mode
            if let depth = decoded.depth { ancDepth = depth }
        case .holdCycle(_, let mask):
            holdCycleMask = mask
        case .smartLevel:
            break
        }
    }

    private func applyFeaturePairs(_ pairs: [(id: UInt8, value: UInt8)]) {
        for (id, value) in pairs {
            let on = value != 0
            switch id {
            case FeatureSwitchID.gameMode, FeatureSwitchID.gameModeMain:
                gameModeEnabled = on
            case FeatureSwitchID.dualConnection:
                dualDeviceEnabled = on
            case FeatureSwitchID.spatialAudio:
                spatialAudioEnabled = on
            case FeatureSwitchID.dynamicAudio:
                dynamicAudioEnabled = on
            case FeatureSwitchID.windNoise:
                windNoiseReduction = on
            default:
                break
            }
        }
    }

    private func applyBassBands(_ bands: [(band: UInt8, level: Int8)]) {
        for (band, level) in bands where (1...3).contains(band) {
            bassBandLevels[Int(band) - 1] = level
        }
    }

    private func shortDeviceName(_ name: String) -> String {
        for sep in ["'s ", "’s "] {
            if let idx = name.range(of: sep) {
                return String(name[idx.upperBound...])
            }
        }
        return name
    }

    private func showBanner(_ message: String) {
        bannerTask?.cancel()
        statusBanner = message
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.statusBanner = nil
        }
    }
}
