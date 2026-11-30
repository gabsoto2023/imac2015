import Foundation

// Protocolo de red compartido por el Emisor (Mac mini M4) y el Receptor (iMac 2015).
//
// Cada mensaje viaja por TCP con una cabecera de 5 bytes:
//   [tipo: UInt8][longitud del contenido: UInt32 big-endian][contenido]

enum MonitorProtocol {
    /// Servicio Bonjour que anuncia el Receptor en la red local.
    static let serviceType = "_imacmonitor._tcp"
    /// Puerto TCP fijo del Receptor (útil para conectar por IP a mano).
    static let port: UInt16 = 52100
    /// Versión del protocolo; ambos lados deben coincidir.
    static let version = 1
    /// Tamaño máximo aceptado para un mensaje (protección ante datos corruptos).
    static let maxMessageSize = 64 * 1024 * 1024
}

enum MessageType: UInt8 {
    /// Receptor → Emisor. JSON `ReceiverInfo` con la resolución y capacidades del iMac.
    case hello = 1
    /// Emisor → Receptor. JSON `StreamConfig` con el formato del vídeo que se enviará.
    case streamConfig = 2
    /// Emisor → Receptor. Conjuntos de parámetros del códec (SPS/PPS o VPS/SPS/PPS).
    case parameterSets = 3
    /// Emisor → Receptor. Un fotograma comprimido (formato AVCC/HVCC).
    case frame = 4
    /// Receptor → Emisor. Pide un fotograma clave (p. ej. tras un error de decodificación).
    case requestKeyframe = 5
}

enum VideoCodec: String, Codable {
    case h264
    case hevc
}

struct ReceiverInfo: Codable {
    var protocolVersion: Int
    var name: String
    /// Resolución física del panel en píxeles (p. ej. 5120×2880 en el iMac 27" 5K).
    var pixelWidth: Int
    var pixelHeight: Int
    /// Resolución en puntos (p. ej. 2560×1440 con escala Retina 2×).
    var pointWidth: Int
    var pointHeight: Int
    var refreshRate: Double
    /// Si el iMac decodifica HEVC por hardware (Skylake sí; Broadwell no).
    var supportsHEVC: Bool
    /// Si el iMac decodifica H.264 por hardware. Opcional para ser compatible con versiones
    /// anteriores; puede ser false en macOS instalados con OpenCore Legacy Patcher sin
    /// aceleración de vídeo, y entonces el Emisor reduce la resolución para no saturar la CPU.
    var supportsHardwareH264: Bool?
    /// Versión de macOS del iMac (solo informativa).
    var osVersion: String?
}

struct StreamConfig: Codable {
    var protocolVersion: Int
    var codec: VideoCodec
    var width: Int
    var height: Int
    var fps: Int
    var senderName: String
}

// MARK: - Serialización binaria

struct ByteWriter {
    private(set) var data = Data()

    mutating func u8(_ v: UInt8) { data.append(v) }

    mutating func u32(_ v: UInt32) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    mutating func i64(_ v: Int64) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    mutating func bytes(_ d: Data) { data.append(d) }
}

struct ByteReader {
    private let bytes: [UInt8]
    private(set) var offset = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    var remaining: Int { bytes.count - offset }

    mutating func u8() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func u32() -> UInt32? {
        guard remaining >= 4 else { return nil }
        var v: UInt32 = 0
        for i in 0..<4 { v = (v << 8) | UInt32(bytes[offset + i]) }
        offset += 4
        return v
    }

    mutating func i64() -> Int64? {
        guard remaining >= 8 else { return nil }
        var v: UInt64 = 0
        for i in 0..<8 { v = (v << 8) | UInt64(bytes[offset + i]) }
        offset += 8
        return Int64(bitPattern: v)
    }

    mutating func data(count: Int) -> Data? {
        guard count >= 0, remaining >= count else { return nil }
        defer { offset += count }
        return Data(bytes[offset..<(offset + count)])
    }

    mutating func rest() -> Data {
        defer { offset = bytes.count }
        return Data(bytes[offset...])
    }
}

// MARK: - Contenidos binarios

/// Conjuntos de parámetros del códec: codec(1) nalHeaderLength(1) count(1) { len(4) bytes }*
struct ParameterSetsMessage {
    var codec: VideoCodec
    var nalUnitHeaderLength: Int32
    var sets: [Data]

    func encode() -> Data {
        var w = ByteWriter()
        w.u8(codec == .hevc ? 1 : 0)
        w.u8(UInt8(clamping: nalUnitHeaderLength))
        w.u8(UInt8(clamping: sets.count))
        for s in sets {
            w.u32(UInt32(s.count))
            w.bytes(s)
        }
        return w.data
    }

    static func decode(_ data: Data) -> ParameterSetsMessage? {
        var r = ByteReader(data)
        guard let c = r.u8(), let nal = r.u8(), let count = r.u8() else { return nil }
        var sets: [Data] = []
        for _ in 0..<count {
            guard let len = r.u32(), let d = r.data(count: Int(len)) else { return nil }
            sets.append(d)
        }
        return ParameterSetsMessage(codec: c == 1 ? .hevc : .h264,
                                    nalUnitHeaderLength: Int32(nal),
                                    sets: sets)
    }
}

/// Fotograma comprimido: flags(1) ptsMicros(8) datosAVCC
struct FrameMessage {
    var isKeyframe: Bool
    var ptsMicros: Int64
    var payload: Data

    func encode() -> Data {
        var w = ByteWriter()
        w.u8(isKeyframe ? 1 : 0)
        w.i64(ptsMicros)
        w.bytes(payload)
        return w.data
    }

    static func decode(_ data: Data) -> FrameMessage? {
        var r = ByteReader(data)
        guard let flags = r.u8(), let pts = r.i64() else { return nil }
        return FrameMessage(isKeyframe: flags & 1 == 1, ptsMicros: pts, payload: r.rest())
    }
}
