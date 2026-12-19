//
//  ReentrancyRegressionTests.swift
//  FRadioPlayerTests
//
//  Observers and the item configurator may call back into the player
//  synchronously. These pin what 0.4.0 did for existing callbacks and what
//  the 0.5.0 seams must do when a host acts from inside them (review
//  findings S26-01, S26-05, S26-06).
//

import XCTest
import AVFoundation
@testable import FRadioPlayer

@MainActor
final class ReentrancyRegressionTests: XCTestCase {

    /// Calls play() from the `.loading` state callback, the existing-API
    /// trace from the review, and records what observers see
    private final class PlayOnLoading: FRadioPlayerObserver {
        var playbackStates: [FRadioPlayer.PlaybackState] = []
        var loadingCalls = 0
        var armed = true

        func radioPlayer(_ player: FRadioPlayer, playerStateDidChange state: FRadioPlayer.State) {
            guard armed, state == .loading else { return }
            loadingCalls += 1
            player.play()
        }
        func radioPlayer(_ player: FRadioPlayer, playbackStateDidChange state: FRadioPlayer.PlaybackState) {
            playbackStates.append(state)
        }
    }

    private var fixture: URL!
    private var observers: [FRadioPlayerObserver] = []

    override func setUp() async throws {
        try await super.setUp()
        fixture = try XCTUnwrap(
            Bundle.module.url(forResource: "silence", withExtension: "wav", subdirectory: "Fixtures")
        )
        FRadioPlayer.shared.radioURL = nil
    }

    override func tearDown() async throws {
        let player = FRadioPlayer.shared
        observers.forEach { player.removeObserver($0) }
        observers.removeAll()
        player.playerItemConfigurator = nil
        player.radioURL = nil
        player.isAutoPlay = true
        try await super.tearDown()
    }

    private func observe<T: FRadioPlayerObserver>(_ observer: T) -> T {
        observers.append(observer)
        FRadioPlayer.shared.addObserver(observer)
        return observer
    }

    // MARK: - S26-01: play() from the .loading callback

    /// 0.4.0: the nested play() finds no AVPlayer yet and returns; the outer
    /// setup creates one item and autoplays it. One `.playing`, one item.
    func testPlayFromLoadingOnFirstLoadBuildsOneItem() throws {
        let player = FRadioPlayer.shared
        let recorder = observe(PlayOnLoading())
        let generation = player.itemGeneration

        player.radioURL = fixture
        recorder.armed = false

        XCTAssertEqual(recorder.loadingCalls, 1)
        XCTAssertEqual(recorder.playbackStates, [.playing], "no nested build, no paused/playing churn")
        XCTAssertEqual(player.itemGeneration, generation + 1, "exactly one item is created")
        XCTAssertIdentical(player.attachedItem, player.playerItem)
    }

    /// The same callback after a discarding stop: play() rebuilds once,
    /// and the play() nested in `.loading` must not rebuild again.
    func testPlayFromLoadingAfterDiscardingStopBuildsOneItem() throws {
        let player = FRadioPlayer.shared
        player.radioURL = fixture
        player.stop(discardingItem: true)
        let generation = player.itemGeneration

        let recorder = observe(PlayOnLoading())
        player.play()
        recorder.armed = false

        XCTAssertEqual(recorder.loadingCalls, 1)
        XCTAssertEqual(recorder.playbackStates, [.playing])
        XCTAssertEqual(player.itemGeneration, generation + 1, "exactly one fresh item")
        let item = try XCTUnwrap(player.playerItem)
        XCTAssertIdentical(player.attachedItem, item)
        XCTAssertEqual(player.playbackState, .playing)
    }

    // MARK: - S26-05: controls issued from inside the configurator

    private final class ItemRecorder: FRadioPlayerObserver {
        var items: [URL?] = []
        var playbackStates: [FRadioPlayer.PlaybackState] = []
        var failureURLs: [URL?] = []
        var onMetadataReset: ((FRadioPlayer) -> Void)?
        var onFailure: ((FRadioPlayer) -> Void)?

        func radioPlayer(_ player: FRadioPlayer, itemDidChange url: URL?) {
            items.append(url)
        }
        func radioPlayer(_ player: FRadioPlayer, playbackStateDidChange state: FRadioPlayer.PlaybackState) {
            playbackStates.append(state)
        }
        func radioPlayer(_ player: FRadioPlayer, metadataDidChange metadata: FRadioPlayer.Metadata?) {
            guard metadata == nil, let action = onMetadataReset else { return }
            onMetadataReset = nil
            action(player)
        }
        func radioPlayer(_ player: FRadioPlayer, didFail failure: FRadioPlayer.Failure) {
            failureURLs.append(player.radioURL)
            onFailure?(player)
        }
    }

    private func assetURL(_ item: AVPlayerItem?) -> URL? {
        (item?.asset as? AVURLAsset)?.url
    }

    func testStopDiscardingInConfiguratorOnURLChangeSticks() throws {
        let player = FRadioPlayer.shared
        var calls = 0
        player.playerItemConfigurator = { _ in
            calls += 1
            if calls == 1 { player.stop(discardingItem: true) }
        }
        let recorder = observe(ItemRecorder())

        player.radioURL = fixture
        XCTAssertEqual(player.playbackState, .stopped, "the STOP issued in the hook wins")
        XCTAssertFalse(recorder.playbackStates.contains(.playing), "no autoplay of the abandoned item")
        XCTAssertNil(player.playerItem)
        XCTAssertNil(player.attachedItem)
        XCTAssertEqual(player.radioURL, fixture)
        XCTAssertEqual(recorder.items, [fixture], "the URL change itself is still reported once")

        // The next play() connects fresh
        let generation = player.itemGeneration
        player.play()
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(player.itemGeneration, generation + 1)
        XCTAssertNotNil(player.playerItem)
        XCTAssertIdentical(player.attachedItem, player.playerItem)
        XCTAssertEqual(player.playbackState, .playing)
    }

    func testStopInConfiguratorOnPlayAfterDiscardSticks() throws {
        let player = FRadioPlayer.shared
        player.radioURL = fixture
        player.stop(discardingItem: true)

        var calls = 0
        player.playerItemConfigurator = { _ in
            calls += 1
            if calls == 1 { player.stop() }
        }
        player.play()
        XCTAssertEqual(player.playbackState, .stopped, "a plain stop in the hook also wins")
        XCTAssertNil(player.attachedItem)
        XCTAssertNil(player.playerItem, "the abandoned item is never kept")

        player.play()
        XCTAssertEqual(calls, 2, "and the next play() builds again")
        XCTAssertEqual(player.playbackState, .playing)
        XCTAssertIdentical(player.attachedItem, player.playerItem)
    }

    func testURLSwitchInConfiguratorKeepsTheNewURLsItem() throws {
        let player = FRadioPlayer.shared
        let other = try TestAudio.silentWAV(seconds: 1)
        defer { try? FileManager.default.removeItem(at: other) }

        var calls = 0
        player.playerItemConfigurator = { _ in
            calls += 1
            if calls == 1 { player.radioURL = other }
        }
        let recorder = observe(ItemRecorder())

        player.radioURL = fixture
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(player.radioURL, other)
        let item = try XCTUnwrap(player.playerItem)
        XCTAssertEqual(assetURL(item), other, "the outer setup must not overwrite the newer item")
        XCTAssertIdentical(player.attachedItem, item)
        XCTAssertEqual(player.playbackState, .playing)
        XCTAssertEqual(recorder.items.last, other, "observers end on the URL actually in use")
        XCTAssertFalse(recorder.items.contains(fixture), "the superseded URL never became an item")
    }

    func testURLSwitchFromActiveMetadataResetKeepsNewPlaybackState() throws {
        let player = FRadioPlayer.shared
        player.isAutoPlay = true
        player.radioURL = fixture
        let intermediateURL = try TestAudio.silentWAV(seconds: 2)
        let finalURL = try TestAudio.silentWAV(seconds: 3)
        defer {
            try? FileManager.default.removeItem(at: intermediateURL)
            try? FileManager.default.removeItem(at: finalURL)
        }
        let observer = observe(ItemRecorder())
        observer.onMetadataReset = { $0.radioURL = finalURL }

        player.radioURL = intermediateURL

        XCTAssertEqual(player.radioURL, finalURL)
        XCTAssertEqual(assetURL(player.attachedItem), finalURL)
        XCTAssertEqual(player.playbackState, .playing)
        XCTAssertEqual(observer.items, [finalURL])
    }

    // MARK: - Controls issued from the new item's metadata reset

    func testStopFromMetadataResetOfDiscardRebuildKeepsItemDetached() throws {
        let player = FRadioPlayer.shared
        player.isAutoPlay = true
        player.radioURL = fixture
        player.stop(discardingItem: true)
        let recorder = observe(ItemRecorder())
        recorder.onMetadataReset = { $0.stop() }

        player.play()

        let item = try XCTUnwrap(player.playerItem)
        XCTAssertNil(player.attachedItem)
        XCTAssertNil(player.liveProgressObserver)
        XCTAssertEqual(player.playbackState, .stopped)
        XCTAssertEqual(recorder.playbackStates, [])

        player.play()
        XCTAssertIdentical(player.attachedItem, item)
        XCTAssertNotNil(player.liveProgressObserver)
        XCTAssertEqual(player.playbackState, .playing)
    }

    func testPlayAfterStoppedFileRebuildAttachesTheRetainedItem() throws {
        let player = FRadioPlayer.shared
        player.radioURL = fixture
        let failed = try XCTUnwrap(player.attachedItem)
        player.durationDidChange(CMTime(seconds: 12, preferredTimescale: 1))
        player.itemStatusDidChange(failed, newStatus: .failed)
        let recorder = observe(ItemRecorder())
        recorder.onMetadataReset = { $0.stop() }

        player.play()

        let replacement = try XCTUnwrap(player.playerItem)
        XCTAssertFalse(replacement === failed)
        XCTAssertEqual(player.playbackState, .stopped)
        player.play()
        XCTAssertIdentical(player.attachedItem, replacement)
        XCTAssertEqual(player.playbackState, .playing)
        XCTAssertNotNil(player.liveProgressObserver)
    }

    func testDiscardFromMetadataResetDropsItemAndLetsPlayRebuild() throws {
        let player = FRadioPlayer.shared
        player.isAutoPlay = true
        let recorder = observe(ItemRecorder())
        recorder.onMetadataReset = { $0.stop(discardingItem: true) }

        player.radioURL = fixture

        XCTAssertNil(player.playerItem)
        XCTAssertNil(player.attachedItem)
        XCTAssertNil(player.liveProgressObserver)
        XCTAssertEqual(player.playbackState, .stopped)
        XCTAssertEqual(recorder.playbackStates, [])

        let generation = player.itemGeneration
        player.play()
        XCTAssertEqual(player.itemGeneration, generation + 1)
        XCTAssertIdentical(player.attachedItem, try XCTUnwrap(player.playerItem))
        XCTAssertEqual(player.playbackState, .playing)
    }

    func testURLSwitchFromMetadataResetKeepsReplacementItem() throws {
        let player = FRadioPlayer.shared
        player.isAutoPlay = true
        let other = try TestAudio.silentWAV(seconds: 1)
        defer { try? FileManager.default.removeItem(at: other) }
        let recorder = observe(ItemRecorder())
        recorder.onMetadataReset = { $0.radioURL = other }

        player.radioURL = fixture

        XCTAssertEqual(player.radioURL, other)
        let item = try XCTUnwrap(player.playerItem)
        XCTAssertEqual(assetURL(item), other)
        XCTAssertIdentical(player.attachedItem, item)
        XCTAssertEqual(item.outputs.count, 1)
        XCTAssertTrue(item.outputs.contains { $0 === player.metadataOutput })
        XCTAssertEqual(recorder.items, [other])
        XCTAssertEqual(recorder.playbackStates, [.playing])
    }

    // MARK: - Controls issued during stop and failure

    func testDiscardingStopKeepsStationAssignedFromMetadataReset() throws {
        let player = FRadioPlayer.shared
        let other = try TestAudio.silentWAV(seconds: 1)
        defer { try? FileManager.default.removeItem(at: other) }
        player.radioURL = fixture
        XCTAssertEqual(player.duration, 0)
        let recorder = observe(ItemRecorder())
        recorder.onMetadataReset = { $0.radioURL = other }

        player.stop(discardingItem: true)

        XCTAssertEqual(player.radioURL, other)
        XCTAssertEqual(assetURL(player.playerItem), other)
        XCTAssertEqual(assetURL(player.attachedItem), other)
        XCTAssertEqual(player.playbackState, .playing)
    }

    func testFailureIsSuppressedWhenMetadataResetSwitchesStation() throws {
        let player = FRadioPlayer.shared
        let other = try TestAudio.silentWAV(seconds: 1)
        defer { try? FileManager.default.removeItem(at: other) }
        player.radioURL = fixture
        XCTAssertEqual(player.duration, 0)
        let failed = try XCTUnwrap(player.attachedItem)
        let recorder = observe(ItemRecorder())
        recorder.onMetadataReset = { $0.radioURL = other }

        player.itemStatusDidChange(failed, newStatus: .failed)

        XCTAssertEqual(assetURL(player.attachedItem), other)
        XCTAssertNil(player.lastFailure)
        XCTAssertEqual(recorder.failureURLs, [])
        XCTAssertNotEqual(player.state, .error)
    }

    func testFailureDeliveryEndsWhenDidFailSwitchesStation() throws {
        let player = FRadioPlayer.shared
        let other = try TestAudio.silentWAV(seconds: 1)
        defer { try? FileManager.default.removeItem(at: other) }
        player.radioURL = fixture
        let failed = try XCTUnwrap(player.attachedItem)
        let first = observe(ItemRecorder())
        let second = observe(ItemRecorder())
        // Either observer can be called first.
        for recorder in [first, second] {
            recorder.onFailure = {
                if $0.radioURL != other { $0.radioURL = other }
            }
        }

        player.itemStatusDidChange(failed, newStatus: .failed)

        XCTAssertEqual(first.failureURLs + second.failureURLs, [fixture])
        XCTAssertEqual(assetURL(player.attachedItem), other)
        XCTAssertNil(player.lastFailure)
        XCTAssertNotEqual(player.state, .error)
    }

    private struct FixedArtworkAPI: FRadioArtworkAPI {
        let url: URL

        func getArtwork(for metadata: FRadioPlayer.Metadata, _ completion: @escaping @Sendable (URL?) -> Void) {
            completion(url)
        }
    }

    func testDiscardClearsCachedArtworkWhenMetadataResetStopsFile() throws {
        try assertDiscardClearsCachedArtwork { $0.stop() }
    }

    func testDiscardClearsCachedArtworkWhenMetadataResetClearsURL() throws {
        try assertDiscardClearsCachedArtwork { $0.radioURL = nil }
        XCTAssertNil(FRadioPlayer.shared.radioURL)
    }

    private func assertDiscardClearsCachedArtwork(onReset: @escaping (FRadioPlayer) -> Void) throws {
        let player = FRadioPlayer.shared
        let originalArtworkAPI = player.artworkAPI
        let originalEnableArtwork = player.enableArtwork
        defer {
            player.artworkAPI = originalArtworkAPI
            player.enableArtwork = originalEnableArtwork
        }
        let file = try loadSeekableFile(autoPlay: false)
        defer { try? FileManager.default.removeItem(at: file) }
        let artwork = fixture.appendingPathExtension("png")
        player.artworkAPI = FixedArtworkAPI(url: artwork)
        player.enableArtwork = true
        let item = AVMutableMetadataItem()
        item.value = "Artist - Track" as NSString
        let group = AVTimedMetadataGroup(items: [item], timeRange: .zero)
        player.metadataOutput(player.metadataOutput, didOutputTimedMetadataGroups: [group], from: nil)
        XCTAssertTrue(waitUntil { player.currentArtworkURL == artwork })

        player.enableArtwork = false
        let recorder = observe(ItemRecorder())
        recorder.onMetadataReset = onReset

        player.stop(discardingItem: true)

        XCTAssertNil(recorder.onMetadataReset)
        XCTAssertNil(player.playerItem)
        XCTAssertNil(player.attachedItem)
        XCTAssertNil(player.currentMetadata)
        XCTAssertNil(player.currentArtworkURL)
    }

    // MARK: - S26-06: progress after a legacy playTimeDidChange callback

    private final class ActOnTick: FRadioPlayerObserver {
        var action: ((FRadioPlayer) -> Void)?
        private(set) var actionCalls = 0
        var progress: [TimeInterval] = []

        func radioPlayer(_ player: FRadioPlayer, playTimeDidChange currentTime: TimeInterval, duration: TimeInterval) {
            guard let action else { return }
            // The action can reset currentTime and reenter this callback.
            self.action = nil
            actionCalls += 1
            action(player)
        }

        func radioPlayer(_ player: FRadioPlayer, didObserveProgress time: TimeInterval) {
            progress.append(time)
        }
    }

    private func runTickAction(_ action: @escaping (FRadioPlayer) -> Void) throws -> AVPlayerItem {
        let player = FRadioPlayer.shared
        player.isAutoPlay = false
        player.radioURL = fixture
        let item = try XCTUnwrap(player.playerItem)
        XCTAssertIdentical(player.attachedItem, item)
        let generation = player.itemGeneration
        let recorder = observe(ActOnTick())

        player.periodicTimeUpdate(CMTime(value: 1, timescale: 2), generation: generation)
        XCTAssertEqual(recorder.progress, [0.5], "an uninterrupted tick reports progress")
        recorder.progress.removeAll()

        recorder.action = action
        player.periodicTimeUpdate(CMTime(value: 1, timescale: 1), generation: generation)

        XCTAssertEqual(recorder.actionCalls, 1, "the legacy callback synchronously runs the action")
        XCTAssertFalse(recorder.progress.contains(1), "no progress for the old item's sample")
        return item
    }

    func testDiscardFromPlayTimeDidChangeDropsTheOldSample() throws {
        _ = try runTickAction { $0.stop(discardingItem: true) }
        let player = FRadioPlayer.shared
        XCTAssertNil(player.playerItem)
        XCTAssertNil(player.attachedItem)
        XCTAssertEqual(player.playbackState, .stopped)
    }

    func testURLReplacementFromPlayTimeDidChangeDropsTheOldSample() throws {
        let other = try TestAudio.silentWAV(seconds: 1)
        defer { try? FileManager.default.removeItem(at: other) }
        let original = try runTickAction { $0.radioURL = other }

        let player = FRadioPlayer.shared
        let replacement = try XCTUnwrap(player.playerItem)
        XCTAssertEqual(player.radioURL, other)
        XCTAssertEqual(assetURL(replacement), other)
        XCTAssertFalse(replacement === original)
        XCTAssertIdentical(player.attachedItem, replacement)
    }
}
