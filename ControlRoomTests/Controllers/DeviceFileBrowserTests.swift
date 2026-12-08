//
//  DeviceFileBrowserTests.swift
//  ControlRoomTests
//
//  Created by Claude on 12/7/26.
//

import Combine
@testable import Control_Room
import XCTest

final class DeviceFileBrowserTests: XCTestCase {
    private var device: FakeDevice!
    private var browser: DeviceFileBrowser!
    private var scratchDirectory: URL!

    override func setUpWithError() throws {
        device = FakeDevice()
        device.folders = [
            "": [.folder("Documents"), .folder("Library"), .folder("tmp")],
            "Documents": [.file("Documents/b.txt", size: 20), .folder("Documents/logs"), .file("Documents/a.txt", size: 300)],
            "Documents/logs": [.file("Documents/logs/today.log", size: 5)],
            "Library": [.folder("Library/Caches")]
        ]
        browser = DeviceFileBrowser()

        scratchDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("DeviceFileBrowserTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratchDirectory)
    }

    private func showContainer(id: String = "device|com.example.app") {
        browser.show(device.client, id: id, title: "Example")
    }

    private func makeLocalFile(_ name: String) throws -> URL {
        let url = scratchDirectory.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url
    }

    private func makeLocalFolder(_ name: String) throws -> URL {
        let url = scratchDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Loading

    func testShowListsOnlyTheTopLevel() {
        showContainer()

        XCTAssertEqual(browser.availability, .available)
        XCTAssertEqual(browser.entries.map(\.name), ["Documents", "Library", "tmp"])
        XCTAssertEqual(device.listedDirectories, [""])
        XCTAssertFalse(browser.isLoading)
    }

    func testUnreadableContainerReportsWhy() {
        device.failures[""] = "The system failed to get a list of files."

        showContainer()

        XCTAssertEqual(browser.availability, .unreadable("The system failed to get a list of files."))
        XCTAssertTrue(browser.entries.isEmpty)
    }

    func testShowingTheSameContainerAgainKeepsItsPlace() {
        showContainer()
        browser.navigate(to: "Documents")

        showContainer()

        XCTAssertEqual(browser.directory, "Documents")
        XCTAssertEqual(device.listedDirectories, ["", "Documents"])
    }

    // MARK: - Navigation

    func testNavigationLoadsOneFolderAtATimeAndKeepsHistory() {
        showContainer()

        browser.navigate(to: "Documents")
        XCTAssertEqual(browser.directory, "Documents")
        XCTAssertEqual(browser.entries.map(\.name), ["logs", "a.txt", "b.txt"])
        XCTAssertEqual(device.listedDirectories, ["", "Documents"])
        XCTAssertTrue(browser.canGoBack)
        XCTAssertFalse(browser.canGoForward)

        browser.open(["Documents/logs"])
        XCTAssertEqual(browser.directory, "Documents/logs")
        XCTAssertEqual(browser.pathComponents.map(\.title), ["Example", "Documents", "logs"])
        XCTAssertEqual(browser.pathComponents.map(\.path), ["", "Documents", "Documents/logs"])

        browser.goBack()
        XCTAssertEqual(browser.directory, "Documents")
        XCTAssertTrue(browser.canGoForward)

        browser.goForward()
        XCTAssertEqual(browser.directory, "Documents/logs")

        browser.goUp()
        XCTAssertEqual(browser.directory, "Documents")

        browser.goUp()
        XCTAssertEqual(browser.directory, "")
        XCTAssertFalse(browser.canGoUp)
    }

    func testOpeningAFileDoesNotNavigate() {
        showContainer()
        browser.navigate(to: "Documents")

        browser.open(["Documents/a.txt"])

        XCTAssertEqual(browser.directory, "Documents")
    }

    func testRevisitingAFolderShowsItsCacheThenRefreshes() {
        showContainer()
        browser.navigate(to: "Documents")
        browser.goBack()

        device.holdsListings = true
        browser.navigate(to: "Documents")

        XCTAssertEqual(browser.entries.map(\.name), ["logs", "a.txt", "b.txt"], "cached contents show before the reload finishes")
        XCTAssertTrue(browser.isLoading)

        device.finishListing(of: "Documents", with: [.file("Documents/new.txt", size: 1)])

        XCTAssertEqual(browser.entries.map(\.name), ["new.txt"])
        XCTAssertFalse(browser.isLoading)
    }

    func testListingOfAFolderThatWasLeftIsDropped() {
        showContainer()
        device.holdsListings = true

        browser.navigate(to: "Documents")
        browser.navigate(to: "Library")
        device.finishListing(of: "Documents", with: [.file("Documents/late.txt", size: 1)])

        XCTAssertEqual(browser.directory, "Library")
        XCTAssertTrue(browser.entries.isEmpty)

        device.finishListing(of: "Library", with: [.folder("Library/Caches")])

        XCTAssertEqual(browser.entries.map(\.name), ["Caches"])
    }

    func testFailedFolderListingKeepsBrowserUsable() {
        showContainer()
        device.failures["Library"] = "The device is locked."

        browser.navigate(to: "Library")

        XCTAssertEqual(browser.availability, .available)
        XCTAssertEqual(browser.errorMessage, "The device is locked.")

        browser.goBack()
        XCTAssertNil(browser.errorMessage)
        XCTAssertEqual(browser.entries.map(\.name), ["Documents", "Library", "tmp"])
    }

    // MARK: - Sorting and selection

    func testSortingKeepsFoldersFirst() {
        showContainer()
        browser.navigate(to: "Documents")

        browser.sortOrder = [KeyPathComparator(\DeviceFileEntry.sortSize, order: .reverse)]
        XCTAssertEqual(browser.entries.map(\.name), ["logs", "a.txt", "b.txt"])

        browser.sortOrder = [KeyPathComparator(\DeviceFileEntry.sortSize, order: .forward)]
        XCTAssertEqual(browser.entries.map(\.name), ["logs", "b.txt", "a.txt"])
    }

    func testRefreshDropsSelectionOfItemsThatAreGone() {
        showContainer()
        browser.navigate(to: "Documents")
        browser.selection = ["Documents/a.txt", "Documents/b.txt"]

        device.folders["Documents"] = [.file("Documents/a.txt", size: 300)]
        browser.refresh()

        XCTAssertEqual(browser.selection, ["Documents/a.txt"])
    }

    // MARK: - Uploading

    func testUploadIsBlockedAtTheReadOnlyTopLevel() throws {
        showContainer()

        XCTAssertFalse(browser.canUpload)
        browser.upload([try makeLocalFile("new.txt")])

        XCTAssertTrue(device.uploads.isEmpty)
        XCTAssertNotNil(browser.statusMessage)
    }

    func testNothingCanBeUploadedToAReadOnlyLocation() throws {
        device.isReadOnly = true
        showContainer()
        browser.navigate(to: "Documents")

        XCTAssertFalse(browser.canUpload)
        XCTAssertEqual(browser.uploadBlockedReason, "This location is read-only.")

        browser.upload([try makeLocalFile("new.txt")])
        XCTAssertTrue(device.uploads.isEmpty)
    }

    func testUnreadableLocationExplainsWhatItIs() {
        device.failures[""] = "The system failed to get a list of files."

        browser.show(device.client, id: "device|crashlogs", title: "Crash Logs", unreadableExplanation: "Can’t read the device’s crash logs.")

        XCTAssertEqual(browser.availability, .unreadable("The system failed to get a list of files."))
        XCTAssertEqual(browser.unreadableExplanation, "Can’t read the device’s crash logs.")
    }

    func testUploadSendsEverythingInOneCallAndReloadsTheFolder() throws {
        showContainer()
        browser.navigate(to: "Documents")
        let urls = [try makeLocalFile("one.txt"), try makeLocalFile("two.txt"), try makeLocalFolder("charts")]

        browser.upload(urls)

        XCTAssertEqual(device.uploads.count, 1)
        XCTAssertEqual(device.uploads.first?.urls, urls)
        XCTAssertEqual(device.uploads.first?.directory, "Documents")
        XCTAssertEqual(browser.operation?.title, "Uploading 3 items…")
        XCTAssertFalse(browser.canUpload, "one operation at a time")

        device.folders["Documents"]?.append(.file("Documents/one.txt", size: 1))
        device.finishUpload(.success(()))

        XCTAssertNil(browser.operation)
        XCTAssertEqual(browser.statusMessage, "Uploaded 3 items.")
        XCTAssertEqual(device.listedDirectories.suffix(1), ["Documents"])
        XCTAssertTrue(browser.entries.contains { $0.name == "one.txt" })
    }

    func testUploadAsksBeforeReplacingAnExistingFile() throws {
        showContainer()
        browser.navigate(to: "Documents")

        browser.upload([try makeLocalFile("a.txt"), try makeLocalFile("fresh.txt")])

        XCTAssertTrue(device.uploads.isEmpty, "nothing is sent until the replacement is confirmed")
        XCTAssertEqual(browser.pendingUpload?.replacedNames, ["a.txt"])

        browser.confirmPendingUpload()

        XCTAssertNil(browser.pendingUpload)
        XCTAssertEqual(device.uploads.count, 1)
    }

    func testCancellingTheReplacementSendsNothing() throws {
        showContainer()
        browser.navigate(to: "Documents")

        browser.upload([try makeLocalFile("a.txt")])
        browser.cancelPendingUpload()

        XCTAssertNil(browser.pendingUpload)
        XCTAssertTrue(device.uploads.isEmpty)
    }

    func testUploadRefusesAFileThatWouldReplaceAFolder() throws {
        showContainer()
        browser.navigate(to: "Documents")

        browser.upload([try makeLocalFile("logs")])

        XCTAssertTrue(device.uploads.isEmpty)
        XCTAssertNil(browser.pendingUpload)
        XCTAssertEqual(browser.statusMessage?.contains("logs"), true)
    }

    func testFailedUploadIsReported() throws {
        showContainer()
        browser.navigate(to: "Documents")

        browser.upload([try makeLocalFile("one.txt")])
        device.finishUpload(.failure(.unknown(NSError(domain: "DeviceCtl", code: 1, userInfo: [NSLocalizedDescriptionKey: "No space left."]))))

        XCTAssertNil(browser.operation)
        XCTAssertEqual(browser.statusMessage, "Upload failed: No space left.")
    }

    // MARK: - Downloading

    func testDownloadReportsProgressAndWhereItemsWent() {
        showContainer()
        browser.navigate(to: "Documents")
        browser.selection = ["Documents/a.txt", "Documents/logs"]

        browser.download(browser.selection, to: scratchDirectory)

        XCTAssertEqual(device.downloads.first?.paths, ["Documents/logs", "Documents/a.txt"], "in the order shown")
        XCTAssertEqual(browser.operation?.title, "Downloading 1 of 2 items…")

        device.reportDownloadProgress(1)
        XCTAssertEqual(browser.operation?.title, "Downloading 2 of 2 items…")

        let savedURLs = [scratchDirectory.appendingPathComponent("logs"), scratchDirectory.appendingPathComponent("a.txt")]
        device.finishDownload(.success(savedURLs))

        XCTAssertNil(browser.operation)
        XCTAssertEqual(browser.lastDownloadedURLs, savedURLs)
        XCTAssertEqual(browser.statusMessage, "Downloaded 2 items to \(scratchDirectory.lastPathComponent).")
    }

    func testStopWaitingReleasesTheBrowserAndSaysTheCopyMayFinish() {
        showContainer()
        browser.navigate(to: "Documents")
        browser.download(["Documents/a.txt"], to: scratchDirectory)

        browser.stopWaiting()
        XCTAssertEqual(device.lastCancellation?.isCancelled, true)

        device.finishDownload(.failure(.cancelled))
        XCTAssertNil(browser.operation)
        XCTAssertEqual(browser.statusMessage, "Stopped waiting. The item being copied may still finish.")
    }

    // MARK: - Deleting

    func testDeleteIsUnavailableWhenTheClientCannotDelete() {
        device.supportsDelete = false
        showContainer()
        browser.navigate(to: "Documents")

        XCTAssertFalse(browser.supportsDelete)
        XCTAssertFalse(browser.canDelete(["Documents/a.txt"]))

        browser.requestDelete(["Documents/a.txt"])
        XCTAssertNil(browser.pendingDelete)
    }

    func testTopLevelFoldersCannotBeDeleted() {
        showContainer()

        XCTAssertTrue(browser.supportsDelete)
        XCTAssertFalse(browser.canDelete(["Documents"]))

        browser.requestDelete(["Documents"])
        XCTAssertNil(browser.pendingDelete)
        XCTAssertTrue(device.deletes.isEmpty)
    }

    func testDeleteRemovesNothingUntilItIsConfirmed() {
        showContainer()
        browser.navigate(to: "Documents")

        browser.requestDelete(["Documents/a.txt", "Documents/logs"])

        XCTAssertTrue(device.deletes.isEmpty)
        XCTAssertEqual(browser.pendingDelete?.entries.map(\.name), ["logs", "a.txt"])
        XCTAssertEqual(browser.pendingDelete?.title, "Delete 2 items?")
        XCTAssertEqual(browser.pendingDelete?.message, "This removes them from the device right away and can’t be undone. Everything inside the folder is deleted too.")

        browser.cancelPendingDelete()

        XCTAssertNil(browser.pendingDelete)
        XCTAssertTrue(device.deletes.isEmpty)
    }

    func testConfirmedDeleteReportsProgressThenReloadsTheFolder() {
        showContainer()
        browser.navigate(to: "Documents")
        browser.requestDelete(["Documents/a.txt", "Documents/logs"])
        XCTAssertEqual(browser.pendingDelete?.directory, "Documents")

        browser.confirmPendingDelete()

        XCTAssertNil(browser.pendingDelete)
        XCTAssertEqual(device.deletes, [["Documents/logs", "Documents/a.txt"]])
        XCTAssertEqual(browser.operation?.title, "Working out what to delete…")
        XCTAssertEqual(browser.operation?.isIndeterminate, true)
        XCTAssertEqual(browser.operation?.stopTitle, "Stop")
        XCTAssertFalse(browser.canDelete(["Documents/b.txt"]), "one operation at a time")

        device.reportDeleteProgress(removed: 1, total: 3)
        XCTAssertEqual(browser.operation?.title, "Deleted 1 of 3 items…")
        XCTAssertEqual(browser.operation?.isIndeterminate, false)

        device.folders["Documents"] = [.file("Documents/b.txt", size: 20)]
        device.finishDelete(.success(3))

        XCTAssertNil(browser.operation)
        XCTAssertEqual(browser.statusMessage, "Deleted 2 items.")
        XCTAssertEqual(browser.entries.map(\.name), ["b.txt"])
        XCTAssertEqual(device.listedDirectories.suffix(1), ["Documents"])
    }

    func testDeletingOneFileNamesItInTheConfirmation() {
        showContainer()
        browser.navigate(to: "Documents")

        browser.requestDelete(["Documents/a.txt"])

        XCTAssertEqual(browser.pendingDelete?.title, "Delete “a.txt”?")
        XCTAssertEqual(browser.pendingDelete?.message, "This removes it from the device right away and can’t be undone.")
    }

    func testDeletedFoldersAreForgottenFromCacheAndHistory() {
        showContainer()
        browser.navigate(to: "Documents")
        browser.navigate(to: "Documents/logs")
        browser.goBack()
        XCTAssertTrue(browser.canGoForward)

        browser.requestDelete(["Documents/logs"])
        browser.confirmPendingDelete()
        device.folders["Documents"] = [.file("Documents/a.txt", size: 300), .file("Documents/b.txt", size: 20)]
        device.folders["Documents/logs"] = nil
        device.finishDelete(.success(2))

        XCTAssertFalse(browser.canGoForward, "there is no going forward into a folder that was deleted")
        XCTAssertEqual(browser.entries.map(\.name), ["a.txt", "b.txt"])

        browser.goBack()
        XCTAssertEqual(browser.directory, "", "history before the deleted folder is intact")
    }

    func testFailedDeleteSaysWhyAndStillReloads() {
        showContainer()
        browser.navigate(to: "Documents")
        browser.requestDelete(["Documents/a.txt"])
        browser.confirmPendingDelete()
        let listingsBefore = device.listedDirectories.count

        device.finishDelete(.failure(.unknown(NSError(domain: "AFCClient", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to remove '/Documents/a.txt': Permission denied (10)"]))))

        XCTAssertNil(browser.operation)
        XCTAssertEqual(browser.statusMessage, "Delete failed: Failed to remove '/Documents/a.txt': Permission denied (10)")
        XCTAssertEqual(device.listedDirectories.count, listingsBefore + 1)
    }

    func testStoppedDeleteSaysRemovedItemsStayRemoved() {
        showContainer()
        browser.navigate(to: "Documents")
        browser.requestDelete(["Documents/logs"])
        browser.confirmPendingDelete()

        browser.stopWaiting()
        XCTAssertEqual(device.lastCancellation?.isCancelled, true)

        device.finishDelete(.failure(.cancelled))
        XCTAssertEqual(browser.statusMessage, "Delete stopped. Items already removed stay removed.")
    }

    func testResultsForAContainerThatWasLeftAreDropped() throws {
        showContainer(id: "device|com.example.first")
        browser.navigate(to: "Documents")
        browser.upload([try makeLocalFile("one.txt")])

        showContainer(id: "device|com.example.second")
        device.finishUpload(.success(()))

        XCTAssertEqual(browser.directory, "")
        XCTAssertNil(browser.operation)
        XCTAssertNil(browser.statusMessage)
    }
}

// MARK: - Fakes

private extension DeviceFileEntry {
    static func folder(_ path: String) -> DeviceFileEntry {
        DeviceFileEntry(path: path, name: URL(fileURLWithPath: path).lastPathComponent, isDirectory: true, size: 64, modified: nil)
    }

    static func file(_ path: String, size: Int) -> DeviceFileEntry {
        DeviceFileEntry(path: path, name: URL(fileURLWithPath: path).lastPathComponent, isDirectory: false, size: size, modified: nil)
    }
}

/// An in-memory stand-in for a device. Listings answer immediately unless `holdsListings` is set.
private final class FakeDevice {
    var folders: [String: [DeviceFileEntry]] = [:]
    var failures: [String: String] = [:]
    var holdsListings = false

    private(set) var listedDirectories: [String] = []
    private(set) var uploads: [(urls: [URL], directory: String)] = []
    private(set) var downloads: [(paths: [String], destination: URL)] = []
    private(set) var lastCancellation: DeviceCtl.Cancellation?

    private var heldListings: [String: PassthroughSubject<[DeviceFileEntry], DeviceCtl.Error>] = [:]
    /// True for a location that can only be read, like the device's crash logs.
    var isReadOnly = false
    /// When false the client has no delete, as when afcclient isn't installed.
    var supportsDelete = true
    private(set) var deletes: [[String]] = []
    private var deleteProgress: ((Int, Int) -> Void)?
    private var deleteCompletion: ((Result<Int, DeviceCtl.Error>) -> Void)?

    private var uploadCompletion: ((Result<Void, DeviceCtl.Error>) -> Void)?
    private var downloadProgress: ((Int) -> Void)?
    private var downloadCompletion: ((Result<[URL], DeviceCtl.Error>) -> Void)?

    var client: DeviceFileClient {
        var client = clientWithoutDelete
        client.isReadOnly = isReadOnly

        if supportsDelete {
            client.delete = { [unowned self] entries, progress, completion in
                deletes.append(entries.map(\.path))
                deleteProgress = progress
                deleteCompletion = completion
                return makeCancellation()
            }
        }

        return client
    }

    private var clientWithoutDelete: DeviceFileClient {
        DeviceFileClient(
            canWriteToRoot: false,
            list: { [unowned self] directory in
                listedDirectories.append(directory)

                if holdsListings {
                    let subject = PassthroughSubject<[DeviceFileEntry], DeviceCtl.Error>()
                    heldListings[directory] = subject
                    return subject.eraseToAnyPublisher()
                }

                if let failure = failures[directory] {
                    let error = NSError(domain: "DeviceCtl", code: 1, userInfo: [NSLocalizedDescriptionKey: failure])
                    return Fail(error: DeviceCtl.Error.unknown(error)).eraseToAnyPublisher()
                }

                return Just(folders[directory] ?? [])
                    .setFailureType(to: DeviceCtl.Error.self)
                    .eraseToAnyPublisher()
            },
            upload: { [unowned self] urls, directory, completion in
                uploads.append((urls, directory))
                uploadCompletion = completion
                return makeCancellation()
            },
            download: { [unowned self] entries, destination, progress, completion in
                downloads.append((entries.map(\.path), destination))
                downloadProgress = progress
                downloadCompletion = completion
                return makeCancellation()
            }
        )
    }

    private func makeCancellation() -> DeviceCtl.Cancellation {
        let cancellation = DeviceCtl.Cancellation()
        lastCancellation = cancellation
        return cancellation
    }

    func finishListing(of directory: String, with entries: [DeviceFileEntry]) {
        let subject = heldListings.removeValue(forKey: directory)
        subject?.send(entries)
        subject?.send(completion: .finished)
    }

    func finishUpload(_ result: Result<Void, DeviceCtl.Error>) {
        uploadCompletion?(result)
        uploadCompletion = nil
    }

    func reportDownloadProgress(_ completedCount: Int) {
        downloadProgress?(completedCount)
    }

    func finishDownload(_ result: Result<[URL], DeviceCtl.Error>) {
        downloadCompletion?(result)
        downloadCompletion = nil
    }

    func reportDeleteProgress(removed: Int, total: Int) {
        deleteProgress?(removed, total)
    }

    func finishDelete(_ result: Result<Int, DeviceCtl.Error>) {
        deleteCompletion?(result)
        deleteCompletion = nil
    }
}
