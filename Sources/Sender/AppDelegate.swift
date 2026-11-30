import AppKit
import Network
import ServiceManagement
import ScreenCaptureKit

/// Emisor: app de barra de menús para el Mac mini M4.
/// Busca Receptores en la red (Bonjour) y les transmite la pantalla.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var browser: NWBrowser?
    private var receivers: [NWBrowser.Result] = []
    private var session: SenderSession?
    private var statusText = "Buscando el iMac…"
    private var activity: NSObjectProtocol?
    private var retryWorkItem: DispatchWorkItem?
    /// Destino de la última conexión, para reconectar si se corta.
    private var lastEndpoint: NWEndpoint?
    private var userDisconnected = false

    private let defaults = UserDefaults.standard
    private var mode: DisplayMode {
        get { DisplayMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .extended }
        set { defaults.set(newValue.rawValue, forKey: "mode") }
    }
    private var quality: Quality {
        get { Quality(rawValue: defaults.string(forKey: "quality") ?? "") ?? .high }
        set { defaults.set(newValue.rawValue, forKey: "quality") }
    }
    private var forceH264: Bool {
        get { defaults.bool(forKey: "forceH264") }
        set { defaults.set(newValue, forKey: "forceH264") }
    }
    private var reducedResolution: Bool {
        get { defaults.bool(forKey: "reducedResolution") }
        set { defaults.set(newValue, forKey: "reducedResolution") }
    }
    private var autoConnect: Bool {
        get { defaults.object(forKey: "autoConnect") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoConnect") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "display", accessibilityDescription: "Monitor iMac")
            button.imagePosition = .imageLeading
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        // Evita App Nap y que el sistema ralentice la transmisión.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical, .idleSystemSleepDisabled],
            reason: "Transmitiendo la pantalla al iMac")

        requestScreenCapturePermission()
        startBrowsing()
        updateIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        session?.stop()
    }

    /// Fuerza la petición de permiso de Grabación de pantalla al arrancar.
    private func requestScreenCapturePermission() {
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }

    // MARK: - Bonjour

    private func startBrowsing() {
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: MonitorProtocol.serviceType, domain: nil), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.receivers = results.sorted { self.name(of: $0.endpoint) < self.name(of: $1.endpoint) }
                self.autoConnectIfPossible()
            }
        }
        browser.stateUpdateHandler = { state in
            if case .failed(let error) = state { NSLog("NWBrowser falló: \(error)") }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func name(of endpoint: NWEndpoint) -> String {
        if case .service(let name, _, _, _) = endpoint { return name }
        return "\(endpoint)"
    }

    private func autoConnectIfPossible() {
        guard autoConnect, session == nil, !userDisconnected else { return }
        let preferred = defaults.string(forKey: "lastReceiver")
        if let match = receivers.first(where: { name(of: $0.endpoint) == preferred }) ?? receivers.first {
            connect(to: match.endpoint)
        }
    }

    // MARK: - Conexión

    private func connect(to endpoint: NWEndpoint) {
        retryWorkItem?.cancel()
        session?.stop()
        userDisconnected = false
        lastEndpoint = endpoint
        if case .service(let name, _, _, _) = endpoint {
            defaults.set(name, forKey: "lastReceiver")
        }

        let session = SenderSession(endpoint: endpoint, mode: mode, quality: quality, forceH264: forceH264,
                                    reducedResolution: reducedResolution)
        session.onStateChange = { [weak self, weak session] state in
            guard let self, let session, self.session === session else { return }
            switch state {
            case .connecting:
                self.statusText = "Conectando con \(self.name(of: endpoint))…"
            case .streaming(let info, let config):
                let modeText = self.mode == .extended ? "pantalla extendida" : "duplicado"
                self.statusText = "Transmitiendo a \(info.name) · \(config.width)×\(config.height) \(config.codec.rawValue.uppercased()) · \(modeText)"
            case .ended(let reason):
                self.session = nil
                self.statusText = reason ?? "Desconectado"
                self.scheduleReconnect()
            }
            self.updateIcon()
        }
        self.session = session
        session.start()
        updateIcon()
    }

    /// Reintenta cada 3 s mientras el usuario no haya desconectado a mano.
    private func scheduleReconnect() {
        guard autoConnect, !userDisconnected else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.session == nil, !self.userDisconnected else { return }
            if let endpoint = self.lastEndpoint {
                self.connect(to: endpoint)
            } else {
                self.autoConnectIfPossible()
            }
        }
        retryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
    }

    private func disconnect() {
        userDisconnected = true
        retryWorkItem?.cancel()
        session?.stop()
        session = nil
        statusText = "Desconectado"
        updateIcon()
    }

    /// Reinicia la sesión actual para aplicar un cambio de modo o calidad.
    private func restartIfConnected() {
        guard session != nil, let endpoint = lastEndpoint else { return }
        connect(to: endpoint)
    }

    private func updateIcon() {
        let symbol = session == nil ? "display" : "display.and.arrow.down"
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Monitor iMac")
    }

    // MARK: - Menú

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let status = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        let header = NSMenuItem(title: receivers.isEmpty ? "No se encuentra ningún iMac con el Receptor abierto"
                                                         : "iMac disponibles:", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for r in receivers {
            let item = NSMenuItem(title: "   " + name(of: r.endpoint), action: #selector(connectToReceiver(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = r.endpoint
            if session != nil, let last = lastEndpoint, last == r.endpoint { item.state = .on }
            menu.addItem(item)
        }
        menu.addItem(withTitle: "Conectar por dirección IP…", action: #selector(connectByIP), keyEquivalent: "")
            .target = self
        if session != nil {
            menu.addItem(withTitle: "Desconectar", action: #selector(disconnectAction), keyEquivalent: "d")
                .target = self
        }
        menu.addItem(.separator())

        let modeHeader = NSMenuItem(title: "Modo", action: nil, keyEquivalent: "")
        modeHeader.isEnabled = false
        menu.addItem(modeHeader)
        for (m, title) in [(DisplayMode.extended, "Pantalla extendida (el iMac es otro monitor)"),
                           (DisplayMode.mirror, "Duplicar la pantalla principal")] {
            let item = NSMenuItem(title: "   " + title, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = m.rawValue
            item.state = mode == m ? .on : .off
            menu.addItem(item)
        }

        let qualityItem = NSMenuItem(title: "Calidad", action: nil, keyEquivalent: "")
        let qualityMenu = NSMenu()
        for q in Quality.allCases {
            let item = NSMenuItem(title: q.title, action: #selector(selectQuality(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = q.rawValue
            item.state = quality == q ? .on : .off
            qualityMenu.addItem(item)
        }
        qualityMenu.addItem(.separator())
        let h264 = NSMenuItem(title: "Usar siempre H.264 (más compatible)", action: #selector(toggleH264),
                              keyEquivalent: "")
        h264.target = self
        h264.state = forceH264 ? .on : .off
        qualityMenu.addItem(h264)
        let reduced = NSMenuItem(title: "Resolución reducida (menos carga para el iMac)",
                                 action: #selector(toggleReducedResolution), keyEquivalent: "")
        reduced.target = self
        reduced.state = reducedResolution ? .on : .off
        qualityMenu.addItem(reduced)
        qualityItem.submenu = qualityMenu
        menu.addItem(qualityItem)

        let auto = NSMenuItem(title: "Conectar automáticamente", action: #selector(toggleAutoConnect),
                              keyEquivalent: "")
        auto.target = self
        auto.state = autoConnect ? .on : .off
        menu.addItem(auto)

        let login = NSMenuItem(title: "Abrir al iniciar sesión", action: #selector(toggleLoginItem),
                               keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(withTitle: "Ajustes de Pantallas…", action: #selector(openDisplaySettings), keyEquivalent: "")
            .target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Salir", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func connectToReceiver(_ sender: NSMenuItem) {
        guard let endpoint = sender.representedObject as? NWEndpoint else { return }
        connect(to: endpoint)
    }

    @objc private func connectByIP() {
        let alert = NSAlert()
        alert.messageText = "Conectar con el iMac"
        alert.informativeText = "Escribe la dirección IP que muestra el Receptor en la pantalla del iMac."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "192.168.1.20"
        field.stringValue = defaults.string(forKey: "lastIP") ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Conectar")
        alert.addButton(withTitle: "Cancelar")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let host = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, let port = NWEndpoint.Port(rawValue: MonitorProtocol.port) else { return }
        defaults.set(host, forKey: "lastIP")
        connect(to: .hostPort(host: NWEndpoint.Host(host), port: port))
    }

    @objc private func disconnectAction() { disconnect() }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let m = DisplayMode(rawValue: raw) else { return }
        mode = m
        restartIfConnected()
    }

    @objc private func selectQuality(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let q = Quality(rawValue: raw) else { return }
        quality = q
        restartIfConnected()
    }

    @objc private func toggleH264() {
        forceH264.toggle()
        restartIfConnected()
    }

    @objc private func toggleReducedResolution() {
        reducedResolution.toggle()
        restartIfConnected()
    }

    @objc private func toggleAutoConnect() {
        autoConnect.toggle()
        if autoConnect {
            userDisconnected = false
            autoConnectIfPossible()
        }
    }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func openDisplaySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
