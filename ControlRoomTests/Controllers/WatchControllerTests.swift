//
//  WatchControllerTests.swift
//  ControlRoomTests
//
//  Created by Claude on 12/8/26.
//

import AppKit
@testable import Control_Room
import SwiftUI
import XCTest

final class WatchControllerTests: XCTestCase {
    private var world: FakeWatchWorld!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var folder: URL!
    private var watch: WatchController!

    private let tablet = WatchTarget(id: "00008101-000A1B2C3D4E5F01", name: "Test iPad", kind: .device)
    private let simulator = WatchTarget(id: "11111111-2222-3333-4444-555555555555", name: "iPad Pro Worker 1", kind: .simulator)

    override func setUpWithError() throws {
        world = FakeWatchWorld()
        suiteName = "WatchControllerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)

        watch = WatchController(client: world.client, defaults: defaults, now: { [unowned self] in world.now })
        watch.folder = folder
        watch.interval = 2
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func contents(of url: URL?) -> String? {
        url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    // MARK: - Capturing

    func testWatchingSavesAFrameUnderANameThatStaysTheSame() {
        watch.startWatching(tablet)

        XCTAssertEqual(world.captures.count, 1)
        XCTAssertEqual(world.captures[0].id, tablet.id)
        XCTAssertEqual(world.captures[0].destination.deletingLastPathComponent().path, folder.path)
        XCTAssertTrue(world.captures[0].destination.lastPathComponent.hasPrefix("."), "captured under a hidden name first")

        world.now = Date(timeIntervalSince1970: 1_000)
        world.finishCapture(writing: "frame 1")

        let status = watch.statuses[tablet.id]
        XCTAssertEqual(status?.frameURL?.lastPathComponent, "Test iPad [00008101].png")
        XCTAssertEqual(contents(of: status?.frameURL), "frame 1")
        XCTAssertEqual(status?.frameDate, Date(timeIntervalSince1970: 1_000))
        XCTAssertNil(status?.error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.captures[0].destination.path), "the incoming file was moved into place")
    }

    func testTheNextFrameWaitsForTheIntervalAndReplacesTheLast() {
        watch.startWatching(tablet)
        world.finishCapture(writing: "frame 1")

        XCTAssertEqual(world.captures.count, 1, "nothing more until the interval has passed")
        XCTAssertEqual(world.scheduled.map(\.delay), [2])

        world.runNextScheduled()
        XCTAssertEqual(world.captures.count, 2)

        world.finishCapture(writing: "frame 2")

        XCTAssertEqual(contents(of: watch.statuses[tablet.id]?.frameURL), "frame 2")
        XCTAssertEqual(try? FileManager.default.contentsOfDirectory(atPath: folder.path), ["Test iPad [00008101].png"], "one file per screen, however many frames")
    }

    func testFailedCaptureKeepsTheLastFrameAndTriesAgainLater() {
        watch.startWatching(tablet)
        world.finishCapture(writing: "frame 1")
        world.runNextScheduled()

        world.failCapture("The device is locked.")

        let status = watch.statuses[tablet.id]
        XCTAssertEqual(status?.error, "The device is locked.")
        XCTAssertEqual(contents(of: status?.frameURL), "frame 1")
        XCTAssertEqual(world.scheduled.map(\.delay), [WatchController.retryDelay])

        world.runNextScheduled()
        world.finishCapture(writing: "frame 2")

        XCTAssertNil(watch.statuses[tablet.id]?.error)
        XCTAssertEqual(contents(of: watch.statuses[tablet.id]?.frameURL), "frame 2")
    }

    func testEachScreenHasItsOwnFrame() {
        watch.startWatching(tablet)
        watch.startWatching(simulator)

        world.finishCapture(writing: "tablet")
        world.finishCapture(writing: "simulator")

        XCTAssertEqual(contents(of: watch.statuses[tablet.id]?.frameURL), "tablet")
        XCTAssertEqual(contents(of: watch.statuses[simulator.id]?.frameURL), "simulator")
        XCTAssertEqual(watch.targets, [tablet, simulator])
    }

    // MARK: - Starting and stopping

    func testStoppingEndsTheCapturesAndDropsOneStillOnItsWay() {
        watch.startWatching(tablet)

        watch.stopWatching(tablet.id)
        world.finishCapture(writing: "late frame")

        XCTAssertTrue(watch.targets.isEmpty)
        XCTAssertNil(watch.statuses[tablet.id])
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [], [], "the late picture is thrown away")
        XCTAssertTrue(world.scheduled.isEmpty)
    }

    func testAScheduledCaptureDoesNotRunAfterStopping() {
        watch.startWatching(tablet)
        world.finishCapture(writing: "frame 1")

        watch.stopWatching(tablet.id)
        world.runNextScheduled()

        XCTAssertEqual(world.captures.count, 1)
    }

    func testWatchingAgainAfterStoppingStartsOneLoopOnly() {
        watch.startWatching(tablet)
        world.finishCapture(writing: "frame 1")
        watch.stopWatching(tablet.id)

        watch.startWatching(tablet)
        world.runNextScheduled()

        XCTAssertEqual(world.captures.count, 2, "the old loop's timer is ignored; only the new loop captures")
    }

    func testStartingTwiceAndToggling() {
        watch.startWatching(tablet)
        watch.startWatching(tablet)

        XCTAssertEqual(watch.targets.count, 1)
        XCTAssertEqual(world.captures.count, 1)
        XCTAssertTrue(watch.isWatching(tablet.id))

        watch.toggle(tablet)
        XCTAssertFalse(watch.isWatching(tablet.id))

        watch.toggle(tablet)
        XCTAssertTrue(watch.isWatching(tablet.id))
    }

    func testStopAll() {
        watch.startWatching(tablet)
        watch.startWatching(simulator)

        watch.stopAll()

        XCTAssertTrue(watch.targets.isEmpty)
        XCTAssertTrue(watch.statuses.isEmpty)
    }

    // MARK: - Recording

    func testRecordingAWatchedScreenFromStartToSavedMovie() {
        let movie = folder.appendingPathComponent("ControlRoom-Test iPad-2026-12-08-14-05-09.mov")
        watch.startWatching(tablet)

        watch.startRecording(tablet.id)
        XCTAssertEqual(world.recordingStarts, [tablet])
        XCTAssertEqual(watch.recordings[tablet.id], .starting)

        world.recordingStarted(tablet.id)
        XCTAssertEqual(watch.recordings[tablet.id], .recording)

        watch.stopRecording(tablet.id)
        XCTAssertEqual(watch.recordings[tablet.id], .stopping)
        XCTAssertEqual(world.recordingStops, [tablet.id])

        world.recordingFinished(tablet.id, .success(movie))
        XCTAssertNil(watch.recordings[tablet.id])
        XCTAssertEqual(watch.recordingNotes[tablet.id], .init(text: "Saved ControlRoom-Test iPad-2026-12-08-14-05-09.mov", url: movie))
    }

    func testScreensRecordIndependently() {
        watch.startWatching(tablet)
        watch.startWatching(simulator)

        watch.toggleRecording(tablet.id)
        watch.toggleRecording(simulator.id)
        world.recordingStarted(tablet.id)
        world.recordingStarted(simulator.id)

        watch.toggleRecording(tablet.id)

        XCTAssertEqual(watch.recordings[tablet.id], .stopping)
        XCTAssertEqual(watch.recordings[simulator.id], .recording)
        XCTAssertEqual(world.recordingStops, [tablet.id])
    }

    func testOnlyAWatchedScreenRecordsAndOnlyOnceAtATime() {
        watch.startRecording(tablet.id)
        XCTAssertTrue(world.recordingStarts.isEmpty, "not watched")

        watch.startWatching(tablet)
        watch.startRecording(tablet.id)
        watch.startRecording(tablet.id)
        XCTAssertEqual(world.recordingStarts.count, 1)
    }

    func testFailedRecordingSaysWhyAndStoppingEarlyDoesNot() {
        watch.startWatching(tablet)

        watch.startRecording(tablet.id)
        world.recordingFinished(tablet.id, .failure(.unknown(DeviceScreenRecorder.Failure.cameraAccessDenied)))
        XCTAssertEqual(watch.recordingNotes[tablet.id]?.text.hasPrefix("Couldn’t record: Control Room isn’t allowed to use the camera"), true)
        XCTAssertNil(watch.recordingNotes[tablet.id]?.url)

        watch.startRecording(tablet.id)
        XCTAssertNil(watch.recordingNotes[tablet.id], "a new recording clears the old note")
        watch.stopRecording(tablet.id)
        world.recordingStarted(tablet.id)
        XCTAssertEqual(watch.recordings[tablet.id], .stopping, "a late start doesn't undo the stop")
        world.recordingFinished(tablet.id, .failure(.cancelled))
        XCTAssertNil(watch.recordings[tablet.id])
        XCTAssertNil(watch.recordingNotes[tablet.id])
    }

    func testStoppingWatchingEndsItsRecording() {
        watch.startWatching(tablet)
        watch.startRecording(tablet.id)
        world.recordingStarted(tablet.id)

        watch.stopWatching(tablet.id)
        XCTAssertEqual(world.recordingStops, [tablet.id])

        world.recordingFinished(tablet.id, .success(folder.appendingPathComponent("movie.mov")))
        XCTAssertNil(watch.recordings[tablet.id])
        XCTAssertNil(watch.recordingNotes[tablet.id], "no note for a screen that is no longer on the wall")
    }

    func testRecordingFileNamesNameTheScreenAndItsKind() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 5, second: 9))!

        XCTAssertEqual(WatchRecorders.fileName(for: tablet, at: date), "ControlRoom-Test iPad-2026-12-08-14-05-09.mov")
        XCTAssertEqual(WatchRecorders.fileName(for: simulator, at: date), "ControlRoom-iPad Pro Worker 1-2026-12-08-14-05-09.mp4")
        XCTAssertEqual(WatchRecorders.fileName(for: WatchTarget(id: "X", name: "QA/iPad: 3", kind: .device), at: date), "ControlRoom-QA-iPad- 3-2026-12-08-14-05-09.mov")
    }

    // MARK: - Settings

    func testFolderAndIntervalAreRemembered() {
        watch.interval = 10

        let relaunched = WatchController(client: world.client, defaults: defaults)

        XCTAssertEqual(relaunched.folder.path, folder.path)
        XCTAssertEqual(relaunched.interval, 10)
    }

    func testDefaultsWhenNothingWasChosen() {
        let fresh = WatchController(client: world.client, defaults: UserDefaults(suiteName: suiteName + "-fresh")!)

        XCTAssertEqual(fresh.folder.lastPathComponent, "Control Room Watch")
        XCTAssertEqual(fresh.interval, 2)
    }

    func testChangingTheFolderSendsLaterFramesThere() throws {
        watch.startWatching(tablet)
        world.finishCapture(writing: "frame 1")

        let elsewhere = folder.appendingPathComponent("elsewhere", isDirectory: true)
        watch.folder = elsewhere
        world.runNextScheduled()
        world.finishCapture(writing: "frame 2")

        XCTAssertEqual(watch.statuses[tablet.id]?.frameURL?.deletingLastPathComponent().path, elsewhere.path)
        XCTAssertEqual(contents(of: watch.statuses[tablet.id]?.frameURL), "frame 2")
    }

    func testChangingTheIntervalAppliesFromTheNextFrame() {
        watch.startWatching(tablet)
        watch.interval = 30

        world.finishCapture(writing: "frame 1")

        XCTAssertEqual(world.scheduled.map(\.delay), [30])
    }

    // MARK: - Names and captions

    func testFileNamesAreSafeAndTellSameNamedScreensApart() {
        XCTAssertEqual(WatchController.fileName(for: WatchTarget(id: "ABCDEF12-3456", name: "QA/iPad: 3", kind: .device)), "QA-iPad- 3 [ABCDEF12].png")
        XCTAssertEqual(WatchController.fileName(for: WatchTarget(id: "ABCDEF12-3456", name: "  ", kind: .device)), "Screen [ABCDEF12].png")
        XCTAssertNotEqual(
            WatchController.fileName(for: WatchTarget(id: "AAAAAAAA-1", name: "iPad", kind: .device)),
            WatchController.fileName(for: WatchTarget(id: "BBBBBBBB-2", name: "iPad", kind: .device))
        )
    }

    // MARK: - Health

    func testHealthFollowsTheAgeOfTheLatestPicture() {
        let now = Date(timeIntervalSince1970: 10_000)
        func health(secondsOld: TimeInterval) -> WatchController.Health {
            WatchController.health(of: .init(startedDate: now.addingTimeInterval(-600), frameDate: now.addingTimeInterval(-secondsOld)), now: now, interval: 2)
        }

        XCTAssertEqual(health(secondsOld: 0), .live)
        XCTAssertEqual(health(secondsOld: 5), .live)
        XCTAssertEqual(health(secondsOld: 6), .stale)
        XCTAssertEqual(health(secondsOld: 15), .stale)
        XCTAssertEqual(health(secondsOld: 16), .disconnected)
    }

    func testAScreenWithNoPictureYetIsStaleThenDisconnected() {
        let now = Date(timeIntervalSince1970: 10_000)
        func health(watchedFor seconds: TimeInterval) -> WatchController.Health {
            WatchController.health(of: .init(startedDate: now.addingTimeInterval(-seconds)), now: now, interval: 2)
        }

        XCTAssertEqual(health(watchedFor: 1), .stale, "never green before the first picture")
        XCTAssertEqual(health(watchedFor: 15), .stale)
        XCTAssertEqual(health(watchedFor: 16), .disconnected)
    }

    func testSlowerRefreshAllowsOlderPictures() {
        let now = Date(timeIntervalSince1970: 10_000)
        let twentySecondsOld = WatchController.Status(startedDate: now.addingTimeInterval(-600), frameDate: now.addingTimeInterval(-20))

        XCTAssertEqual(WatchController.health(of: twentySecondsOld, now: now, interval: 2), .disconnected)
        XCTAssertEqual(WatchController.health(of: twentySecondsOld, now: now, interval: 30), .live, "at one picture every 30 seconds, 20 seconds old is expected")
        XCTAssertEqual(WatchController.liveLimit(interval: 30), 33)
        XCTAssertEqual(WatchController.disconnectedLimit(interval: 30), 99)
    }

    func testWatchingRecordsWhenItBegan() {
        world.now = Date(timeIntervalSince1970: 500)
        watch.startWatching(tablet)
        XCTAssertEqual(watch.statuses[tablet.id]?.startedDate, Date(timeIntervalSince1970: 500))

        world.now = Date(timeIntervalSince1970: 503)
        world.finishCapture(writing: "frame 1")

        XCTAssertEqual(watch.statuses[tablet.id]?.startedDate, Date(timeIntervalSince1970: 500), "kept when a picture arrives")
        XCTAssertEqual(watch.statuses[tablet.id]?.frameDate, Date(timeIntervalSince1970: 503))
    }

    func testDotColorsAndTooltips() {
        XCTAssertEqual(WatchTile.color(for: .live), .green)
        XCTAssertEqual(WatchTile.color(for: .stale), .yellow)
        XCTAssertEqual(WatchTile.color(for: .disconnected), .red)
        XCTAssertEqual(WatchTile.explanation(for: .disconnected, error: "The device is locked."), "Disconnected: no picture for a while. Last error: The device is locked.")
        XCTAssertEqual(WatchTile.explanation(for: .live, error: nil), "Live. Double-click to open in Device Hub.")
    }

    func testThumbnailIsScaledDownAndRejectsNonImages() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pictureURL = folder.appendingPathComponent("big.png")
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2000, pixelsHigh: 1000, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: pictureURL)

        let thumbnail = try XCTUnwrap(WatchController.thumbnail(at: pictureURL, maxPixelSize: 900))
        XCTAssertEqual(thumbnail.size.width, 900)
        XCTAssertEqual(thumbnail.size.height, 450)

        let textURL = folder.appendingPathComponent("not-a-picture.png")
        try Data("hello".utf8).write(to: textURL)
        XCTAssertNil(WatchController.thumbnail(at: textURL))
    }
}

/// Stands in for the devices and the clock: captures and timers happen only when a test says so.
private final class FakeWatchWorld {
    var now = Date(timeIntervalSince1970: 0)

    private(set) var captures: [(id: String, destination: URL)] = []
    private(set) var scheduled: [(delay: TimeInterval, work: () -> Void)] = []
    private var completions: [(Result<Void, DeviceCtl.Error>) -> Void] = []
    private var finishedCount = 0

    private(set) var recordingStarts: [WatchTarget] = []
    private(set) var recordingStops: [String] = []
    private var recordingOnStarted: [String: () -> Void] = [:]
    private var recordingOnFinished: [String: (Result<URL, DeviceCtl.Error>) -> Void] = [:]

    /// The recorder reports that recording is under way.
    func recordingStarted(_ id: String) {
        recordingOnStarted[id]?()
    }

    /// The recorder reports that the recording has ended.
    func recordingFinished(_ id: String, _ result: Result<URL, DeviceCtl.Error>) {
        recordingOnFinished.removeValue(forKey: id)?(result)
    }

    var client: WatchClient {
        WatchClient(
            capture: { [unowned self] id, destination, completion in
                captures.append((id, destination))
                completions.append(completion)
            },
            schedule: { [unowned self] delay, work in
                scheduled.append((delay, work))
            },
            startRecording: { [unowned self] target, onStarted, onFinished in
                recordingStarts.append(target)
                recordingOnStarted[target.id] = onStarted
                recordingOnFinished[target.id] = onFinished
            },
            stopRecording: { [unowned self] id in
                recordingStops.append(id)
            }
        )
    }

    /// Completes the oldest capture still in progress by writing `contents` where the picture was asked for.
    func finishCapture(writing contents: String) {
        let index = finishedCount
        finishedCount += 1
        try? Data(contents.utf8).write(to: captures[index].destination)
        completions[index](.success(()))
    }

    /// Fails the oldest capture still in progress.
    func failCapture(_ message: String) {
        let index = finishedCount
        finishedCount += 1
        completions[index](.failure(.unknown(NSError(domain: "DeviceCtl", code: 1, userInfo: [NSLocalizedDescriptionKey: message]))))
    }

    /// Lets the oldest timer fire.
    func runNextScheduled() {
        guard scheduled.isEmpty == false else { return }
        scheduled.removeFirst().work()
    }
}
