import SwiftUI
import UIKit

/// 拉取一路远端画面（电脑窗口或网页）。画面没变时只收到标记，不重复传图。
@MainActor @Observable
final class RemoteFeed {
    private(set) var image: UIImage?
    private(set) var size: CGSize = .zero
    private(set) var frame: RemoteFrame?
    var issue: RemoteError?
    @ObservationIgnored private var frameId: String?
    @ObservationIgnored private var hurry = false

    /// 刚操作过时立即取下一帧，不等间隔。
    func nudge() { hurry = true }

    func reset() {
        image = nil
        frame = nil
        frameId = nil
        issue = nil
    }

    func run(client: RemoteClient, method: String, quality: @escaping () -> RemoteQuality,
             params: @escaping () -> [String: JSONValue]?) async {
        issue = nil
        var failures = 0
        while !Task.isCancelled {
            guard client.target?.usable == true else {
                try? await Task.sleep(for: .milliseconds(500))
                continue
            }
            guard let base = params() else { return }
            let q = quality().settings(relayed: client.model.isRelayed(client.target))
            var args = base
            args["maxDim"] = .number(Double(q.maxDim))
            args["quality"] = .number(Double(q.quality))
            if image != nil { args["frameId"] = frameId.json }
            var pause = q.pause
            do {
                let next = try await client.call(method, "frame", args, as: RemoteFrame.self)
                guard !Task.isCancelled else { return }
                if let encoded = next.image {
                    let decoded = await Task.detached(priority: .userInitiated) {
                        Data(base64Encoded: encoded).flatMap { UIImage(data: $0)?.preparingForDisplay() }
                    }.value
                    guard !Task.isCancelled else { return }
                    if let decoded {
                        image = decoded
                        frameId = next.frameId
                    }
                }
                if let w = next.width, let h = next.height, w > 0, h > 0 { size = CGSize(width: w, height: h) }
                frame = next
                issue = nil
                failures = 0
                // 静止画面逐渐放慢，减少电脑和手机的耗电。
                if next.image == nil { pause = max(pause, 0.6) }
            } catch {
                guard !Task.isCancelled else { return }
                failures += 1
                if error.endsRemote || failures >= 3 {
                    issue = error as? RemoteError ?? RemoteError(code: "failed", message: error.localizedDescription)
                    if error.endsRemote { return }
                }
                pause = min(8, Double(failures) * 1.5)
            }
            hurry = false
            let until = Date().addingTimeInterval(pause)
            while Date() < until, !hurry, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(60)) }
        }
    }
}

/// 合并尚未发出的滚动，慢网下不会越滚越多。
@MainActor
final class ScrollBuffer {
    private var delta = CGPoint.zero
    private var queued = false
    func add(_ dx: Int, _ dy: Int, queue: RemoteQueue, send: @escaping (Int, Int) async -> Void) {
        delta.x += CGFloat(dx)
        delta.y += CGFloat(dy)
        guard !queued else { return }
        queued = true
        queue.add { [self] in
            try? await Task.sleep(for: .milliseconds(40))
            let x = Int(min(max(delta.x, -1600), 1600)), y = Int(min(max(delta.y, -1600), 1600))
            delta = .zero
            queued = false
            await send(x, y)
        }
    }
}

extension View {
    /// 屏幕、终端、网页三个页面始终深色，并在使用时保持亮屏。
    func remotePage() -> some View { modifier(RemotePage()) }
}

/// 触控板和横向滚动会和右滑返回冲突，这些页面用左上角按钮返回。
private struct PopGestureBlocker: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ vc: Controller, context: Context) {}
    final class Controller: UIViewController {
        private weak var nav: UINavigationController?
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            nav = navigationController
            set(false)
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            set(true)
        }
        private func set(_ on: Bool) {
            nav?.interactivePopGestureRecognizer?.isEnabled = on
            if #available(iOS 26.0, *) { nav?.interactiveContentPopGestureRecognizer?.isEnabled = on }
        }
    }
}

private struct RemotePage: ViewModifier {
    @Environment(AppModel.self) private var model
    func body(content: Content) -> some View {
        content
            .background(Theme.desk.ignoresSafeArea())
            .background(PopGestureBlocker().frame(width: 0, height: 0))
            .toolbar(.hidden, for: .navigationBar)
            .environment(\.colorScheme, .dark)
            .onAppear {
                model.darkPages += 1
                OrientationGate.refresh()
                UIApplication.shared.isIdleTimerDisabled = true
            }
            .onDisappear {
                model.darkPages = max(0, model.darkPages - 1)
                OrientationGate.refresh()
                if model.darkPages == 0 { UIApplication.shared.isIdleTimerDisabled = false }
            }
    }
}
