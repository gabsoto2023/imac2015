import AppKit
import AVFoundation
import CoreMedia

/// Vista a pantalla completa que muestra el vídeo recibido.
/// La decodificación (H.264/HEVC) la hace AVSampleBufferDisplayLayer con el hardware del iMac.
final class VideoView: NSView {
    let displayLayer = AVSampleBufferDisplayLayer()
    private let messageLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.black.cgColor
        displayLayer.frame = bounds
        displayLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(displayLayer)

        for label in [messageLabel, detailLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.alignment = .center
            label.textColor = .white
            label.maximumNumberOfLines = 0
            addSubview(label)
        }
        messageLabel.font = .systemFont(ofSize: 34, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 17)
        detailLabel.textColor = NSColor(white: 0.75, alpha: 1)

        NSLayoutConstraint.activate([
            messageLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -30),
            messageLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.8),
            detailLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            detailLabel.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 18),
            detailLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.8),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        layer?.contentsScale = scale
        displayLayer.contentsScale = scale
    }

    /// Muestra un mensaje sobre fondo negro (sin vídeo).
    func showMessage(_ title: String, detail: String) {
        messageLabel.stringValue = title
        detailLabel.stringValue = detail
        messageLabel.isHidden = false
        detailLabel.isHidden = false
        displayLayer.isHidden = true
        displayLayer.flushAndRemoveImage()
    }

    /// Oculta los mensajes y muestra el vídeo.
    func showVideo() {
        messageLabel.isHidden = true
        detailLabel.isHidden = true
        displayLayer.isHidden = false
    }

    override var acceptsFirstResponder: Bool { true }
}
