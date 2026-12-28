import ImageIO
import ReplayKit

/// 由系统启动。开始前要在 App 的「遥控」里点「投屏到…」，这样才知道发给哪台电脑。
final class SampleHandler: RPBroadcastSampleHandler, @unchecked Sendable {
    private let encoder = ScreenEncoder()
    @MainActor private var link: ScreenShareLink?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard let ticket = ScreenShareTicket.take(), let identity = ticket.identity else {
            return finish("请打开 hsocial，在「遥控」里选好电脑，再点「投屏到…」。")
        }
        Task { @MainActor in
            let link = ScreenShareLink(host: ticket.host, identity: identity, encoder: encoder) { [weak self] in self?.finish($0) }
            self.link = link
            link.start()
        }
    }

    override func broadcastFinished() {
        Task { @MainActor in link?.stop() }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with type: RPSampleBufferType) {
        guard type == .video, let picture = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // 画面总是竖着给出，横屏时另外注明方向。
        let raw = (CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber)?.uint32Value ?? 1
        let rotation = switch CGImagePropertyOrientation(rawValue: raw) { case .right: 90; case .down: 180; case .left: 270; default: 0 }
        encoder.push(picture, rotation: rotation)
    }

    /// 系统会把这句话显示给用户。
    private func finish(_ message: String) {
        finishBroadcastWithError(NSError(domain: "app.hsocial.screen", code: 1, userInfo: [NSLocalizedDescriptionKey: message]))
    }
}
