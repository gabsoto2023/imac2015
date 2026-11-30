import Foundation
import VideoToolbox
import CoreMedia

/// Codificador H.264/HEVC por hardware (Media Engine del M4) configurado para baja latencia.
final class VideoEncoder {
    struct EncodedFrame {
        var data: Data            // NAL units con prefijo de longitud (AVCC/HVCC)
        var isKeyframe: Bool
        var ptsMicros: Int64
        var parameterSets: ParameterSetsMessage?   // presente en los fotogramas clave
    }

    let codec: VideoCodec
    let width: Int
    let height: Int
    private var session: VTCompressionSession?

    /// Se llama en un hilo interno de VideoToolbox.
    var onEncoded: ((EncodedFrame) -> Void)?

    init?(codec: VideoCodec, width: Int, height: Int, fps: Int, bitrate: Int) {
        self.codec = codec
        self.width = width
        self.height = height

        var spec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
        ]
        if codec == .h264 {
            spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true
        }

        var s: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width), height: Int32(height),
            codecType: codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
            encoderSpecification: spec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil,
            compressionSessionOut: &s)
        guard status == noErr, let s else {
            NSLog("VTCompressionSessionCreate falló: \(status)")
            return nil
        }
        session = s

        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_ProfileLevel,
            codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_AverageBitRate, bitrate as CFNumber)
        // Techo de picos: 1,5× la tasa media en ventanas de 1 s.
        set(kVTCompressionPropertyKey_DataRateLimits, [bitrate * 3 / 16, 1] as CFArray)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, fps as CFNumber)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, (fps * 10) as CFNumber)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 10 as CFNumber)
        set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        VTCompressionSessionPrepareToEncodeFrames(s)
    }

    private func set(_ key: CFString, _ value: CFTypeRef) {
        guard let session else { return }
        let st = VTSessionSetProperty(session, key: key, value: value)
        if st != noErr { NSLog("VTSessionSetProperty \(key) = \(st) (se ignora)") }
    }

    func encode(_ pixelBuffer: CVPixelBuffer, forceKeyframe: Bool) {
        guard let session else { return }
        // Reloj propio y siempre creciente: permite recodificar el último fotograma.
        let pts = CMClockGetTime(CMClockGetHostTimeClock())
        let props: CFDictionary? = forceKeyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            : nil
        VTCompressionSessionEncodeFrame(session, imageBuffer: pixelBuffer,
                                        presentationTimeStamp: pts, duration: .invalid,
                                        frameProperties: props, infoFlagsOut: nil) { [weak self] status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer, let self else { return }
            self.handle(sampleBuffer)
        }
    }

    private func handle(_ sb: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sb) else { return }

        let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]]
        let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
        let isKey = !notSync

        var params: ParameterSetsMessage?
        if isKey, let fmt = CMSampleBufferGetFormatDescription(sb) {
            params = Self.parameterSets(from: fmt, codec: codec)
        }

        let length = CMBlockBufferGetDataLength(block)
        var data = Data(count: length)
        let copyStatus = data.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        let micros = Int64(CMTimeGetSeconds(pts) * 1_000_000)
        onEncoded?(EncodedFrame(data: data, isKeyframe: isKey, ptsMicros: micros, parameterSets: params))
    }

    private static func parameterSets(from fmt: CMFormatDescription, codec: VideoCodec) -> ParameterSetsMessage? {
        var count = 0
        var nalLength: Int32 = 4
        let first: OSStatus
        if codec == .hevc {
            first = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                fmt, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &count, nalUnitHeaderLengthOut: &nalLength)
        } else {
            first = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                fmt, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &count, nalUnitHeaderLengthOut: &nalLength)
        }
        guard first == noErr, count > 0 else { return nil }

        var sets: [Data] = []
        for i in 0..<count {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            let st: OSStatus
            if codec == .hevc {
                st = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    fmt, parameterSetIndex: i, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            } else {
                st = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    fmt, parameterSetIndex: i, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            }
            guard st == noErr, let ptr else { return nil }
            sets.append(Data(bytes: ptr, count: size))
        }
        return ParameterSetsMessage(codec: codec, nalUnitHeaderLength: nalLength, sets: sets)
    }

    func invalidate() {
        guard let session else { return }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(session)
        self.session = nil
    }

    deinit { invalidate() }
}
