import A2UICore
import SwiftUI

extension EnvironmentValues {
  /// When `true`, vertical ``A2UIList`` renders inline without an inner `ScrollView(.vertical)`
  /// and ``A2UITabs`` omits its horizontal `ScrollView` when tabs fit, so cards inside a chat
  /// list expand to natural height and pass scroll-wheel events to the outer list.
  @Entry public var a2uiInlineVerticalList: Bool = false

  /// When `true`, ``A2UIColumn`` detects contiguous uniform `Row` grids (2+ rows with the same
  /// 2+ column count, optionally separated by `Divider`s) and renders them with cross-row aligned
  /// columns and automatic horizontal scrolling on narrow widths.
  @Entry public var a2uiAlignRowGrid: Bool = false

  /// Controls whether ``A2UIText`` `caption` variant applies `.italic()` (upstream default `true`).
  @Entry public var a2uiCaptionItalic: Bool = true

  /// When `true`, ``A2UIVideo`` and ``A2UIAudioPlayer`` defer `AVPlayer`/`AVPlayerView` creation
  /// until the user taps play, and ``A2UIImage`` uses an in-memory image cache to prevent scroll hitches.
  @Entry public var a2uiLazyMediaLoading: Bool = false

  /// Lets the host present a ``A2UIModal``'s content itself (for example in a resizable window).
  /// Called with the content node when the trigger fires; return `true` when handled, `false` to
  /// fall back to the sheet. `nil` (the default) always uses the sheet.
  @Entry public var a2uiModalPresenter: (@MainActor (Node) -> Bool)? = nil

  /// When `true`, the host owns the ``A2UIAudioPlayerModel`` it passed to ``A2UIAudioPlayer``: the
  /// view neither loads `url` nor tears the player down when it disappears, so playback survives
  /// scrolling and card updates.
  @Entry public var a2uiHostManagedAudio: Bool = false
}

extension View {
  public func a2uiInlineVerticalList(_ enabled: Bool) -> some View {
    environment(\.a2uiInlineVerticalList, enabled)
  }

  public func a2uiAlignRowGrid(_ enabled: Bool) -> some View {
    environment(\.a2uiAlignRowGrid, enabled)
  }

  public func a2uiCaptionItalic(_ enabled: Bool) -> some View {
    environment(\.a2uiCaptionItalic, enabled)
  }

  public func a2uiLazyMediaLoading(_ enabled: Bool) -> some View {
    environment(\.a2uiLazyMediaLoading, enabled)
  }
}
