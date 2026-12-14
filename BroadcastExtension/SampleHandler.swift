import ReplayKit
import CoreMedia
import ImageIO

final class SampleHandler: RPBroadcastSampleHandler {
    private var streamer: RelayStreamer?
    private var encoder: H264Encoder?
    private var lastFrameTimestamp: CMTime = .invalid

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        lastFrameTimestamp = .invalid
        let streamer = RelayStreamer()
        let encoder = H264Encoder()
        encoder.onEncodedFrame = { [weak streamer] data, isKey in
            streamer?.broadcast(data, isKeyframe: isKey)
        }
        self.streamer = streamer
        self.encoder = encoder
        streamer.start { [weak self] error in
            self?.finishBroadcastWithError(error)
        }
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
            let elapsed = CMTimeSubtract(pts, lastFrameTimestamp)
            let minimumInterval = CMTime(value: 1, timescale: H264Encoder.framesPerSecond)
            if elapsed.isNumeric && CMTimeCompare(elapsed, .zero) >= 0 &&
                CMTimeCompare(elapsed, minimumInterval) < 0 { return }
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
        streamer?.stop()
        streamer = nil
    }
}
