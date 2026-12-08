//
//  DeviceCtl.swift
//  ControlRoom
//
//  Created by Paul Disser on 2/5/26.
//  Copyright © 2020 Paul Hudson. All rights reserved.
//

import Combine
import Foundation
import AppKit

/// A container for interacting with `xcrun devicectl`.
enum DeviceCtl: CommandLineCommandExecuter {
    typealias Error = CommandLineError

    static let launchPath = "/usr/bin/xcrun"

    /// Polls the device list. Only one `devicectl list` runs at a time: timer ticks that arrive while a
    /// listing is still running are dropped instead of stacking up more processes. A failed listing is
    /// reported as a `.failure` value and polling carries on, so one bad response doesn't end monitoring.
    static func watchDeviceList(filter: DeviceFilter? = nil, interval: TimeInterval = 5) -> AnyPublisher<Result<DeviceList, DeviceCtl.Error>, Never> {
        Timer.publish(every: interval, on: .main, in: .common)
            .autoconnect()
            .map { _ in () }
            .prepend(())
            .flatMap(maxPublishers: .max(1)) { _ in
                listDevices(filter: filter)
                    .map { Result<DeviceList, DeviceCtl.Error>.success($0) }
                    .catch { Just(Result<DeviceList, DeviceCtl.Error>.failure($0)) }
            }
            .eraseToAnyPublisher()
    }

    static func listDevices(filter: DeviceFilter? = nil) -> AnyPublisher<DeviceList, DeviceCtl.Error> {
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-devices-\(UUID().uuidString).json")
        return executeJSONOutput(.list(.devices(filter), flags: [.jsonOutput(outputURL.path)]), outputURL: outputURL)
    }

    static func listApplications(_ deviceId: String, includeAllApps: Bool = true) -> AnyPublisher<DeviceCtl.ApplicationsList, DeviceCtl.Error> {
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-apps-\(UUID().uuidString).json")
        var flags: [Flag] = [.jsonOutput(outputURL.path)]
        if includeAllApps {
            flags.append(.includeAllApps)
        }
        return executeJSONOutput(.listApps(deviceId, flags: flags), outputURL: outputURL)
    }

    static func deviceInfo(_ deviceId: String, completion: ((Result<Data, CommandLineError>) -> Void)? = nil) {
        run(.deviceInfo(deviceId), completion: completion)
    }

    static func pair(_ deviceId: String, completion: ((Result<Data, CommandLineError>) -> Void)? = nil) {
        run(.pair(deviceId), completion: completion)
    }

    static func unpair(_ deviceId: String, completion: ((Result<Data, CommandLineError>) -> Void)? = nil) {
        run(.unpair(deviceId), completion: completion)
    }

    static func install(_ deviceId: String, appBundlePath: String, completion: ((Result<Data, CommandLineError>) -> Void)? = nil) {
        run(.install(deviceId, appBundle: appBundlePath), completion: completion)
    }

    static func fetchAppIcon(_ deviceId: String, appBundleId: String, width: Int = 60, height: Int = 60, scale: Int = 2, allowPlaceholder: Bool = true, completion: @escaping (NSImage?) -> Void) {
        let destinationURL = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-appicon-\(UUID().uuidString).png")

        run(.appIcon(deviceId, appBundleId: appBundleId, width: width, height: height, scale: scale, allowPlaceholder: allowPlaceholder, destination: destinationURL.path)) { result in
            defer {
                try? FileManager.default.removeItem(at: destinationURL)
            }

            guard case .success = result,
                  let image = NSImage(contentsOf: destinationURL)
            else {
                DispatchQueue.main.async {
                    completion(nil)
                }
                return
            }

            DispatchQueue.main.async {
                completion(image)
            }
        }
    }

    static func uninstall(_ deviceId: String, appID: String, completion: ((Result<Data, CommandLineError>) -> Void)? = nil) {
        run(.uninstall(deviceId, appBundleId: appID), completion: completion)
    }

    static func launch(_ deviceId: String, appID: String, options: [Launch.Option] = [], completion: ((Result<Data, CommandLineError>) -> Void)? = nil) {
        run(.launch(deviceId, appBundleId: appID, options: options), completion: completion)
    }

    static func terminate(_ deviceId: String, pid: Int, completion: ((Result<Data, CommandLineError>) -> Void)? = nil) {
        run(.terminate(deviceId, pid: pid), completion: completion)
    }
    
    static func openURL(_ deviceId: String, url: String, appID: String? = nil, options: [Launch.Option] = [], completion: ((Result<Data, CommandLineError>) -> Void)? = nil) {
        run(.openURL(deviceId, url: url, appBundleId: appID, options: options), completion: completion)
    }
    
    static func reboot (_ deviceId: String, completion: ((Result<Data, CommandLineError>) -> Void)? = nil) {
        run(.reboot(deviceId), completion: completion)
    }

    static func fetchDisplaySummary(_ deviceId: String, completion: @escaping (Result<String, DeviceCtl.Error>) -> Void) {
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-displays-\(UUID().uuidString).json")
        executeJSONValueOutput(.displays(deviceId, flags: [.jsonOutput(outputURL.path)]), outputURL: outputURL) { result in
            switch result {
            case .success(let json):
                completion(.success(parseDisplaySummary(from: json) ?? "Unknown"))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    static func fetchLockState(_ deviceId: String, completion: @escaping (Result<String, DeviceCtl.Error>) -> Void) {
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-lockstate-\(UUID().uuidString).json")
        executeJSONValueOutput(.lockState(deviceId, flags: [.jsonOutput(outputURL.path)]), outputURL: outputURL) { result in
            switch result {
            case .success(let json):
                completion(.success(parseLockState(from: json) ?? "Unknown"))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    // MARK: - Device controls

    /// Saves a PNG of the device's screen to `url`. `completion` is called on a background queue.
    static func takeScreenshot(_ deviceId: String, to url: URL, completion: @escaping (Result<URL, DeviceCtl.Error>) -> Void) {
        run(.screenshot(deviceId, destination: url.path)) { result in
            completion(result.map { _ in url })
        }
    }

    static func fetchAppearance(_ deviceId: String, completion: @escaping (Result<AppearanceInfo, DeviceCtl.Error>) -> Void) {
        fetchJSON(completion: completion) { .appearanceInfo(deviceId, flags: [.jsonOutput($0)]) }
    }

    static func setAppearance(_ deviceId: String, style: UserInterfaceStyle, completion: @escaping (Result<Void, DeviceCtl.Error>) -> Void) {
        run(.setAppearance(deviceId, style: style)) { completion($0.map { _ in () }) }
    }

    static func fetchOrientation(_ deviceId: String, completion: @escaping (Result<OrientationInfo, DeviceCtl.Error>) -> Void) {
        fetchJSON(completion: completion) { .orientationInfo(deviceId, flags: [.jsonOutput($0)]) }
    }

    static func setOrientation(_ deviceId: String, orientation: Orientation, completion: @escaping (Result<Void, DeviceCtl.Error>) -> Void) {
        run(.setOrientation(deviceId, orientation: orientation)) { completion($0.map { _ in () }) }
    }

    static func rotate(_ deviceId: String, direction: RotationDirection, completion: @escaping (Result<Void, DeviceCtl.Error>) -> Void) {
        run(.rotate(deviceId, direction: direction)) { completion($0.map { _ in () }) }
    }

    static func setLocation(_ deviceId: String, latitude: Double, longitude: Double, completion: @escaping (Result<Void, DeviceCtl.Error>) -> Void) {
        run(.setLocation(deviceId, latitude: latitude, longitude: longitude)) { completion($0.map { _ in () }) }
    }

    static func clearLocation(_ deviceId: String, completion: @escaping (Result<Void, DeviceCtl.Error>) -> Void) {
        run(.clearLocation(deviceId)) { completion($0.map { _ in () }) }
    }

    /// Copies the Mac's clipboard to the device's.
    static func sendPasteboard(_ deviceId: String, completion: @escaping (Result<Void, DeviceCtl.Error>) -> Void) {
        run(.sendPasteboard(deviceId)) { completion($0.map { _ in () }) }
    }

    /// Copies the device's clipboard to the Mac's, replacing what was there.
    static func fetchPasteboard(_ deviceId: String, completion: @escaping (Result<Void, DeviceCtl.Error>) -> Void) {
        run(.fetchPasteboard(deviceId)) { completion($0.map { _ in () }) }
    }

    // MARK: - Processes

    /// Lists every process running on the device. `completion` is called on a background queue.
    static func fetchProcesses(_ deviceId: String, completion: @escaping (Result<[Process], DeviceCtl.Error>) -> Void) {
        fetchJSON(completion: { (result: Result<RunningProcesses, DeviceCtl.Error>) in
            completion(result.map(\.runningProcesses))
        }, command: { .listProcesses(deviceId, flags: [.jsonOutput($0)]) })
    }

    /// Asks a process to quit, or with `force` kills it without giving it the chance to clean up.
    static func terminateProcess(_ deviceId: String, pid: Int, force: Bool, completion: @escaping (Result<Void, DeviceCtl.Error>) -> Void) {
        run(.terminate(deviceId, pid: pid, options: force ? [.forceKill] : [])) { completion($0.map { _ in () }) }
    }

    /// Runs a command that writes JSON to a temporary file and decodes the payload inside its `result`.
    /// `completion` is called on a background queue.
    private static func fetchJSON<Payload: Decodable>(completion: @escaping (Result<Payload, DeviceCtl.Error>) -> Void, command: (_ outputPath: String) -> Command) {
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-\(UUID().uuidString).json")

        run(command(outputURL.path)) { result in
            defer { try? FileManager.default.removeItem(at: outputURL) }

            switch result {
            case .success:
                do {
                    let envelope = try JSONDecoder().decode(ResultEnvelope<Payload>.self, from: Data(contentsOf: outputURL))
                    completion(.success(envelope.result))
                } catch {
                    completion(.failure(.unknown(error)))
                }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    static func registerLoggingProfile(completion: ((Result<Data, CommandLineError>) -> Void)? = nil) {
        run(.registerLoggingProfile(), completion: completion)
    }

    static func gatherSysdiagnose(_ deviceId: String, destination: String, gatherFullLogs: Bool = false, completion: ((Result<Data, CommandLineError>) -> Void)? = nil) {
        run(.sysdiagnose(deviceId, destination: destination, gatherFullLogs: gatherFullLogs), completion: completion)
    }

    static func postNotifications(_ deviceId: String, names: [String], completion: ((Result<Data, CommandLineError>) -> Void)? = nil) {
        run(.postNotifications(deviceId, names: names), completion: completion)
    }

    static func observeNotifications(_ deviceId: String, names: [String], sessionTimeout: Int = 15, timeout: Int = 20, completion: @escaping (Result<String, DeviceCtl.Error>) -> Void) {
        executeText(.observeNotifications(deviceId, names: names, sessionTimeout: sessionTimeout, timeout: timeout)) { result in
            switch result {
            case .success(let output):
                completion(.success(output.trimmingCharacters(in: .whitespacesAndNewlines)))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }
    
    static func listProcesses(_ deviceId: String) -> AnyPublisher<DeviceCtl.ProcessesList, DeviceCtl.Error> {
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-processes-\(UUID().uuidString).json")
        return executeJSONOutput(.listProcesses(deviceId, flags: [.jsonOutput(outputURL.path)]), outputURL: outputURL)
    }
    
    /// Finds the PID of a running app by matching bundle identifier to process executable path
    static func findPid(for bundleId: String, on deviceId: String) -> AnyPublisher<Int?, DeviceCtl.Error> {
        Publishers.Zip(
            listApplications(deviceId, includeAllApps: true),
            listProcesses(deviceId)
        )
        .map { (appsList, processesList) -> Int? in
            // Find the app with matching bundle identifier
            guard let app = appsList.apps.first(where: { $0.bundleIdentifier == bundleId }) else {
                return nil
            }
            
            // Find the process with matching container ID
            guard let appContainerId = app.appContainerId else {
                return nil
            }
            
            let matchingProcess = processesList.processes.first { process in
                process.appContainerId == appContainerId
            }
            
            return matchingProcess?.processIdentifier
        }
        .eraseToAnyPublisher()
    }
    
    /// Lists one folder of a file domain or, with `recursive`, everything below it.
    ///
    /// devicectl reports paths relative to the folder that was listed. The paths returned here are
    /// always relative to the domain root, so they can be passed straight back to other file commands.
    static func listFiles(_ deviceId: String, domain: FileDomain, subdirectory: String = "", recursive: Bool = false) -> AnyPublisher<[AppFile], DeviceCtl.Error> {
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-files-\(UUID().uuidString).json")
        let directory = normalizeRemotePath(subdirectory) ?? ""
        var flags: [Flag] = [.jsonOutput(outputURL.path)]

        if recursive == false {
            flags.append(.noRecurse)
        }

        let list: AnyPublisher<ApplicationFilesList, DeviceCtl.Error> = executeJSONOutput(.listFiles(deviceId, domain: domain, subdirectory: directory, flags: flags), outputURL: outputURL)

        return list
            .map { $0.appFiles.map { $0.relocated(under: directory) } }
            .eraseToAnyPublisher()
    }

    /// Uploads files and folders into `directory` with one devicectl call. Items with the same name are
    /// overwritten (files) or merged into (folders). `completion` is called on a background queue.
    @discardableResult
    static func uploadItems(_ deviceId: String, domain: FileDomain, sourceURLs: [URL], directory: String, completion: @escaping (Result<Void, DeviceCtl.Error>) -> Void) -> Cancellation {
        let cancellation = Cancellation()

        guard sourceURLs.isNotEmpty else {
            completion(.success(()))
            return cancellation
        }

        let command = Command.upload(deviceId, domain: domain, sourceURLs: sourceURLs, directory: normalizeRemotePath(directory) ?? "")
        let handle = DeviceCtlRunner.shared.run(launchPath, arguments: command.arguments, environmentOverrides: command.environmentOverrides, timeout: defaultTimeout(for: command)) { result in
            completion(result.map { _ in () })
        }

        cancellation.track(handle)
        return cancellation
    }

    /// An item to download: its path in the domain and whether it is a folder.
    typealias DownloadItem = (path: String, isDirectory: Bool)

    /// Downloads files and folders into `destinationDirectory`, one devicectl call per item because
    /// `copy from` accepts a single source. Nothing on the Mac is overwritten: an item whose name is
    /// taken is saved as "name 2", "name 3" and so on. `progress` reports how many items are done.
    /// Both callbacks are called on a background queue.
    @discardableResult
    static func downloadItems(_ deviceId: String, domain: FileDomain, items: [DownloadItem], destinationDirectory: URL, progress: @escaping (Int) -> Void, completion: @escaping (Result<[URL], DeviceCtl.Error>) -> Void) -> Cancellation {
        let cancellation = Cancellation()

        DispatchQueue.global(qos: .userInitiated).async {
            var downloadedURLs: [URL] = []

            for (index, item) in items.enumerated() {
                guard cancellation.isCancelled == false else {
                    completion(.failure(.cancelled))
                    return
                }

                let name = URL(fileURLWithPath: item.path).lastPathComponent
                let destinationURL = availableURL(forItemNamed: name, in: destinationDirectory)
                var result = runFileCommand(.copyFrom(deviceId, domain: domain, source: item.path, destination: destinationURL.path), cancellation: cancellation)

                // devicectl fails to copy a folder with nothing in it ("no such file"). Make the empty folder here instead.
                if case .failure(let error) = result, error.isCancellation == false, item.isDirectory, folderIsEmpty(deviceId, domain: domain, path: item.path) {
                    do {
                        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
                        result = .success(Data())
                    } catch {
                        result = .failure(.unknown(error))
                    }
                }

                switch result {
                case .success:
                    downloadedURLs.append(destinationURL)
                    progress(index + 1)
                case .failure(let error):
                    completion(.failure(error))
                    return
                }
            }

            completion(.success(downloadedURLs))
        }

        return cancellation
    }

    /// Whether the folder at `path` lists successfully and has nothing in it. Only meaningful for a path
    /// known to be a folder: devicectl also returns an empty listing when asked to list a file.
    private static func folderIsEmpty(_ deviceId: String, domain: FileDomain, path: String) -> Bool {
        guard case .success(let files) = listFilesNow(deviceId, domain: domain, subdirectory: path, recursive: false) else {
            return false
        }

        return files.isEmpty
    }

    /// Lists a folder and blocks until the listing is in. For code that is already on a background queue;
    /// never call it on the main thread. Paths in the result are relative to the domain root.
    static func listFilesNow(_ deviceId: String, domain: FileDomain, subdirectory: String, recursive: Bool, cancellation: Cancellation? = nil) -> Result<[AppFile], DeviceCtl.Error> {
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-files-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: outputURL) }

        let directory = normalizeRemotePath(subdirectory) ?? ""
        var flags: [Flag] = [.jsonOutput(outputURL.path)]

        if recursive == false {
            flags.append(.noRecurse)
        }

        switch runFileCommand(.listFiles(deviceId, domain: domain, subdirectory: directory, flags: flags), cancellation: cancellation) {
        case .success:
            do {
                let list = try JSONDecoder().decode(ApplicationFilesList.self, from: Data(contentsOf: outputURL))
                return .success(list.appFiles.map { $0.relocated(under: directory) })
            } catch {
                return .failure(.unknown(error))
            }
        case .failure(let error):
            return .failure(error)
        }
    }

    /// Returns a URL in `directory` that nothing occupies yet, adding " 2", " 3"… before the extension when needed.
    static func availableURL(forItemNamed name: String, in directory: URL) -> URL {
        let fileManager = FileManager.default
        let preferredURL = directory.appendingPathComponent(name)

        guard fileManager.fileExists(atPath: preferredURL.path) else {
            return preferredURL
        }

        let pathExtension = preferredURL.pathExtension
        let baseName = preferredURL.deletingPathExtension().lastPathComponent

        for suffix in 2...10_000 {
            let candidateName = pathExtension.isEmpty ? "\(baseName) \(suffix)" : "\(baseName) \(suffix).\(pathExtension)"
            let candidateURL = directory.appendingPathComponent(candidateName)

            if fileManager.fileExists(atPath: candidateURL.path) == false {
                return candidateURL
            }
        }

        return directory.appendingPathComponent("\(UUID().uuidString)-\(name)")
    }

    /// Runs a command that writes its result to `outputURL` and decodes it. The command starts when the
    /// publisher is subscribed to, and cancelling the subscription stops the devicectl process.
    private static func executeJSONOutput<T: Decodable>(_ command: Command, outputURL: URL) -> AnyPublisher<T, DeviceCtl.Error> {
        let cancellation = Cancellation()

        return Deferred {
            Future<Data, DeviceCtl.Error> { promise in
                let handle = run(command) { result in
                    switch result {
                    case .success:
                        do {
                            promise(.success(try Data(contentsOf: outputURL)))
                        } catch {
                            promise(.failure(.unknown(error)))
                        }
                    case .failure(let error):
                        promise(.failure(error))
                    }
                }

                cancellation.track(handle)
            }
        }
        .handleEvents(
            receiveCompletion: { _ in try? FileManager.default.removeItem(at: outputURL) },
            receiveCancel: {
                cancellation.cancel()
                try? FileManager.default.removeItem(at: outputURL)
            }
        )
        .tryMap { data -> T in
            try JSONDecoder().decode(T.self, from: data)
        }
        .mapError { error in
            if let cmd = error as? CommandLineError { return cmd }
            return .unknown(error)
        }
        .eraseToAnyPublisher()
    }

    private static func executeJSONValueOutput(_ command: Command, outputURL: URL, completion: @escaping (Result<Any, DeviceCtl.Error>) -> Void) {
        run(command) { result in
            defer {
                try? FileManager.default.removeItem(at: outputURL)
            }

            switch result {
            case .success:
                do {
                    let data = try Data(contentsOf: outputURL)
                    let json = try JSONSerialization.jsonObject(with: data)
                    completion(.success(json))
                } catch {
                    completion(.failure(.unknown(error)))
                }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    private static func executeText(_ command: Command, completion: @escaping (Result<String, DeviceCtl.Error>) -> Void) {
        run(command) { result in
            switch result {
            case .success(let data):
                let output = String(data: data, encoding: .utf8) ?? ""
                completion(.success(output))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    /// Runs a file transfer command and blocks the calling (background) thread until it finishes, times out or is cancelled.
    private static func runFileCommand(_ command: Command, cancellation: Cancellation? = nil) -> Result<Data, DeviceCtl.Error> {
        DeviceCtlRunner.shared.runAndWait(launchPath, arguments: command.arguments, environmentOverrides: command.environmentOverrides, timeout: defaultTimeout(for: command), cancellation: cancellation)
    }

    /// Runs a devicectl command without blocking a thread while it runs. Every command gets a deadline,
    /// because devicectl has no timeout of its own and can wait forever on a device that is locked,
    /// asleep, mid-reconnect, or showing a Trust prompt.
    @discardableResult
    private static func run(_ command: Command, timeout: TimeInterval? = nil, completion: ((Result<Data, CommandLineError>) -> Void)? = nil) -> DeviceCtlRunner.Handle {
        DeviceCtlRunner.shared.run(launchPath, arguments: command.arguments, environmentOverrides: command.environmentOverrides, timeout: timeout ?? defaultTimeout(for: command)) { result in
            completion?(result)
        }
    }

    /// How long a command may run before it is stopped. `nil` means no limit, for commands that are
    /// meant to wait (attached console sessions, or ones that pass devicectl's own `--timeout`).
    static func defaultTimeout(for command: Command) -> TimeInterval? {
        let arguments = command.arguments

        if arguments.contains("--console") || arguments.contains("--timeout") {
            return nil
        }

        if arguments.contains("sysdiagnose") {
            return 30 * 60
        }

        if arguments.contains("copy") {
            // Generous, because stopping devicectl doesn't stop a copy that is under way: a deadline that
            // fires on a slow but healthy transfer would report a failure for something that then succeeds.
            return 60 * 60
        }

        if arguments.contains("install") {
            return 15 * 60
        }

        if arguments.contains("pair") {
            // Pairing waits for someone to tap Trust on the device.
            return 2 * 60
        }

        return 45
    }

    static func normalizeRemotePath(_ path: String) -> String? {
        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/").union(.whitespacesAndNewlines))
        return trimmedPath.isEmpty ? nil : trimmedPath
    }

    private static func parseDisplaySummary(from json: Any) -> String? {
        let displayNode = findValue(in: json) { key in
            let normalizedKey = key.lowercased()
            return normalizedKey == "displays" || normalizedKey.contains("display")
        }

        if let displays = displayNode as? [Any], let firstDisplay = displays.first {
            return formatDisplay(firstDisplay)
        }

        return formatDisplay(json)
    }

    private static func formatDisplay(_ value: Any) -> String? {
        let width = integerValue(findValue(in: value) { $0.lowercased().contains("width") })
        let height = integerValue(findValue(in: value) { $0.lowercased().contains("height") })
        let scaleNumber = numberValue(findValue(in: value) { $0.lowercased() == "scale" || $0.lowercased().contains("scalefactor") })

        var parts: [String] = []

        if let width, let height {
            parts.append("\(width) × \(height)")
        }

        if let scaleNumber {
            let scaleText = scaleNumber == floor(scaleNumber) ? String(Int(scaleNumber)) : String(scaleNumber)
            parts.append("@\(scaleText)x")
        }

        if parts.isNotEmpty {
            return parts.joined(separator: " ")
        }

        return stringValue(findValue(in: value) { $0.lowercased().contains("display") })
    }

    private static func parseLockState(from json: Any) -> String? {
        if let isLocked = boolValue(findValue(in: json) { key in
            let normalizedKey = key.lowercased()
            return normalizedKey == "islocked" || normalizedKey == "locked"
        }) {
            return isLocked ? "Locked" : "Unlocked"
        }

        if let lockString = stringValue(findValue(in: json) { $0.lowercased().contains("lock") }) {
            return lockString.replacingOccurrences(of: "_", with: " ").capitalized
        }

        return nil
    }

    private static func findValue(in value: Any, matchingKey: (String) -> Bool) -> Any? {
        if let dictionary = value as? [String: Any] {
            for (key, nestedValue) in dictionary {
                if matchingKey(key) {
                    return nestedValue
                }

                if let result = findValue(in: nestedValue, matchingKey: matchingKey) {
                    return result
                }
            }
        }

        if let array = value as? [Any] {
            for nestedValue in array {
                if let result = findValue(in: nestedValue, matchingKey: matchingKey) {
                    return result
                }
            }
        }

        return nil
    }

    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let string as String:
            return string
        case let number as NSNumber:
            return number.stringValue
        default:
            return nil
        }
    }

    private static func integerValue(_ value: Any?) -> Int? {
        switch value {
        case let number as NSNumber:
            return number.intValue
        case let string as String:
            return Int(string)
        default:
            return nil
        }
    }

    private static func numberValue(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber:
            return number.doubleValue
        case let string as String:
            return Double(string)
        default:
            return nil
        }
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        switch value {
        case let bool as Bool:
            return bool
        case let number as NSNumber:
            return number.boolValue
        case let string as String:
            switch string.lowercased() {
            case "true", "yes", "locked", "on":
                return true
            case "false", "no", "unlocked", "off":
                return false
            default:
                return nil
            }
        default:
            return nil
        }
    }
}

extension DeviceCtl {
    /// Stops a running devicectl command and keeps the next one in a sequence from starting.
    /// Safe to call from any thread, and more than once.
    ///
    /// For file transfers this only stops waiting. The device service carries on with a copy that has
    /// started after devicectl exits, whether it is interrupted or terminated (verified with Xcode 26.2).
    final class Cancellation {
        private let lock = NSLock()
        private var cancelled = false
        private var currentHandle: DeviceCtlRunner.Handle?

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let handle = currentHandle
            currentHandle = nil
            lock.unlock()

            handle?.cancel()
        }

        /// Ties the command that is currently running to this cancellation. If `cancel()` was already called, the command is stopped right away.
        func track(_ handle: DeviceCtlRunner.Handle) {
            lock.lock()
            let alreadyCancelled = cancelled

            if alreadyCancelled == false {
                currentHandle = handle
            }

            lock.unlock()

            if alreadyCancelled {
                handle.cancel()
            }
        }
    }
}

extension CommandLineError {
    /// The error a command completes with when it is cancelled.
    static var cancelled: CommandLineError {
        .unknown(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: [NSLocalizedDescriptionKey: "Cancelled."]))
    }

    var isCancellation: Bool {
        guard case .unknown(let error) = self else { return false }
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
    }
}

/// Runs `devicectl` processes with a deadline. Both output pipes are read as data arrives, so a chatty
/// command can't fill a pipe and deadlock. Running processes are tracked so they can be stopped when
/// Control Room quits instead of being left behind.
final class DeviceCtlRunner {
    static let shared = DeviceCtlRunner()

    private let lock = NSLock()
    private var runningProcesses = Set<Process>()

    private init() {
        // Writing to the standard input of a command that has already exited must not kill the app.
        signal(SIGPIPE, SIG_IGN)

        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.terminateAll()
        }
    }

    /// A running command. `cancel()` stops the process and completes the command with `CommandLineError.cancelled`.
    final class Handle {
        private let lock = NSLock()
        private var cancelAction: (() -> Void)?

        fileprivate func setCancelAction(_ action: @escaping () -> Void) {
            lock.lock()
            cancelAction = action
            lock.unlock()
        }

        func cancel() {
            lock.lock()
            let action = cancelAction
            cancelAction = nil
            lock.unlock()

            action?()
        }
    }

    /// Starts the command and calls `completion` once, on a background queue, when it exits, times out or is cancelled.
    ///
    /// `input` is written to the command's standard input, which is then closed. With `mergesErrorOutput`
    /// the command's error output is captured together with its standard output, in the order written.
    @discardableResult
    func run(_ launchPath: String, arguments: [String], environmentOverrides: [String: String]?, timeout: TimeInterval?, input: Data? = nil, mergesErrorOutput: Bool = false, completion: @escaping (Result<Data, CommandLineError>) -> Void) -> Handle {
        let handle = Handle()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: launchPath)
        task.arguments = arguments

        let stdin = input == nil ? nil : Pipe()

        if let stdin {
            task.standardInput = stdin
        } else {
            task.standardInput = FileHandle.nullDevice
        }

        var environment = ProcessInfo.processInfo.environment

        // An app launched from Finder has no locale set, and devicectl then prints "couldn?t" for "couldn’t".
        if environment["LANG"] == nil, environment["LC_ALL"] == nil {
            environment["LANG"] = "en_US.UTF-8"
        }

        if let environmentOverrides {
            environment.merge(environmentOverrides) { _, new in new }
        }

        task.environment = environment

        let stdout = Pipe()
        let stderr = Pipe()
        task.standardOutput = stdout
        task.standardError = mergesErrorOutput ? stdout : stderr

        let output = OutputCollector()
        let group = DispatchGroup()
        let streams: [(Pipe, OutputCollector.Stream)] = mergesErrorOutput ? [(stdout, .stdout)] : [(stdout, .stdout), (stderr, .stderr)]

        for (pipe, stream) in streams {
            group.enter()
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData

                if data.isEmpty {
                    handle.readabilityHandler = nil
                    if output.close(stream) {
                        group.leave()
                    }
                } else {
                    output.append(data, to: stream)
                }
            }
        }

        group.enter()
        task.terminationHandler = { _ in group.leave() }

        do {
            try task.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            _ = output.finish()
            completion(.failure(.unknown(error)))
            return handle
        }

        track(task)

        if let stdin, let input {
            DispatchQueue.global(qos: .utility).async {
                // Throws instead of crashing if the command has already exited.
                try? stdin.fileHandleForWriting.write(contentsOf: input)
                try? stdin.fileHandleForWriting.close()
            }
        }

        handle.setCancelAction { [self] in
            guard output.finish() else { return }

            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            stop(task)
            untrack(task)
            completion(.failure(.cancelled))
        }

        group.notify(queue: .global(qos: .userInitiated)) { [self] in
            guard output.finish() else { return }
            untrack(task)

            if task.terminationStatus == 0 {
                completion(.success(output.data(for: .stdout)))
            } else {
                completion(.failure(Self.failure(status: task.terminationStatus, stderr: output.data(for: .stderr), stdout: output.data(for: .stdout))))
            }
        }

        guard let timeout else { return handle }

        // Same priority as the queues that block on a command, so a waiting thread is never held up by a lower-priority one.
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) { [self] in
            guard output.finish() else { return }

            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            stop(task)
            untrack(task)

            let seconds = Int(timeout)
            let toolName = launchPath.hasSuffix("/xcrun") ? (arguments.first ?? "xcrun") : URL(fileURLWithPath: launchPath).lastPathComponent
            let message = "\(toolName) did not respond within \(seconds) seconds and was stopped. Check that the device is unlocked, connected and trusts this Mac."
            completion(.failure(.unknown(NSError(domain: "DeviceCtl", code: Int(ETIMEDOUT), userInfo: [NSLocalizedDescriptionKey: message]))))
        }

        return handle
    }

    /// Blocking variant for code that is already on a background queue. Never call this on the main thread.
    func runAndWait(_ launchPath: String, arguments: [String], environmentOverrides: [String: String]?, timeout: TimeInterval?, input: Data? = nil, mergesErrorOutput: Bool = false, cancellation: DeviceCtl.Cancellation? = nil) -> Result<Data, CommandLineError> {
        let finished = DispatchSemaphore(value: 0)
        var result: Result<Data, CommandLineError> = .failure(.missingOutput)

        let handle = run(launchPath, arguments: arguments, environmentOverrides: environmentOverrides, timeout: timeout, input: input, mergesErrorOutput: mergesErrorOutput) {
            result = $0
            finished.signal()
        }

        cancellation?.track(handle)
        finished.wait()
        return result
    }

    /// Stops every devicectl process that is still running. Called when the app quits.
    func terminateAll() {
        lock.lock()
        let processes = runningProcesses
        runningProcesses.removeAll()
        lock.unlock()

        processes.forEach { $0.terminate() }
    }

    private func stop(_ task: Process) {
        guard task.isRunning else { return }
        task.terminate()

        let pid = task.processIdentifier
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
            if task.isRunning {
                kill(pid, SIGKILL)
            }
        }
    }

    private func track(_ task: Process) {
        lock.lock()
        runningProcesses.insert(task)
        lock.unlock()
    }

    private func untrack(_ task: Process) {
        lock.lock()
        runningProcesses.remove(task)
        lock.unlock()
    }

    /// Turns a non-zero exit into an error whose description is devicectl's own error line.
    private static func failure(status: Int32, stderr: Data, stdout: Data) -> CommandLineError {
        let output = stderr.isEmpty ? stdout : stderr
        let text = String(data: output, encoding: .utf8) ?? ""
        let firstLine = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.isEmpty == false }
            .map { $0.hasPrefix("ERROR: ") ? String($0.dropFirst("ERROR: ".count)) : $0 }

        // devicectl often leads with Cocoa's generic "The operation couldn’t be completed." and puts the real reason below it.
        let debugPrefix = "NSDebugDescription = "
        let debugDescription = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix(debugPrefix) }
            .map { String($0.dropFirst(debugPrefix.count)) }

        let isGeneric = firstLine?.hasPrefix("The operation couldn") ?? true
        let description = (isGeneric ? debugDescription : nil) ?? firstLine ?? "devicectl failed with exit status \(status)."
        return .unknown(NSError(domain: "DeviceCtl", code: Int(status), userInfo: [NSLocalizedDescriptionKey: description]))
    }
}

/// Thread-safe output buffers for one devicectl run, plus a flag so its completion fires only once.
private final class OutputCollector {
    enum Stream {
        case stdout
        case stderr
    }

    private let lock = NSLock()
    private var buffers: [Stream: Data] = [.stdout: Data(), .stderr: Data()]
    private var closedStreams = Set<Stream>()
    private var isFinished = false

    func append(_ data: Data, to stream: Stream) {
        lock.lock()
        buffers[stream, default: Data()].append(data)
        lock.unlock()
    }

    /// Returns true the first time a stream reaches end-of-file.
    func close(_ stream: Stream) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return closedStreams.insert(stream).inserted
    }

    /// Returns true for the first caller only: either normal completion or the timeout wins.
    func finish() -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard isFinished == false else { return false }
        isFinished = true
        return true
    }

    func data(for stream: Stream) -> Data {
        lock.lock()
        defer { lock.unlock() }
        return buffers[stream] ?? Data()
    }
}
