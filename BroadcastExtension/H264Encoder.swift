import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo
import ImageIO

final class H264Encoder {
    /// Called with an Annex-B access unit and whether it is an IDR keyframe.
    var onEncodedFrame: ((Data, Bool) -> Void)?

    private var session: VTCompressionSession?
    private var rotationSession: VTPixelRotationSession?
    private var pool: CVPixelBufferPool?
    private var configKey: [Int32] = []
    private var needsKeyframe = true
    private var frameCount: Int64 = 0
    private let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]

    private let longSide = 1280.0
    private let shortSide = 720.0

    /// Fits the source into 1280x720 (or 720x1280 for portrait), preserving aspect ratio, even dimensions.
    private func targetSize(srcWidth: Int, srcHeight: Int) -> (Int32, Int32) {
        let w = Double(srcWidth), h = Double(srcHeight)
        let portrait = h > w
        let boxW = portrait ? shortSide : longSide
        let boxH = portrait ? longSide : shortSide
        let scale = min(boxW / w, boxH / h)
        func even(_ v: Double) -> Int32 { max(2, Int32((v / 2).rounded()) * 2) }
        return (even(w * scale), even(h * scale))
    }

    private func rotation(for o: CGImagePropertyOrientation) -> CFString? {
        switch o {
        case .up, .upMirrored: return nil
        case .left, .leftMirrored: return kVTRotation_CW90
        case .right, .rightMirrored: return kVTRotation_CCW90
        case .down, .downMirrored: return kVTRotation_180
        }
    }

    private func createPool(width: Int, height: Int, format: OSType) -> Bool {
        let poolAttrs: [CFString: Any] = [kCVPixelBufferPoolMinimumBufferCountKey: 3]
        let bufAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: format,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        var p: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, poolAttrs as CFDictionary, bufAttrs as CFDictionary, &p) == kCVReturnSuccess
        else { return false }
        pool = p
        return true
    }

    private func createSession(width: Int32, height: Int32) -> Bool {
        var newSession: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil,
            width: width,
            height: height,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &newSession)
        guard status == noErr, let s = newSession else { return false }

        func set(_ key: CFString, _ value: CFTypeRef) {
            VTSessionSetProperty(s, key: key, value: value)
        }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Baseline_AutoLevel)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 30 as CFNumber)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 1 as CFNumber)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, 30 as CFNumber)
        set(kVTCompressionPropertyKey_AverageBitRate, 3_500_000 as CFNumber)
        // Peak cap: ~5.25 Mbps over one second (bytes, seconds).
        set(kVTCompressionPropertyKey_DataRateLimits, [5_250_000 / 8, 1] as CFArray)
        VTCompressionSessionPrepareToEncodeFrames(s)

        session = s
        return true
    }

    func encode(_ source: CVPixelBuffer, orientation: CGImagePropertyOrientation = .up) {
        let srcW = CVPixelBufferGetWidth(source)
        let srcH = CVPixelBufferGetHeight(source)
        let format = CVPixelBufferGetPixelFormatType(source)
        let rot = rotation(for: orientation)
        let swapped = rot == kVTRotation_CW90 || rot == kVTRotation_CCW90
        let orientedW = swapped ? srcH : srcW
        let orientedH = swapped ? srcW : srcH
        let (w, h) = targetSize(srcWidth: orientedW, srcHeight: orientedH)

        let key: [Int32] = [Int32(srcW), Int32(srcH), Int32(format), Int32(orientation.rawValue), w, h]
        if session == nil || key != configKey {
            // Release everything before allocating replacements to avoid a memory spike.
            invalidate()
            if let rot = rot {
                var rs: VTPixelRotationSession?
                guard VTPixelRotationSessionCreate(allocator: nil, pixelRotationSessionOut: &rs) == noErr,
                      let r = rs else { return }
                VTSessionSetProperty(r, key: kVTPixelRotationPropertyKey_Rotation, value: rot)
                rotationSession = r
                guard createPool(width: orientedW, height: orientedH, format: format) else {
                    invalidate()
                    return
                }
            }
            guard createSession(width: w, height: h) else {
                invalidate()
                return
            }
            configKey = key
            needsKeyframe = true
        }
        guard let session = session else { return }

        var input = source
        if let r = rotationSession, let pool = pool {
            var out: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let dst = out,
                  VTPixelRotationSessionRotateImage(r, source: source, destination: dst) == noErr
            else { return }
            input = dst
        }

        let pts = CMTime(value: frameCount, timescale: 30)
        frameCount += 1

        var props: CFDictionary?
        if needsKeyframe {
            props = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!] as CFDictionary
            needsKeyframe = false
        }

        VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: input,
            presentationTimeStamp: pts,
            duration: CMTime(value: 1, timescale: 30),
            frameProperties: props,
            infoFlagsOut: nil
        ) { [weak self] status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer = sampleBuffer else { return }
            self?.handle(sampleBuffer)
        }
    }

    private func handle(_ sampleBuffer: CMSampleBuffer) {
        guard CMSampleBufferDataIsReady(sampleBuffer),
              let block = CMSampleBufferGetDataBuffer(sampleBuffer),
              let format = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }

        var isKey = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[CFString: Any]], let first = attachments.first {
            isKey = !(first[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        }

        var out = Data()
        out.reserveCapacity(CMBlockBufferGetDataLength(block) + 128)

        var nalHeaderLength: Int32 = 4
        var paramCount = 0
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format, parameterSetIndex: 0, parameterSetPointerOut: nil,
            parameterSetSizeOut: nil, parameterSetCountOut: &paramCount,
            nalUnitHeaderLengthOut: &nalHeaderLength)

        if isKey {
            for i in 0..<paramCount {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                let st = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: i, parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size, parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil)
                if st == noErr, let ptr = ptr {
                    out.append(contentsOf: startCode)
                    out.append(ptr, count: size)
                }
            }
        }

        var totalLength = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                          totalLengthOut: &totalLength, dataPointerOut: &dataPtr) == noErr,
              let base = dataPtr else { return }
        let bytes = UnsafeRawPointer(base).assumingMemoryBound(to: UInt8.self)
        let headerLen = Int(nalHeaderLength)

        var offset = 0
        while offset + headerLen <= totalLength {
            var nalLen = 0
            for i in 0..<headerLen { nalLen = (nalLen << 8) | Int(bytes[offset + i]) }
            offset += headerLen
            guard nalLen > 0, offset + nalLen <= totalLength else { break }
            out.append(contentsOf: startCode)
            out.append(bytes + offset, count: nalLen)
            offset += nalLen
        }

        onEncodedFrame?(out, isKey)
    }

    func invalidate() {
        if let s = session {
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
        }
        session = nil
        if let r = rotationSession { VTPixelRotationSessionInvalidate(r) }
        rotationSession = nil
        if pool != nil { CVPixelBufferPoolFlush(pool!, .excessBuffers) }
        pool = nil
        configKey = []
    }

    deinit { invalidate() }
}
