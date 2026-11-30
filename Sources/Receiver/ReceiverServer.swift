import Foundation
import Network
import AVFoundation
import VideoToolbox
import AppKit

/// Escucha conexiones del Emisor, recibe el vídeo y lo entrega a la capa de visualización.
final class ReceiverServer {
    enum State {
        case starting
        case waiting(addresses: [String])
        case connected(peer: String)
        case streaming(StreamConfig)
        case failed(String)
    }

    var onStateChange: ((State) -> Void)?

    private let displayLayer: AVSampleBufferDisplayLayer
    private let queue = DispatchQueue(label: "imacmonitor.receiver", qos: .userInteractive)
    private var listener: NWListener?
    private var channel: MessageChannel?
    private let decoder = StreamDecoder()
    private var waitingForKeyframe = true
    private var lastKeyframeRequest = Date.distantPast
    private var streamConfig: StreamConfig?
    private var firstFrameShown = false
    private var restartWorkItem: DispatchWorkItem?

    init(displayLayer: AVSampleBufferDisplayLayer) {
        self.displayLayer = displayLayer
    }

    let serviceName: String = Host.current().localizedName ?? "iMac"

    /// Información de este iMac que se envía al Emisor al conectar.
    static func localInfo(name: String) -> ReceiverInfo {
        let screen = NSScreen.screens.first ?? NSScreen.main
        let scale = screen?.backingScaleFactor ?? 2
        let points = screen?.frame.size ?? CGSize(width: 2560, height: 1440)
        var refresh = CGDisplayCopyDisplayMode(CGMainDisplayID())?.refreshRate ?? 60
        if refresh <= 0 { refresh = 60 }
        return ReceiverInfo(protocolVersion: MonitorProtocol.version,
                            name: name,
                            pixelWidth: Int(points.width * scale),
                            pixelHeight: Int(points.height * scale),
                            pointWidth: Int(points.width),
                            pointHeight: Int(points.height),
                            refreshRate: refresh,
                            supportsHEVC: VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC),
                            supportsHardwareH264: VTIsHardwareDecodeSupported(kCMVideoCodecType_H264),
                            osVersion: ProcessInfo.processInfo.operatingSystemVersionString)
    }

    // MARK: - Escucha

    func start() {
        queue.async { self.startListener() }
    }

    private func startListener() {
        notify(.starting)
        guard let port = NWEndpoint.Port(rawValue: MonitorProtocol.port) else { return }
        let listener: NWListener
        do {
            listener = try NWListener(using: MessageChannel.tcpParameters(), on: port)
        } catch {
            notify(.failed("No se pudo abrir el puerto \(MonitorProtocol.port): \(error.localizedDescription)"))
            scheduleRestart()
            return
        }
        listener.service = NWListener.Service(name: serviceName, type: MonitorProtocol.serviceType)
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if self.channel == nil { self.notify(.waiting(addresses: NetworkInfo.ipv4Addresses())) }
            case .failed(let error):
                self.notify(.failed("Error de red: \(error.localizedDescription)"))
                self.listener?.cancel()
                self.listener = nil
                self.scheduleRestart()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    private func scheduleRestart() {
        restartWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.startListener() }
        restartWorkItem = item
        queue.asyncAfter(deadline: .now() + 3, execute: item)
    }

    private func accept(_ connection: NWConnection) {
        // Solo un Emisor a la vez: el más reciente sustituye al anterior.
        channel?.close()
        resetStream()

        let channel = MessageChannel(connection: connection, queue: queue)
        channel.onEvent = { [weak self, weak channel] event in
            guard let self, let channel, self.channel === channel else { return }
            self.handle(event, on: channel)
        }
        self.channel = channel
        channel.start()
    }

    // MARK: - Mensajes (cola de red)

    private func handle(_ event: MessageChannel.Event, on channel: MessageChannel) {
        switch event {
        case .ready:
            notify(.connected(peer: channel.remoteDescription))
            channel.send(.hello, json: Self.localInfo(name: serviceName))

        case .message(let type, let data):
            switch type {
            case .streamConfig:
                if let config = try? JSONDecoder().decode(StreamConfig.self, from: data) {
                    streamConfig = config
                }
            case .parameterSets:
                guard let msg = ParameterSetsMessage.decode(data) else { return }
                if decoder.update(with: msg) {
                    displayLayer.flush()
                    waitingForKeyframe = true
                }
            case .frame:
                guard let frame = FrameMessage.decode(data) else { return }
                display(frame)
            default:
                break
            }

        case .closed:
            self.channel = nil
            resetStream()
            notify(.waiting(addresses: NetworkInfo.ipv4Addresses()))
        }
    }

    private func display(_ frame: FrameMessage) {
        if waitingForKeyframe {
            guard frame.isKeyframe else { requestKeyframe(); return }
            waitingForKeyframe = false
        }

        if displayLayer.status == .failed {
            NSLog("Error de decodificación: \(String(describing: displayLayer.error)); se pide un fotograma clave")
            displayLayer.flush()
            waitingForKeyframe = true
            requestKeyframe()
            return
        }
        if #available(macOS 11.0, *), displayLayer.requiresFlushToResumeDecoding {
            displayLayer.flush()
            waitingForKeyframe = !frame.isKeyframe
            if waitingForKeyframe { requestKeyframe(); return }
        }

        guard let sample = decoder.sampleBuffer(for: frame) else { return }
        displayLayer.enqueue(sample)

        if !firstFrameShown {
            firstFrameShown = true
            if let config = streamConfig { notify(.streaming(config)) }
        }
    }

    /// Pide un fotograma clave, como mucho cada 0,5 s.
    private func requestKeyframe() {
        guard Date().timeIntervalSince(lastKeyframeRequest) > 0.5 else { return }
        lastKeyframeRequest = Date()
        channel?.send(.requestKeyframe)
    }

    private func resetStream() {
        decoder.reset()
        waitingForKeyframe = true
        firstFrameShown = false
        streamConfig = nil
        displayLayer.flush()
    }

    private func notify(_ state: State) {
        DispatchQueue.main.async { self.onStateChange?(state) }
    }
}

enum NetworkInfo {
    /// Direcciones IPv4 de las interfaces activas (Ethernet, Wi-Fi, puente Thunderbolt…).
    static func ipv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            let flags = Int32(p.pointee.ifa_flags)
            if let addr = p.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
               flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    let name = String(cString: p.pointee.ifa_name)
                    result.append("\(ip)  (\(name))")
                }
            }
            ptr = p.pointee.ifa_next
        }
        return result
    }
}
