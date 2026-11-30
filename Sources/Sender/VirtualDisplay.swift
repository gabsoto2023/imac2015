import Foundation
import CoreGraphics

/// Pantalla virtual que el Mac mini ve como un monitor más (pantalla extendida).
/// Existe mientras este objeto esté vivo; al liberarlo, macOS la retira y
/// devuelve las ventanas a las demás pantallas.
final class VirtualDisplay {
    private var display: CGVirtualDisplay?

    var displayID: CGDirectDisplayID { display?.displayID ?? 0 }

    /// - Parameters:
    ///   - pixelWidth/pixelHeight: resolución física del panel del iMac.
    ///   - pointWidth/pointHeight: resolución en puntos (Retina = píxeles / 2).
    init?(name: String, pixelWidth: Int, pixelHeight: Int,
          pointWidth: Int, pointHeight: Int, refreshRate: Double) {
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.setDispatchQueue(DispatchQueue.main)
        descriptor.name = name
        descriptor.maxPixelsWide = UInt32(pixelWidth)
        descriptor.maxPixelsHigh = UInt32(pixelHeight)
        // Tamaño físico aproximado del panel (~218 ppp en los iMac Retina, ~102 en los de 1080p).
        let ppi: Double = pixelWidth > pointWidth ? 218 : 102
        descriptor.sizeInMillimeters = CGSize(width: Double(pixelWidth) / ppi * 25.4,
                                              height: Double(pixelHeight) / ppi * 25.4)
        descriptor.vendorID = 0xF0F0
        descriptor.productID = 0x2015
        descriptor.serialNum = UInt32(pixelWidth &* 10_000 &+ pixelHeight)
        descriptor.terminationHandler = { _, _ in }

        guard let display = CGVirtualDisplay(descriptor: descriptor) else { return nil }

        let settings = CGVirtualDisplaySettings()
        let retina = pixelWidth >= pointWidth * 2
        settings.hiDPI = retina ? 1 : 0
        var modes = [CGVirtualDisplayMode(width: UInt(pointWidth), height: UInt(pointHeight),
                                          refreshRate: refreshRate)]
        if retina {
            modes.append(CGVirtualDisplayMode(width: UInt(pixelWidth), height: UInt(pixelHeight),
                                              refreshRate: refreshRate))
        }
        settings.modes = modes
        guard display.applySettings(settings) else { return nil }
        self.display = display

        selectBestMode(pixelWidth: pixelWidth, pointWidth: pointWidth, refreshRate: refreshRate)
    }

    /// Elige explícitamente el modo «pointWidth puntos con pixelWidth píxeles» (Retina nítido),
    /// por si macOS ha activado otro por defecto.
    private func selectBestMode(pixelWidth: Int, pointWidth: Int, refreshRate: Double) {
        let id = displayID
        guard id != 0 else { return }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] else { return }
        let best = modes.first { $0.width == pointWidth && $0.pixelWidth == pixelWidth }
            ?? modes.first { $0.width == pointWidth }
        guard let mode = best else { return }
        if let current = CGDisplayCopyDisplayMode(id),
           current.width == mode.width, current.pixelWidth == mode.pixelWidth {
            return
        }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
        CGCompleteDisplayConfiguration(config, .permanently)
    }

    deinit {
        display = nil
    }
}
