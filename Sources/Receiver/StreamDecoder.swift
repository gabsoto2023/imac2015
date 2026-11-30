import Foundation
import CoreMedia

/// Convierte los mensajes recibidos en CMSampleBuffer comprimidos listos para
/// AVSampleBufferDisplayLayer (que decodifica por hardware).
final class StreamDecoder {
    private(set) var formatDescription: CMVideoFormatDescription?
    private var lastParameterSets: [Data] = []

    func reset() {
        formatDescription = nil
        lastParameterSets = []
    }

    /// Devuelve true si el formato cambió (hay que vaciar la capa de vídeo).
    @discardableResult
    func update(with message: ParameterSetsMessage) -> Bool {
        if message.sets == lastParameterSets, formatDescription != nil { return false }

        // Copias con dirección estable mientras CoreMedia lee los datos.
        let buffers: [UnsafeMutablePointer<UInt8>] = message.sets.map { d in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: max(d.count, 1))
            d.copyBytes(to: p, count: d.count)
            return p
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers: [UnsafePointer<UInt8>] = buffers.map { UnsafePointer($0) }
        let sizes: [Int] = message.sets.map { $0.count }

        var fmt: CMFormatDescription?
        let status: OSStatus = pointers.withUnsafeBufferPointer { pp -> OSStatus in
            sizes.withUnsafeBufferPointer { sp -> OSStatus in
                switch message.codec {
                case .h264:
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: message.sets.count,
                        parameterSetPointers: pp.baseAddress!,
                        parameterSetSizes: sp.baseAddress!,
                        nalUnitHeaderLength: message.nalUnitHeaderLength,
                        formatDescriptionOut: &fmt)
                case .hevc:
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: message.sets.count,
                        parameterSetPointers: pp.baseAddress!,
                        parameterSetSizes: sp.baseAddress!,
                        nalUnitHeaderLength: message.nalUnitHeaderLength,
                        extensions: nil,
                        formatDescriptionOut: &fmt)
                }
            }
        }
        guard status == noErr, let fmt else {
            NSLog("No se pudo crear el formato de vídeo: \(status)")
            return false
        }
        formatDescription = fmt
        lastParameterSets = message.sets
        return true
    }

    func sampleBuffer(for frame: FrameMessage) -> CMSampleBuffer? {
        guard let fmt = formatDescription, !frame.payload.isEmpty else { return nil }
        let length = frame.payload.count

        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: length, flags: 0, blockBufferOut: &block)
        guard status == kCMBlockBufferNoErr, let block else { return nil }

        status = frame.payload.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block,
                                                 offsetIntoDestination: 0, dataLength: length)
        }
        guard status == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: frame.ptsMicros, timescale: 1_000_000),
            decodeTimeStamp: .invalid)
        var sampleSize = length
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: fmt,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sample)
        guard status == noErr, let sample else { return nil }

        // Mostrar en cuanto se decodifique, sin esperar a ningún reloj: mínima latencia.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            if !frame.isKeyframe {
                CFDictionarySetValue(dict,
                                     Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                     Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        return sample
    }
}
