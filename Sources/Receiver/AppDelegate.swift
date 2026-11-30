import AppKit

/// Receptor: app para el iMac (finales de 2015). Muestra a pantalla completa
/// la imagen que envía el Emisor del Mac mini.
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var videoView: VideoView!
    private var server: ReceiverServer!
    private var activity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()

        let screen = NSScreen.screens.first ?? NSScreen.main
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        window = NSWindow(contentRect: frame.insetBy(dx: frame.width * 0.15, dy: frame.height * 0.15),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false, screen: screen)
        window.title = "Monitor para Mac mini"
        window.backgroundColor = .black
        window.collectionBehavior = [.fullScreenPrimary]
        window.delegate = self
        window.isReleasedWhenClosed = false

        videoView = VideoView(frame: window.contentLayoutRect)
        window.contentView = videoView
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(videoView)
        NSApp.activate(ignoringOtherApps: true)

        // Que el iMac no apague la pantalla ni entre en reposo mientras hace de monitor.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled, .userInitiated, .latencyCritical],
            reason: "Haciendo de monitor para el Mac mini")

        server = ReceiverServer(displayLayer: videoView.displayLayer)
        server.onStateChange = { [weak self] state in self?.apply(state) }
        server.start()

        // Pantalla completa al arrancar.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.window.styleMask.contains(.fullScreen) else { return }
            self.window.toggleFullScreen(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func apply(_ state: ReceiverServer.State) {
        let name = server.serviceName
        let instructions = "En el Mac mini abre «Monitor Emisor»: se conectará solo a «\(name)».\n⌘F pantalla completa · ⌘Q salir"
        switch state {
        case .starting:
            videoView.showMessage("Iniciando…", detail: "")
        case .waiting(let addresses):
            let ips = addresses.isEmpty ? "Sin red: conecta un cable Ethernet o Thunderbolt, o el Wi-Fi."
                                        : "Dirección IP de este iMac:\n" + addresses.joined(separator: "\n")
            let info = ReceiverServer.localInfo(name: name)
            func yesNo(_ b: Bool?) -> String { b == true ? "sí" : "no" }
            let decode = "macOS \(info.osVersion ?? "?") · \(info.pixelWidth)×\(info.pixelHeight) · "
                + "decodificación por hardware: HEVC \(yesNo(info.supportsHEVC)), H.264 \(yesNo(info.supportsHardwareH264))"
            videoView.showMessage("Esperando al Mac mini", detail: ips + "\n\n" + instructions + "\n\n" + decode)
            NSCursor.unhide()
        case .connected(let peer):
            videoView.showMessage("Conectado", detail: "Recibiendo imagen de \(peer)…")
        case .streaming:
            videoView.showVideo()
            NSCursor.setHiddenUntilMouseMoves(true)
        case .failed(let message):
            videoView.showMessage("Problema de red", detail: message + "\n\nSe reintentará automáticamente.")
        }
    }

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Ocultar", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Salir", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "Visualización")
        viewMenu.addItem(withTitle: "Pantalla completa", action: #selector(NSWindow.toggleFullScreen(_:)),
                         keyEquivalent: "f")
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        NSApp.mainMenu = main
    }
}
