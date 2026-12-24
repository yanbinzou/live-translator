import SwiftUI
import AVKit
import UniformTypeIdentifiers

@main @MainActor struct LiveTranslatorApp: App {
    @StateObject private var model = Translator()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            MainView(model: model)
                .onChange(of: phase) { value in if value == .background { model.didEnterBackground() } }
        }
    }
}

final class PlayerLayerContainer: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerLayerContainer {
        let view = PlayerLayerContainer(); view.playerLayer.player=player; view.playerLayer.videoGravity = .resizeAspect; return view
    }
    func updateUIView(_ view: PlayerLayerContainer, context: Context) { view.playerLayer.player=player }
}
