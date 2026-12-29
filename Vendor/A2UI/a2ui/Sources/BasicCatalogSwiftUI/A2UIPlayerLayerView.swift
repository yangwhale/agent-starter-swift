import AVFoundation
import SwiftUI

/// A bare `AVPlayerLayer` for video inside scrolling lists.
///
/// `VideoPlayer` (and, to a lesser degree, a plain `AVPlayerView`) brings its own Auto Layout
/// hierarchy. Scrolled inside a `LazyVStack` on macOS it re-invalidates window constraints during
/// the layout pass: the main thread stalls for seconds, and AppKit eventually raises "more Update
/// Constraints in Window passes than there are views in the window". A layer has no such hierarchy.
public struct A2UIPlayerLayerView {
  let player: AVPlayer

  public init(player: AVPlayer) {
    self.player = player
  }
}

#if os(macOS)
  extension A2UIPlayerLayerView: NSViewRepresentable {
    public final class Host: NSView {
      let playerLayer = AVPlayerLayer()

      override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = playerLayer
        playerLayer.videoGravity = .resizeAspect
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError() }

      public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    public func makeNSView(context: Context) -> Host {
      let view = Host()
      view.playerLayer.player = player
      return view
    }

    public func updateNSView(_ view: Host, context: Context) {
      if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    public static func dismantleNSView(_ view: Host, coordinator: ()) {
      view.playerLayer.player = nil
    }
  }
#else
  extension A2UIPlayerLayerView: UIViewRepresentable {
    public final class Host: UIView {
      public override static var layerClass: AnyClass { AVPlayerLayer.self }
      var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    public func makeUIView(context: Context) -> Host {
      let view = Host()
      view.isUserInteractionEnabled = false
      view.playerLayer.videoGravity = .resizeAspect
      view.playerLayer.player = player
      return view
    }

    public func updateUIView(_ view: Host, context: Context) {
      if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    public static func dismantleUIView(_ view: Host, coordinator: ()) {
      view.playerLayer.player = nil
    }
  }
#endif

/// Tap-to-toggle video with a slim scrubber, shown by ``A2UIVideo`` after activation when
/// `a2uiLazyMediaLoading` is on. Reuses the audio player's playback model.
struct A2UIInlineVideo: View {
  @Bindable var model: A2UIAudioPlayerModel

  var body: some View {
    ZStack(alignment: .bottom) {
      Color.black
      if let player = model.player { A2UIPlayerLayerView(player: player) }
      Color.clear
        .contentShape(Rectangle())
        .onTapGesture { model.togglePlay() }
      HStack(spacing: 10) {
        Button {
          model.togglePlay()
        } label: {
          Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
        Slider(value: $model.displayTime, in: 0...max(0.1, model.duration)) { editing in
          if editing { model.onScrubStart() } else { model.onScrubEnd(model.scrubValue) }
        }
        .controlSize(.mini)
        .disabled(model.duration == 0)
      }
      .foregroundStyle(.white)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background(.black.opacity(0.45))
    }
  }
}
