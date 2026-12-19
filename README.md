<p align="center">
  <img src="Assets/logo.png" width="128" alt="FRadioPlayer logo: a white transport bar under an artwork card on a coral-to-red tile">
</p>

<h1 align="center">FRadioPlayer</h1>

<p align="center">
  <a href="https://github.com/fethica/FRadioPlayer/actions/workflows/spm.yml"><img src="https://github.com/fethica/FRadioPlayer/actions/workflows/spm.yml/badge.svg" alt="SPM"></a>
  <a href="https://github.com/fethica/FRadioPlayer/actions/workflows/demo.yml"><img src="https://github.com/fethica/FRadioPlayer/actions/workflows/demo.yml/badge.svg" alt="Demo"></a>
  <a href="https://github.com/fethica/FRadioPlayer/releases/latest"><img src="https://img.shields.io/github/v/release/fethica/FRadioPlayer" alt="Latest release"></a>
  <a href="https://swiftpackageindex.com/fethica/FRadioPlayer"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Ffethica%2FFRadioPlayer%2Fbadge%3Ftype%3Dplatforms" alt="Platforms"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT"></a>
</p>

FRadioPlayer is a Swift wrapper around `AVPlayer` for streaming internet radio and playing audio files.

## Example

The [SwiftUI demo](Example/FRadioPlayerDemo/) targets iOS 15 and later. It shows how to add an AirPlay picker and publish Now Playing information.

From the repository root, generate the Xcode project with [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen    # once
cd Example
xcodegen                 # generates FRadioPlayerDemo.xcodeproj
open FRadioPlayerDemo.xcodeproj
```

Select the `FRadioPlayerDemo` scheme and an iPhone simulator, then press ⌘R. Choose a station to check playback. The demo uses the local package. Regenerate the project after changing [project.yml](Example/project.yml) or adding source files.

## Features

- Stream radio stations, play audio files and seek within tracks of known duration.
- Parse timed metadata and look up artwork URLs with the built-in iTunes provider or your own provider.
- Observe buffering, playback progress, stalls and classified failures.
- Use bounded retries for playback stalls or [let your app manage recovery](#host-managed-recovery-and-seams).
- On iOS, pause when an audio route becomes unavailable and handle audio interruptions.

## Requirements
- iOS 14.0+
- macOS 11.0+
- tvOS 14.0+
- Xcode 16+ with a Swift 6 toolchain. Your app can stay in Swift 5 language mode.

## Installation

### Swift Package Manager

In Xcode, add `https://github.com/fethica/FRadioPlayer.git` as a package dependency and link the `FRadioPlayer` product to your app target.

In a Swift package, add this entry to `dependencies` to accept patch updates in the 0.5 series.

```swift
.package(url: "https://github.com/fethica/FRadioPlayer.git", .upToNextMinor(from: "0.5.1"))
```

Add `.product(name: "FRadioPlayer", package: "FRadioPlayer")` to your target’s dependencies.

### Manual

You can also add the files in `Sources/FRadioPlayer` directly to your target. Omit `import FRadioPlayer` in that case.

## Quick Start

Replace the example URL with your HTTPS stream. Assigning `radioURL` starts playback by default. For a separate Play button, set `isAutoPlay = false` before assigning the URL and call `play()` when tapped.

```swift
import Foundation
import FRadioPlayer

@MainActor
final class RadioController: FRadioPlayerObserver {
    let player = FRadioPlayer.shared

    init() {
        player.addObserver(self)
    }

    func tuneIn() {
        player.radioURL = URL(string: "https://example.com/stream.mp3")
    }

    func radioPlayer(_ player: FRadioPlayer, playerStateDidChange state: FRadioPlayer.State) {
        print(state)
    }
}
```

The player holds observers weakly. Keep the controller as a property of your app or screen and call `tuneIn()` from a main-actor method.

```swift
@MainActor
final class StationScreenModel {
    private let radio = RadioController()

    func playStation() {
        radio.tuneIn()
    }
}
```

## Concurrency

`FRadioPlayer` and its observer callbacks run on the main actor. Mark controllers that use the player `@MainActor` in both Swift 5 and Swift 6 language modes. From a nonisolated context, use `Task { @MainActor in FRadioPlayer.shared.play() }`.

`FRadioPlayer.State` and `FRadioPlayer.PlaybackState` are `Sendable`. Keep `FRadioPlayer.Metadata` on the main actor because it contains `AVTimedMetadataGroup` values. Custom `FRadioArtworkAPI` providers may call their `@Sendable` completion from any queue.

See the [0.4.0 release notes and migration guide](.github/release-notes/0.4.0.md) when upgrading from 0.3.x.

## Audio session

On iOS and tvOS the player sets the shared `AVAudioSession` category to `.playback`, with the default mode and no category options, when `FRadioPlayer.shared` is first accessed. On iOS the player also listens for interruptions and pauses on `.oldDeviceUnavailable`. Apps that need background playback must enable the audio background mode in their own target.

An app that owns its audio session opts out on the main actor before its first access to `shared`, for example in its `App` initializer or `application(_:didFinishLaunchingWithOptions:)`:

```swift
FRadioPlayer.configuresAudioSession = false
```

Setting it after `shared` exists has no effect. The player never activates or deactivates the session.

## Host-managed recovery and seams

After playback starts, waiting for data or an empty buffer can trigger automatic recovery. The player waits 2, 4 and 8 seconds before successive attempts. It reloads only while playback is still wanted, the network is connected and the item is unlikely to keep up. Exhausting the attempts produces a `.stalledExhausted` failure.

A restored connection or an `AVPlayerItemPlaybackStalled` notification alone does **not** start automatic retries in 0.5.1. Observe these events if your app needs to act on them.

| API | Default | Behavior |
| --- | --- | --- |
| `recoveryPolicy` | `.automatic` | `.hostManaged` disables automatic reloads. Stall and failure callbacks still fire. |
| `radioPlayerDidDetectStall(_:reason:)` | no-op | Observe `.bufferEmpty`, `.networkReconnected` and `.playbackStalledNotification` under either policy. A reconnect requires a previously unavailable network path. |
| `radioPlayer(_:bufferingDidChange:)` | no-op | Reports when waiting for data starts or ends. Repeated values are suppressed. |
| `radioPlayer(_:didObserveProgress:)` | no-op | Requests updates every 0.5 s for files and live streams. Compare successive times because AVPlayer can also send updates on start, stop and time jumps. |
| `lastFailure`, `radioPlayer(_:didFail:)` | `nil`, no-op | Reports a [classified failure](Sources/FRadioPlayer/FRadioPlayer+Failure.swift) before `.error`. HTTP status is available only when identifiable. |
| `stop(discardingItem:)` | `stop()` keeps the item | `true` drops the item, metadata and artwork, so the next `play()` reconnects with a fresh item. |
| `playerItemConfigurator` | `nil` | Configure every new `AVPlayerItem` before it is attached, for example to install an `audioMix`. |
| `itemGeneration` | starts at 0 | Increments on every new item, to tell a fresh item from a reattached one. |
| `resumesAfterInterruption`, `radioPlayer(_:interruptionEnded:)` | `true`, no-op | On iOS, set this to `false` to decide when to resume. The callback reports whether resuming is warranted. |

For example, an app can offer a **Reconnect** button instead of scheduling retries. Retain the observer and register it before starting playback. Connect the button to `reconnect()` and clear the prompt when playback recovers or the station changes.

```swift
@MainActor
final class RecoveryController: FRadioPlayerObserver {
    private let player = FRadioPlayer.shared
    private let showReconnect: () -> Void

    init(showReconnect: @escaping () -> Void) {
        self.showReconnect = showReconnect
        player.recoveryPolicy = .hostManaged
        player.addObserver(self)
    }

    func radioPlayerDidDetectStall(_ player: FRadioPlayer, reason: FRadioPlayer.StallReason) {
        showReconnect()
    }

    func radioPlayer(_ player: FRadioPlayer, didFail failure: FRadioPlayer.Failure) {
        showReconnect()
    }

    func reconnect() {
        player.stop(discardingItem: true)
        player.play()
    }
}
```

- The policy belongs to the shared player. Set it back to `.automatic` when your app stops managing recovery.
- Schedule same-station retries after `didFail` returns because the player publishes `.error` after the callback. In [0.5.1](.github/release-notes/0.5.1.md), switching stations during that callback stops delivery of the old failure and keeps the new station out of the old error state.
- The configurator runs on the main actor for every new item (URL change, `play()` after an error, `play()` after `stop(discardingItem: true)`), never for a reattached one. Don't retain the item. A stop, discard or URL change made inside the configurator wins: that item is dropped, not attached. The same holds for one made from the `.loading` callback of the rebuild that follows `stop(discardingItem: true)`. Metadata already queued for a discarded or replaced item is dropped.
- Switching `recoveryPolicy` to `.hostManaged` cancels a reload the library already scheduled.

## Usage

### Basics

The examples below use `let player = FRadioPlayer.shared` on the main actor. See [Quick Start](#quick-start) for observer registration. Use `player.removeObserver(self)` to stop receiving callbacks while your observer is still alive.

### Properties

- `isAutoPlay: Bool` Auto-play when `radioURL` is set (default `true`).
- `isPlayImmediately: Bool` Use AVPlayer’s `playImmediately(atRate:)` when starting playback (default `false`).
- `enableArtwork: Bool` Look up artwork URLs when metadata changes (default `true`).
- `artworkAPI: FRadioArtworkAPI` Artwork provider, default `iTunesAPI(artworkSize: 300)`.
- `rate: Float?` Current `AVPlayer` rate.
- `isPlaying: Bool` True when `playbackState == .playing`, including while waiting for data.
- `state: FRadioPlayer.State` Player state.
- `playbackState: FRadioPlayer.PlaybackState` Playback state.
- `volume: Float?` Player volume, 0.0…1.0.
- `httpHeaderFields: [String:String]?` Headers for newly created assets. Set them before assigning `radioURL`.
- `metadataExtractor: FRadioMetadataExtractor` Strategy to parse timed metadata.
- `currentMetadata: FRadioPlayer.Metadata?` Last parsed timed metadata.
- `currentArtworkURL: URL?` Last resolved artwork URL.
- `duration: TimeInterval` Duration in seconds, or 0 while unknown or indefinite.
- `currentTime: Double` Position in seconds for an item with known duration. For live progress, use `didObserveProgress`.
- `FRadioPlayer.configuresAudioSession: Bool` (static) Whether the player sets the audio session category, default `true`. See [Audio session](#audio-session).

### Playback controls

- Play
```swift
player.play()
```

- Pause
```swift
player.pause()
```

- Stop
```swift
player.stop()
```

- Toggle playing state
```swift
player.togglePlaying()
```

- Seek (files with a known duration)
```swift
player.seek(to: 30) {
    // Called exactly once, on the main actor
}
```

The completion is always called exactly once, on the main actor, after `seek` returns. That includes a live stream or an item whose duration isn't known yet (no seek happens), no loaded item, and a seek that is superseded by a newer one. Seeking keeps the playback intent: a playing player keeps playing, a paused or stopped player stays that way, and a pause issued while the seek is in flight wins.

- `pause()` keeps the item attached. How much audio remains buffered depends on the stream.
- `stop()` pauses and rewinds a file of known duration. When duration is zero, including live streams, it detaches the item and clears metadata and artwork. The next `play()` can reuse that item.
- `stop(discardingItem: true)` also releases the item and resets time and duration. The next `play()` builds a fresh item for the current URL.

### Observer methods

- Player state
```swift
func radioPlayer(_ player: FRadioPlayer, playerStateDidChange state: FRadioPlayer.State)
```

- Playback state
```swift
func radioPlayer(_ player: FRadioPlayer, playbackStateDidChange state: FRadioPlayer.PlaybackState)
```

- Item change
```swift
func radioPlayer(_ player: FRadioPlayer, itemDidChange url: URL?)
```

- Timed metadata
```swift
func radioPlayer(_ player: FRadioPlayer, metadataDidChange metadata: FRadioPlayer.Metadata?)
```

- Artwork URL
```swift
func radioPlayer(_ player: FRadioPlayer, artworkDidChange artworkURL: URL?)
```

- Duration and time updates
```swift
func radioPlayer(_ player: FRadioPlayer, durationDidChange duration: TimeInterval)
func radioPlayer(_ player: FRadioPlayer, playTimeDidChange currentTime: TimeInterval, duration: TimeInterval)
```

## Swift Radio App

[Swift Radio](https://github.com/analogcode/Swift-Radio-Pro) is an open-source iOS starter app built with FRadioPlayer. Fork it and customize `stations.json` to use your own stations.

This preview shows the upcoming iPhone Duo layout with the station list and player side by side when open, plus the mini player and full player when folded.

<p align="center">
  <a href="https://github.com/analogcode/Swift-Radio-Pro"><img src="Assets/swift-radio.png" width="900" alt="Swift Radio on iPhone Duo, folded with the mini player, open with the station list and player, and folded with the full player"></a>
</p>

## Development

Run the library tests from the repository root. These commands work without generating the demo project.

```sh
swift build
swift test
```

The test suite covers the public API contract, metadata extraction, the artwork API (stubbed, no network), playback against bundled fixtures, and state machine regressions. The [SPM workflow](.github/workflows/spm.yml) runs the library tests on macOS and an iOS simulator. The [Demo workflow](.github/workflows/demo.yml) generates and builds the Swift 5 demo for the simulator. It does not launch the app or test playback. Bug fixes should come with a failing test first.

## Author

[@fethica](https://fethica.com)

## License

FRadioPlayer is available under the MIT license. See the LICENSE file for more info.
