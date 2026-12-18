import AppKit
import Combine
import SwiftUI
import MacLinkKit

struct PopoverRootView: View {
    @ObservedObject var controller: BudsController
    @ObservedObject var audioEngine: AmbientAudioEngine
    var onLayoutSizeChange: ((CGSize) -> Void)?

    var body: some View {
        Group {
            switch controller.activeScreen {
            case .main:
                MainControlView(controller: controller)
            case .eq:
                EQModeView(controller: controller)
            case .spatial:
                SpatialAudioView(controller: controller, audioEngine: audioEngine)
            case .dualDevice:
                DualDeviceView(controller: controller)
            case .mindFlow:
                MindFlowView(controller: controller, audioEngine: audioEngine)
            case .fitTest:
                FitTestView(controller: controller)
            case .gestures:
                GesturesView(controller: controller)
            }
        }
        .padding(16)
        .frame(width: 392)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { onLayoutSizeChange?(proxy.size) }
                    .onChange(of: proxy.size) { _, newSize in
                        onLayoutSizeChange?(newSize)
                    }
            }
        )
    }
}

final class FloatingDropdownPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@main
@MainActor
final class MacLinkAppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var panel: FloatingDropdownPanel!
    private var hostingView: NSHostingView<PopoverRootView>!
    private var cancellables = Set<AnyCancellable>()
    private var globalClickMonitor: Any?
    private var localEventMonitor: Any?
    private var lastAutoDismissTime: TimeInterval = 0

    private let controller = BudsController()
    private let audioEngine = AmbientAudioEngine()
    private let panelWidth: CGFloat = 392

    static func main() {
        let app = NSApplication.shared
        let delegate = MacLinkAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseUp])
        }

        let rootView = PopoverRootView(controller: controller, audioEngine: audioEngine) { [weak self] size in
            self?.resizePanelIfVisible(contentHeight: size.height)
        }
        hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor

        let initialSize = hostingView.fittingSize
        panel = FloatingDropdownPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: max(200, initialSize.height)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovable = false
        panel.hidesOnDeactivate = false

        let container = makeGlassContainer(wrapping: hostingView)
        panel.contentView = container

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppResignActive),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )

        bindMenuBarBadge()
        controller.start()
    }

    private func makeGlassContainer(wrapping content: NSView) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 20
            glass.contentView = content
            return glass
        } else {
            let vfx = NSVisualEffectView()
            vfx.material = .popover
            vfx.blendingMode = .behindWindow
            vfx.state = .active
            vfx.wantsLayer = true
            vfx.layer?.cornerRadius = 20
            vfx.layer?.masksToBounds = true
            content.translatesAutoresizingMaskIntoConstraints = false
            vfx.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: vfx.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: vfx.trailingAnchor),
                content.topAnchor.constraint(equalTo: vfx.topAnchor),
                content.bottomAnchor.constraint(equalTo: vfx.bottomAnchor),
            ])
            return vfx
        }
    }

    private func bindMenuBarBadge() {
        controller.objectWillChange
            .debounce(for: .milliseconds(20), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshStatusBarButton()
            }
            .store(in: &cancellables)
        refreshStatusBarButton()
    }

    private func refreshStatusBarButton() {
        guard let button = statusItem.button else { return }
        let symbolName = controller.connectionStatus == .connected || controller.connectionStatus == .preview
            ? "earbuds"
            : "earbuds.case"
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "MacLink")
        img?.isTemplate = true
        button.image = img

        let pct = controller.menuBarBatteryLabel
        button.title = pct.isEmpty ? "" : " \(pct)"
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePanel()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu()
        } else {
            togglePanel()
        }
    }

    private func togglePanel() {
        if panel.isVisible {
            closePanel()
        } else if Date.timeIntervalSinceReferenceDate - lastAutoDismissTime > 0.15 {
            openPanel()
        }
    }

    private func openPanel() {
        guard let button = statusItem.button else { return }
        controller.activeScreen = .main
        controller.isExpanded = false
        controller.refreshLiveStatus()
        hostingView.layoutSubtreeIfNeeded()
        let targetHeight = max(180, hostingView.fittingSize.height)
        positionPanel(below: button, height: targetHeight)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        installDismissMonitors()
    }

    private func closePanel(autoDismissed: Bool = false) {
        if autoDismissed {
            lastAutoDismissTime = Date.timeIntervalSinceReferenceDate
        }
        removeDismissMonitors()
        panel.orderOut(nil)
        controller.activeScreen = .main
        controller.isExpanded = false
    }

    private func isMouseInsideStatusButton(_ screenPoint: NSPoint) -> Bool {
        guard let button = statusItem.button, let buttonWindow = button.window else { return false }
        let rectInWin = button.convert(button.bounds, to: nil)
        let rectOnScreen = buttonWindow.convertToScreen(rectInWin)
        return rectOnScreen.contains(screenPoint)
    }

    private func positionPanel(below button: NSStatusBarButton, height: CGFloat) {
        guard let buttonWindow = button.window else { return }
        let buttonRectInWin = button.convert(button.bounds, to: nil)
        let buttonRectOnScreen = buttonWindow.convertToScreen(buttonRectInWin)
        let screenFrame = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let idealX = buttonRectOnScreen.midX - (panelWidth / 2)
        let clampedX = min(
            max(screenFrame.minX + 8, idealX),
            screenFrame.maxX - panelWidth - 8
        )
        let y = buttonRectOnScreen.minY - 6 - height
        panel.setFrame(NSRect(x: clampedX, y: y, width: panelWidth, height: height), display: true)
    }

    private func resizePanelIfVisible(contentHeight: CGFloat) {
        guard panel.isVisible, contentHeight > 40 else { return }
        let current = panel.frame
        guard abs(current.height - contentHeight) > 0.5 else { return }
        let newY = current.maxY - contentHeight
        let targetFrame = NSRect(x: current.origin.x, y: newY, width: panelWidth, height: contentHeight)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(targetFrame, display: true)
        }
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            let point = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.isMouseInsideStatusButton(point) {
                    self.closePanel(autoDismissed: true)
                }
            }
        }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            if event.type == .keyDown && event.keyCode == 53 { // Escape
                self.closePanel()
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if event.window == self.statusItem.button?.window || self.isMouseInsideStatusButton(NSEvent.mouseLocation) {
                    return event
                }
                if event.window != self.panel {
                    self.closePanel(autoDismissed: true)
                }
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    @objc private func handleAppResignActive() {
        if panel.isVisible {
            closePanel(autoDismissed: true)
        }
    }

    private func showContextMenu() {
        if panel.isVisible {
            closePanel()
        }
        let menu = NSMenu()
        let statusLine = NSMenuItem(
            title: "\(controller.deviceName) — \(controller.connectionStatus.label)",
            action: nil,
            keyEquivalent: ""
        )
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

        let reconnectItem = NSMenuItem(title: "Reconnect Earbuds", action: #selector(menuReconnect), keyEquivalent: "r")
        reconnectItem.target = self
        menu.addItem(reconnectItem)

        let previewItem = NSMenuItem(title: "Preview UI Mode", action: #selector(menuTogglePreview), keyEquivalent: "p")
        previewItem.target = self
        previewItem.state = controller.isPreviewMode ? .on : .off
        menu.addItem(previewItem)

        let findItem = NSMenuItem(
            title: controller.isRingingBuds ? "Stop Ringing Earbuds" : "Find My Earbuds",
            action: #selector(menuFindBuds),
            keyEquivalent: ""
        )
        findItem.target = self
        menu.addItem(findItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit MacLink", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuReconnect() {
        controller.exitPreviewAndReconnect()
    }

    @objc private func menuTogglePreview() {
        if controller.isPreviewMode {
            controller.exitPreviewAndReconnect()
        } else {
            controller.enterPreviewMode()
        }
    }

    @objc private func menuFindBuds() {
        controller.toggleFindEarbuds()
    }

    @objc private func menuQuit() {
        audioEngine.stop()
        NSApp.terminate(nil)
    }
}
