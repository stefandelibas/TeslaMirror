import ReplayKit
import CoreMedia

final class SampleHandler: RPBroadcastSampleHandler {
    private var server: LocalStreamServer?
    private var encoder: H264Encoder?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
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
        encoder?.encode(pixelBuffer)
    }

    override func broadcastFinished() {
        encoder?.invalidate()
        encoder = nil
        server?.stop()
        server = nil
    }
}
