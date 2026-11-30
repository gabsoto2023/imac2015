import Foundation
import Network
import CoreGraphics
import CoreVideo

enum DisplayMode: String {
    /// Crea una pantalla virtual: el iMac es un segundo monitor (o el único) del Mac mini.
    case extended
    /// Muestra en el iMac lo mismo que la pantalla principal del Mac mini.
    case mirror
}

enum Quality: String, CaseIterable {
    case low, medium, high, max

    var title: String {
        switch self {
        case .low: return "Baja (Wi-Fi)"
        case .medium: return "Media"
        case .high: return "Alta (cable Ethernet)"
        case .max: return "Máxima (Thunderbolt)"
        }
    }

    /// Mb/s para un panel 5K; se ajusta proporcionalmente al número de píxeles.
    var megabitsFor5K: Double {
        switch self {
        case .low: return 15
        case .medium: return 35
        case .high: return 70
        case .max: return 150
        }
    }
}

/// Una sesión de transmisión hacia un Receptor: conexión, pantalla virtual, captura y codificación.
/// Se usa desde el hilo principal salvo donde se indica.
final class SenderSession {
    enum State {
        case connecting
        case streaming(ReceiverInfo, StreamConfig)
        case ended(String?)
    }

    var onStateChange: ((State) -> Void)?

    private let channel: MessageChannel
    private let mode: DisplayMode
    private let quality: Quality
    private let forceH264: Bool
    private let reducedResolution: Bool
    private let fps = 60

    private var virtualDisplay: VirtualDisplay?
    private var capturer: ScreenCapturer?
    private var encoder: VideoEncoder?
    private var ended = false

    // Estado compartido entre hilos (captura, VideoToolbox, red), protegido por `lock`.
    private let lock = NSLock()
    private var lastPixelBuffer: CVPixelBuffer?
    private var forceKeyframe = true
    private var waitingForKeyframe = true
    private var framesInFlight = 0
    private let maxFramesInFlight = 3

    private let netQueue = DispatchQueue(label: "imacmonitor.sender.net", qos: .userInteractive)

    init(endpoint: NWEndpoint, mode: DisplayMode, quality: Quality, forceH264: Bool, reducedResolution: Bool) {
        self.mode = mode
        self.quality = quality
        self.forceH264 = forceH264
        self.reducedResolution = reducedResolution
        let connection = NWConnection(to: endpoint, using: MessageChannel.tcpParameters())
        channel = MessageChannel(connection: connection, queue: netQueue)
    }

    var peerDescription: String { channel.remoteDescription }

    func start() {
        onStateChange?(.connecting)
        channel.onEvent = { [weak self] event in
            DispatchQueue.main.async { self?.handle(event) }
        }
        channel.start()
    }

    func stop() {
        end(nil)
    }

    // MARK: - Eventos de red (hilo principal)

    private func handle(_ event: MessageChannel.Event) {
        guard !ended else { return }
        switch event {
        case .ready:
            break   // se espera el «hello» del Receptor
        case .message(let type, let data):
            switch type {
            case .hello:
                guard let info = try? JSONDecoder().decode(ReceiverInfo.self, from: data) else {
                    end("Respuesta no válida del Receptor.")
                    return
                }
                guard info.protocolVersion == MonitorProtocol.version else {
                    end("Versiones distintas de Emisor y Receptor: instala la misma versión en ambos Mac.")
                    return
                }
                begin(with: info)
            case .requestKeyframe:
                requestKeyframe()
            default:
                break
            }
        case .closed(let error):
            end(error.map { "Conexión cerrada: \($0.localizedDescription)" } ?? "El Receptor cerró la conexión.")
        }
    }

    private func begin(with info: ReceiverInfo) {
        let codec: VideoCodec = info.supportsHEVC && !forceH264 ? .hevc : .h264

        // Resolución del vídeo = píxeles del iMac. Con H.264 (nivel 5.2) el máximo práctico
        // a 60 fps es 3840×2160: si el panel es mayor se reduce manteniendo la proporción.
        var w = info.pixelWidth, h = info.pixelHeight
        var maxWidth = codec == .h264 ? 3840 : 8192
        // Sin decodificación por hardware (p. ej. macOS con OCLP sin aceleración de vídeo),
        // o si el usuario lo pide, se envía como mucho 2560 px de ancho: la CPU del iMac sí puede.
        let noHardwareDecode = !info.supportsHEVC && info.supportsHardwareH264 == false
        if reducedResolution || noHardwareDecode {
            maxWidth = min(maxWidth, 2560)
        }
        if w > maxWidth {
            h = h * maxWidth / w
            w = maxWidth
        }
        w &= ~1; h &= ~1   // 4:2:0 exige dimensiones pares

        let pixelRatio = Double(w * h) / Double(5120 * 2880)
        let bitrate = Int(max(5, quality.megabitsFor5K * max(pixelRatio, 0.3)) * 1_000_000)

        let config = StreamConfig(protocolVersion: MonitorProtocol.version, codec: codec,
                                  width: w, height: h, fps: fps,
                                  senderName: Host.current().localizedName ?? "Mac mini")

        // Pantalla a capturar.
        let displayID: CGDirectDisplayID
        switch mode {
        case .extended:
            guard let vd = VirtualDisplay(name: "iMac (\(info.name))",
                                          pixelWidth: info.pixelWidth, pixelHeight: info.pixelHeight,
                                          pointWidth: info.pointWidth, pointHeight: info.pointHeight,
                                          refreshRate: info.refreshRate > 0 ? info.refreshRate : 60) else {
                end("No se pudo crear la pantalla virtual. Prueba el modo «Duplicar pantalla».")
                return
            }
            virtualDisplay = vd
            displayID = vd.displayID
        case .mirror:
            displayID = CGMainDisplayID()
        }

        guard let encoder = VideoEncoder(codec: codec, width: w, height: h, fps: fps, bitrate: bitrate) else {
            end("No se pudo iniciar el codificador de vídeo \(codec.rawValue.uppercased()).")
            return
        }
        encoder.onEncoded = { [weak self] frame in self?.send(frame) }
        lock.lock()
        self.encoder = encoder
        lock.unlock()

        let capturer = ScreenCapturer()
        capturer.onFrame = { [weak self] pb in self?.captured(pb) }
        capturer.onStop = { [weak self] error in
            DispatchQueue.main.async { self?.end("La captura se detuvo: \(error.localizedDescription)") }
        }
        self.capturer = capturer

        channel.send(.streamConfig, json: config)

        let fps = self.fps
        Task { @MainActor [weak self] in
            do {
                try await capturer.start(displayID: displayID, width: w, height: h,
                                         fps: fps, showsCursor: true)
                // La sesión pudo terminar mientras arrancaba la captura.
                guard let self, !self.ended else { await capturer.stop(); return }
                self.onStateChange?(.streaming(info, config))
                // Si la pantalla está quieta no llegan fotogramas: se envía uno al cabo de un momento.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.requestKeyframe() }
            } catch {
                self?.end(error.localizedDescription)
            }
        }
    }

    // MARK: - Captura → codificación (cola de captura)

    private func captured(_ pixelBuffer: CVPixelBuffer) {
        lock.lock()
        lastPixelBuffer = pixelBuffer
        let force = forceKeyframe
        forceKeyframe = false
        let encoder = self.encoder
        lock.unlock()
        encoder?.encode(pixelBuffer, forceKeyframe: force)
    }

    /// Pide un fotograma clave; si la pantalla no cambia, recodifica el último fotograma.
    private func requestKeyframe() {
        lock.lock()
        let last = lastPixelBuffer
        forceKeyframe = last == nil
        let encoder = self.encoder
        lock.unlock()
        if let last { encoder?.encode(last, forceKeyframe: true) }
    }

    // MARK: - Codificación → red (hilo de VideoToolbox)

    private func send(_ frame: VideoEncoder.EncodedFrame) {
        lock.lock()
        if frame.isKeyframe {
            waitingForKeyframe = false
        } else if waitingForKeyframe {
            lock.unlock()
            return
        }
        // Control de congestión: si la red no da abasto se descartan fotogramas
        // y se pide uno clave para recuperar la imagen sin artefactos.
        if framesInFlight >= maxFramesInFlight && !frame.isKeyframe {
            waitingForKeyframe = true
            forceKeyframe = true
            lock.unlock()
            return
        }
        framesInFlight += 1
        lock.unlock()

        if let params = frame.parameterSets {
            channel.send(.parameterSets, params.encode())
        }
        let msg = FrameMessage(isKeyframe: frame.isKeyframe, ptsMicros: frame.ptsMicros, payload: frame.data)
        channel.send(.frame, msg.encode()) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.framesInFlight -= 1
            self.lock.unlock()
        }
    }

    // MARK: - Fin

    private func end(_ reason: String?) {
        guard !ended else { return }
        ended = true
        channel.close()
        let capturer = self.capturer
        self.capturer = nil
        lock.lock()
        let encoder = self.encoder
        self.encoder = nil
        lastPixelBuffer = nil
        lock.unlock()
        Task {
            await capturer?.stop()
            encoder?.invalidate()
        }
        virtualDisplay = nil
        onStateChange?(.ended(reason))
    }
}
