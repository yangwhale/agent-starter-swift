// Copyright 2024 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

@preconcurrency import AVFoundation
import BasicCatalog
import Observation

/// Observable controller managing native audio playback, scrubbing, and time synchronization.
@MainActor
@Observable
public final class A2UIAudioPlayerModel {
  public internal(set) var isPlaying = false
  /// Called when playback starts, so a host can keep a single player audible.
  @ObservationIgnored public var onPlay: (() -> Void)?
  var currentTime: Double = 0
  var duration: Double = 0
  var isScrubbing = false
  var scrubValue: Double = 0

  /// Current displayed playback position, reflecting the active scrub position while dragging
  /// and clamped to the track duration.
  var displayTime: Double {
    get {
      let value = isScrubbing ? scrubValue : currentTime
      return min(max(0, value), max(0.1, duration))
    }
    set {
      guard duration > 0 else { return }
      let clamped = min(max(0, newValue), duration)
      if isScrubbing {
        onScrubChange(clamped)
      } else {
        let clampedCurrent = min(max(0, currentTime), duration)
        if abs(clamped - clampedCurrent) > 0.01 {
          onScrubEnd(clamped)
        }
      }
    }
  }

  public private(set) var player: AVPlayer?
  @ObservationIgnored private var timeObserverToken: Any?
  @ObservationIgnored private var itemEndObserver: (any NSObjectProtocol)?
  @ObservationIgnored private var currentURL: URL?

  public init() {}

  public func load(urlString: String) {
    guard let url = BasicCatalog.sanitizeMediaURL(urlString) else {
      cleanUp()
      return
    }
    load(url: url)
  }

  /// Loads a local file the host resolved itself (`sanitizeMediaURL` only accepts remote URLs).
  public func load(fileURL: URL) {
    guard fileURL.isFileURL else { return }
    load(url: fileURL)
    // The time observer only fires once playback starts; a local file can show its length right away.
    guard duration == 0, let asset = player?.currentItem?.asset else { return }
    Task { [weak self] in
      guard let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0,
        let self, self.currentURL == fileURL, self.duration == 0
      else { return }
      self.duration = seconds
    }
  }

  public func pause() {
    guard isPlaying else { return }
    player?.pause()
    isPlaying = false
  }

  private func load(url: URL) {
    // Compare the parsed URL so whitespace around an already loaded URL keeps playback going.
    guard url != currentURL else { return }
    cleanUp()
    currentURL = url

    let playerItem = AVPlayerItem(url: url)
    let newPlayer = AVPlayer(playerItem: playerItem)
    self.player = newPlayer

    // Periodic time observer to update current playback time and duration
    let interval = CMTime(seconds: 0.25, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
    timeObserverToken = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) {
      [weak self] time in
      MainActor.assumeIsolated {
        guard let self else { return }
        if !self.isScrubbing {
          let seconds = CMTimeGetSeconds(time)
          if seconds.isFinite && seconds >= 0 {
            self.currentTime = seconds
          }
        }
        if let itemDuration = self.player?.currentItem?.duration {
          let durSeconds = CMTimeGetSeconds(itemDuration)
          if durSeconds.isFinite && durSeconds > 0 {
            self.duration = durSeconds
          }
        }
      }
    }

    // Reset playback when the track finishes
    itemEndObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: playerItem,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.isPlaying = false
        self.currentTime = 0
        self.player?.seek(to: .zero)
      }
    }
  }

  public func togglePlay() {
    guard let player else { return }

    if isPlaying {
      player.pause()
      isPlaying = false
    } else {
      if duration > 0 && currentTime >= duration {
        player.seek(to: .zero)
        currentTime = 0
      }
      player.play()
      isPlaying = true
      onPlay?()
    }
  }

  func onScrubStart() {
    isScrubbing = true
    scrubValue = currentTime
  }

  func onScrubChange(_ value: Double) {
    scrubValue = value
  }

  func onScrubEnd(_ value: Double) {
    isScrubbing = false
    currentTime = value
    let targetTime = CMTime(seconds: value, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
    player?.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
  }

  public func cleanUp() {
    if let token = timeObserverToken {
      player?.removeTimeObserver(token)
      timeObserverToken = nil
    }
    if let observer = itemEndObserver {
      NotificationCenter.default.removeObserver(observer)
      itemEndObserver = nil
    }
    player?.pause()
    player = nil
    isPlaying = false
    currentTime = 0
    duration = 0
    currentURL = nil
  }
}
