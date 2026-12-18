import AppKit
import Combine
import SwiftUI
import MacLinkKit

struct PopoverRootView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var controller: BudsController
    @ObservedObject var audioEngine: AmbientAudioEngine

    var body: some View {
        ZStack {
            VisualEffectBackdrop()
            MacLinkTheme.surfaceOverlay(scheme)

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
        }
        .frame(width: 392)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct VisualEffectBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

@main
@MainActor
final class MacLinkAppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var hostingController: NSHostingController<PopoverRootView>!
    private var cancellables = Set<AnyCancellable>()

    private let controller = BudsController()
    private let audioEngine = AmbientAudioEngine()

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
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        let rootView = PopoverRootView(controller: controller, audioEngine: audioEngine)
        hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = [.preferredContentSize]

        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = hostingController

        bindMenuBarBadge()
        controller.start()
    }

    private func bindMenuBarBadge() {
        Publishers.CombineLatest3(
            controller.$connectionStatus,
            controller.$leftBattery,
            controller.$rightBattery
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _ in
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
            togglePopover()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showContextMenu() {
        if popover.isShown {
            popover.performClose(nil)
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
