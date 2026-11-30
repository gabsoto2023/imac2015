import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreVideo

enum CaptureError: LocalizedError {
    case displayNotFound
    case permissionDenied

    var errorDescription: String? {
        switch self {
        case .displayNotFound:
            return "No se encontró la pantalla que se quiere capturar."
        case .permissionDenied:
            return "Falta el permiso de Grabación de pantalla. Actívalo en Ajustes del Sistema ▸ Privacidad y seguridad ▸ Grabación de pantalla y audio del sistema, y vuelve a abrir el Emisor."
        }
    }
}

/// Captura una pantalla con ScreenCaptureKit y entrega cada fotograma nuevo como CVPixelBuffer.
final class ScreenCapturer: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let sampleQueue = DispatchQueue(label: "imacmonitor.capture", qos: .userInteractive)

    /// Se llama en la cola de captura con cada fotograma completo.
    var onFrame: ((CVPixelBuffer) -> Void)?
    /// Se llama si la captura se detiene por un error.
    var onStop: ((Error) -> Void)?

    func start(displayID: CGDirectDisplayID, width: Int, height: Int, fps: Int, showsCursor: Bool) async throws {
        let display = try await findDisplay(displayID)

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.showsCursor = showsCursor
        config.queueDepth = 6
        config.scalesToFit = true

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
    }

    /// Las pantallas virtuales tardan un momento en aparecer en ScreenCaptureKit: se reintenta.
    private func findDisplay(_ displayID: CGDirectDisplayID) async throws -> SCDisplay {
        for _ in 0..<40 {
            let content: SCShareableContent
            do {
                content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            } catch {
                throw CaptureError.permissionDenied
            }
            if let d = content.displays.first(where: { $0.displayID == displayID }) {
                return d
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw CaptureError.displayNotFound
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        // Solo interesan los fotogramas con contenido nuevo (.complete); los .idle se ignoran.
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: statusRaw) == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer else { return }
        onFrame?(pixelBuffer)
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        self.stream = nil
        onStop?(error)
    }
}
