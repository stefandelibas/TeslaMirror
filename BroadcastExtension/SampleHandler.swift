import ReplayKit
import CoreMedia
import ImageIO

final class SampleHandler: RPBroadcastSampleHandler {
    private var server: LocalStreamServer?
    private var encoder: H264Encoder?
    private var lastFrameTimestamp: CMTime = .invalid

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        lastFrameTimestamp = .invalid
        let server = LocalStreamServer()
        let encoder = H264Encoder()
        encoder.onEncodedFrame = { [weak server] data, isKey in
            server?.broadcast(data, isKeyframe: isKey)
        }
        do {
            try server.start()
        } catch {
            finishBroadcastWithError(error)
            return
        }
        self.server = server
        self.encoder = encoder
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isNumeric else {
            NSLog("TeslaMirror: dropping video frame with invalid presentation timestamp")
            return
        }
        if lastFrameTimestamp.isValid {
            let elapsed = CMTimeGetSeconds(CMTimeSubtract(pts, lastFrameTimestamp))
            if elapsed >= 0 && elapsed < 1.0 / 30.0 { return }
        }
        lastFrameTimestamp = pts
        var orientation = CGImagePropertyOrientation.up
        if let n = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber,
           let o = CGImagePropertyOrientation(rawValue: n.uint32Value) {
            orientation = o
        }
        encoder?.encode(pixelBuffer, orientation: orientation, presentationTime: pts)
    }

    override func broadcastFinished() {
        encoder?.invalidate()
        encoder = nil
        server?.stop()
        server = nil
    }
}
