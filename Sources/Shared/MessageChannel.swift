import Foundation
import Network

/// Envía y recibe mensajes enmarcados (cabecera de 5 bytes) sobre una `NWConnection` TCP.
/// Todas las devoluciones de llamada se ejecutan en `queue`.
final class MessageChannel {
    enum Event {
        case ready
        case message(MessageType, Data)
        case closed(Error?)
    }

    let connection: NWConnection
    let queue: DispatchQueue
    var onEvent: ((Event) -> Void)?

    private var closed = false

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    /// Parámetros TCP de baja latencia (sin Nagle) para ambos extremos.
    static func tcpParameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        let params = NWParameters(tls: nil, tcp: tcp)
        params.serviceClass = .interactiveVideo
        params.includePeerToPeer = true
        return params
    }

    var remoteDescription: String {
        switch connection.endpoint {
        case .hostPort(let host, let port): return "\(host):\(port)"
        case .service(let name, _, _, _): return name
        default: return "\(connection.endpoint)"
        }
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onEvent?(.ready)
                self.receiveHeader()
            case .failed(let error):
                self.finish(error)
            case .waiting(let error):
                // Sin ruta hacia el destino (p. ej. IP incorrecta): se informa como error.
                self.finish(error)
            case .cancelled:
                self.finish(nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func close() {
        guard !closed else { return }
        connection.cancel()
    }

    /// Envía un mensaje. `completion` se llama (en la cola de red) cuando TCP lo ha aceptado.
    func send(_ type: MessageType, _ payload: Data = Data(), completion: (() -> Void)? = nil) {
        var w = ByteWriter()
        w.u8(type.rawValue)
        w.u32(UInt32(payload.count))
        w.bytes(payload)
        connection.send(content: w.data, completion: .contentProcessed { [weak self] error in
            completion?()
            if let error { self?.finish(error) }
        })
    }

    func send<T: Encodable>(_ type: MessageType, json value: T) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        send(type, data)
    }

    // MARK: - Recepción

    private func receiveHeader() {
        connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error { self.finish(error); return }
            guard let data, data.count == 5 else {
                if isComplete { self.finish(nil) } else { self.receiveHeader() }
                return
            }
            var r = ByteReader(data)
            let rawType = r.u8() ?? 0
            let length = Int(r.u32() ?? 0)
            guard length <= MonitorProtocol.maxMessageSize else {
                self.finish(NSError(domain: "MessageChannel", code: 1,
                                    userInfo: [NSLocalizedDescriptionKey: "Mensaje demasiado grande"]))
                return
            }
            if length == 0 {
                self.deliver(rawType, Data())
                self.receiveHeader()
            } else {
                self.receiveBody(rawType, length)
            }
        }
    }

    private func receiveBody(_ rawType: UInt8, _ length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error { self.finish(error); return }
            guard let data, data.count == length else {
                self.finish(isComplete ? nil : NSError(domain: "MessageChannel", code: 2,
                                                       userInfo: [NSLocalizedDescriptionKey: "Mensaje incompleto"]))
                return
            }
            self.deliver(rawType, data)
            self.receiveHeader()
        }
    }

    private func deliver(_ rawType: UInt8, _ data: Data) {
        guard !closed else { return }
        // Los tipos desconocidos se ignoran (compatibilidad hacia delante).
        if let type = MessageType(rawValue: rawType) {
            onEvent?(.message(type, data))
        }
    }

    private func finish(_ error: Error?) {
        guard !closed else { return }
        closed = true
        connection.cancel()
        onEvent?(.closed(error))
        onEvent = nil
    }
}
