//
//  AppView.swift
//  ControlRoom
//
//  Created by Paul Hudson on 12/02/2020.
//  Copyright © 2020 Paul Hudson. All rights reserved.
//

import SwiftUI
import Combine
import AppKit

/// Controls features relating to one specific app.
struct DeviceAppView: View {
    @EnvironmentObject var preferences: Preferences
    @EnvironmentObject var deepLinks: DeepLinksController

    @AppStorage("CRApps_ShowSystemApps") private var shouldShowSystemApps = true
    @AppStorage("CRApps_LastBundleID") private var lastBundleID = ""
    @AppStorage("CRApps_LastOpenURL") private var lastOpenURL = ""
    @AppStorage("CRApps_RestartBeforeOpenURL") private var shouldRestartAppBeforeOpeningURL = false
    @State private var applications: [Application] = []
    @State private var allApplications: [Application] = []
    @State private var appsCancellable: AnyCancellable?
    @State private var filesCancellable: AnyCancellable?
    @State private var cancellables = Set<AnyCancellable>()
    @State private var appFiles: [DeviceCtl.AppFile] = []
    @State private var directoryEntriesByPath: [String: [ExplorerEntry]] = [:]
    @State private var currentDirectory = ""
    @State private var selectedFilePaths = Set<String>()
    @State private var explorerMessage = ""
    @State private var currentAppIcon: NSImage?
    @State private var isLoadingFiles = false
    @State private var canDisplayFiles = false
    @State private var isPerformingFileOperation = false
    @State private var fileOperationCompletedCount = 0
    @State private var fileOperationTotalCount = 0
    @State private var fileOperationVerb = ""
    @State private var shouldShowDeleteFilesConfirmation = false

    let device: DeviceCtl.Device

    /// The selected application we want to manipulate.
    private var selectedApplication: Application {
        applications.first(where: { $0.bundleIdentifier == lastBundleID })
            ?? .default
    }

    private var visibleApplications: [Application] {
        applications
            .filter { $0.type == .user || $0.isFilesApp || shouldShowSystemApps }
            .sorted()
    }

    private var currentApplication: Application {
        visibleApplications.first(where: { $0.bundleIdentifier == lastBundleID }) ?? .default
    }

    private var isApplicationSelected: Bool {
        currentApplication.bundleIdentifier.isNotEmpty
    }

    private var supportsFileOperations: Bool {
        currentApplication.type == .user || currentApplication.isFilesApp
    }

    private var uploadDestinationPath: String? {
        if currentDirectory.isNotEmpty {
            return currentDirectory
        }

        if appFiles.contains(where: { $0.relativePath == "Documents" && $0.isDirectory }) {
            return "Documents"
        }

        return nil
    }

    private var fileOperationsDisabledReason: String {
        "Can’t read this app’s data container. Is this a development build or the Files app?"
    }

    private var shouldShowFileExplorer: Bool {
        isApplicationSelected && supportsFileOperations && canDisplayFiles
    }

    private var explorerEntries: [ExplorerEntry] {
        directoryEntriesByPath[currentDirectory] ?? []
    }

    private var selectedExplorerEntries: [ExplorerEntry] {
        explorerEntries.filter { selectedFilePaths.contains($0.id) }
    }

    private var displayedDirectory: String {
        currentDirectory.isEmpty ? "/" : "/" + currentDirectory
    }

    /// The current permission option the user has selected to grant, reset, or revoke.
    @State private var resetPermission: SimCtl.Privacy.Permission = .all

    /// If true shows the uninstall confirmation alert.
    @State private var shouldShowUninstallConfirmationAlert: Bool = false

    init(device: DeviceCtl.Device) {
        self.device = device
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                applicationSection
                filesSection
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .tabItem() {
            Text("App")
        }
        .onAppear() {
            loadApplications()
        }
        .onChange(of: shouldShowSystemApps) { _ in
            loadApplications()
        }
        .onChange(of: lastBundleID) { _ in
            currentDirectory = ""
            selectedFilePaths.removeAll()
            loadCurrentAppIcon()
            refreshFiles()
        }
        .onReceive(NotificationCenter.default.publisher(for: .deviceAppInstallDidFinish)) { notification in
            guard let installedDeviceID = notification.object as? String, installedDeviceID == device.udid else { return }
            let previousBundleIDs = Set(applications.map(\.bundleIdentifier))
            let preferredBundleID = notification.userInfo?[DeviceAppInstallNotification.bundleIdentifierKey] as? String
            loadApplications(preferredBundleID: preferredBundleID, previousBundleIDs: previousBundleIDs)
        }
        .alert(isPresented: $shouldShowUninstallConfirmationAlert) {
            Alert(title: Text("Are you sure you want to permanently delete \(currentApplication.displayName)"),
                  message: Text("You can’t undo this action."),
                  primaryButton: .destructive(Text("Delete the app"), action: uninstallApp),
                  secondaryButton: .default(Text("Cancel")))
        }
        .alert("Delete selected items?", isPresented: $shouldShowDeleteFilesConfirmation) {
            Button("Delete", role: .destructive, action: deleteSelectedFiles)
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(selectedExplorerEntries.map(\.name).joined(separator: ", "))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var applicationSection: some View {
        GroupBox {
            applicationPickerRow
            applicationSummaryRow
            applicationDeepLinkRow
        }
    }

    private var applicationPickerRow: some View {
        HStack {
            Picker("Application:", selection: $lastBundleID) {
                ForEach(visibleApplications, id: \.bundleIdentifier) { application in
                    Text("\(application.displayName) – \(application.bundleIdentifier)")
                        .tag(application.bundleIdentifier)
                }
            }
            .pickerStyle(.menu)

            Toggle("Show system apps", isOn: $shouldShowSystemApps)
        }
    }

    private var applicationSummaryRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            AppSummaryView(application: currentApplication, iconOverride: currentAppIcon)

            HStack {
                Button("Launch", action: launchApp)
                Button("Terminate", action: terminateApp)
            }

            HStack {
                Button("Restart", action: restartApp)
                Button("Uninstall", action: confirmDeleteApp)
            }
            .disabled(currentApplication == .default)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var applicationDeepLinkRow: some View {
        VStack(alignment: .leading, spacing: 10) {

            VStack(alignment: .leading, spacing: 8) {
                TextField("Open URL:", text: $lastOpenURL, prompt: Text("Enter the URL or deep link you want to open"))
                HStack {
                    Button("Open in App", action: openURLInSelectedApp)
                        .disabled(!isApplicationSelected || lastOpenURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Open in Safari", action: openURLInSafari)
                        .disabled(lastOpenURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Menu("Saved Links") {
                        ForEach(deepLinks.links) { link in
                            Menu(link.name) {
                                Button("Open in App") { openInSelectedApp(link) }
                                    .disabled(!isApplicationSelected)
                                Button("Open in Safari") { openInSafari(link) }
                            }
                        }

                        if deepLinks.links.isEmpty == false {
                            Divider()
                        }

                        Button("Customize…") {
                            UIState.shared.currentSheet = .deepLinkEditor
                        }
                    }
                }
            }

            Toggle("Restart app first", isOn: $shouldRestartAppBeforeOpeningURL)
                .disabled(!isApplicationSelected)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filesSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                if shouldShowFileExplorer {
                    filesToolbarRow

                    if explorerMessage.isNotEmpty {
                        Text(explorerMessage)
                            .foregroundColor(.secondary)
                            .font(.caption)
                    }

                    if isPerformingFileOperation, fileOperationTotalCount > 0 {
                        fileOperationProgressView
                    }

                    filesContentView
                } else {
                    filesUnavailableView
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Files", systemImage: "folder")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filesToolbarRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Current folder:")
                    .foregroundColor(.secondary)
                Text(displayedDirectory)
                    .textSelection(.enabled)
            }
            HStack {
                Button("Go Up One Level", action: navigateUp)
                    .disabled(currentDirectory.isEmpty || isLoadingFiles || isPerformingFileOperation || !supportsFileOperations)
                Button("Refresh Files", action: refreshFiles)
                    .disabled(!isApplicationSelected || isLoadingFiles || isPerformingFileOperation)
            }
            HStack {
                Button("Add File to iPad", action: uploadFiles)
                    .disabled(!isApplicationSelected || isLoadingFiles || isPerformingFileOperation || !supportsFileOperations || uploadDestinationPath == nil)
                Button("Add File to Mac", action: downloadSelectedFiles)
                    .disabled(selectedExplorerEntries.isEmpty || isLoadingFiles || isPerformingFileOperation || !supportsFileOperations)
                Button("Delete", role: .destructive, action: confirmDeleteFiles)
                    .disabled(selectedExplorerEntries.isEmpty || isLoadingFiles || isPerformingFileOperation || !supportsFileOperations)
            }
        }
    }

    private var fileOperationProgressView: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: Double(fileOperationCompletedCount), total: Double(fileOperationTotalCount))
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("\(fileOperationVerb) \(fileOperationCompletedCount) of \(fileOperationTotalCount) item\(fileOperationTotalCount == 1 ? "" : "s")…")
                .foregroundColor(.secondary)
                .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var filesContentView: some View {
        if shouldShowFileExplorer {
            Table(explorerEntries, selection: $selectedFilePaths) {
                TableColumn("Name", content: nameCell)
                TableColumn("Size", content: sizeCell)
                TableColumn("Modified", content: modifiedCell)
            }
            .frame(minHeight: 300)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var filesUnavailableView: some View {
        if isLoadingFiles {
            Text("Checking whether this app exposes a readable data container…")
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if isApplicationSelected {
            Label(fileOperationsDisabledReason, systemImage: "questionmark.folder")
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("Select an app to browse its data container.")
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func nameCell(for entry: ExplorerEntry) -> some View {
        HStack(spacing: 8) {
            Image(systemName: entry.isDirectory ? "folder.fill" : "doc")
                .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
            Text(entry.name)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            open(entry)
        }
    }

    private func sizeCell(for entry: ExplorerEntry) -> some View {
        Text(entry.sizeText)
            .foregroundColor(.secondary)
    }

    private func modifiedCell(for entry: ExplorerEntry) -> some View {
        Text(entry.modifiedText)
            .foregroundColor(.secondary)
    }

    /// Launches the currently selected app.
    func launchApp() {
        DeviceCtl.launch(device.udid, appID: lastBundleID)
    }

    func openURLInSelectedApp() {
        let trimmedURL = lastOpenURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedURL.isNotEmpty, isApplicationSelected else { return }

        var options: [DeviceCtl.Launch.Option] = []

        if shouldRestartAppBeforeOpeningURL {
            options.append(.terminateExisting)
        }

        DeviceCtl.openURL(device.udid, url: trimmedURL, appID: lastBundleID, options: options)
    }

    func openURLInSafari() {
        let trimmedURL = lastOpenURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedURL.isNotEmpty else { return }

        DeviceCtl.openURL(device.udid, url: trimmedURL)
    }

    func openInSelectedApp(_ link: DeepLink) {
        lastOpenURL = link.url.absoluteString
        openURLInSelectedApp()
    }

    func openInSafari(_ link: DeepLink) {
        lastOpenURL = link.url.absoluteString
        openURLInSafari()
    }

    /// Terminates the currently selected app.
    func terminateApp() {
        DeviceCtl.findPid(for: lastBundleID, on: device.udid)
            .sink(receiveCompletion: { completion in
                if case .failure(let error) = completion {
                    print("❌ Failed to find PID for \(self.lastBundleID): \(error)")
                }
            }, receiveValue: { pid in
                guard let pid = pid else {
                    print("⚠️ No running process found for \(self.lastBundleID)")
                    return
                }
                print("🔪 Terminating process \(pid) for \(self.lastBundleID)")
                DeviceCtl.terminate(self.device.udid, pid: pid)
            })
            .store(in: &cancellables)
    }

    /// Terminates the currently selected app, then restarts it immediately.
    func restartApp() {
        DeviceCtl.findPid(for: lastBundleID, on: device.udid)
            .sink(receiveCompletion: { completion in
                if case .failure(let error) = completion {
                    print("❌ Failed to find PID for \(self.lastBundleID): \(error)")
                }
            }, receiveValue: { pid in
                guard let pid = pid else {
                    print("⚠️ No running process found for \(self.lastBundleID), launching instead")
                    self.launchApp()
                    return
                }
                print("🔄 Restarting process \(pid) for \(self.lastBundleID)")
                DeviceCtl.terminate(self.device.udid, pid: pid) { _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        self.launchApp()
                    }
                }
            })
            .store(in: &cancellables)
    }

    /// Reveals the app's container directory in Finder.
    func openDataFolder() {
        refreshFiles()
    }

    /// Shows a confirmation alert asking the user if they are sure they want to delete the selected app.
    func confirmDeleteApp() {
        shouldShowUninstallConfirmationAlert = true
    }

    /// Removes the identified app from the device.
    func uninstallApp() {
        DeviceCtl.uninstall(device.udid, appID: selectedApplication.bundleIdentifier)
    }

    /// Loads the list of applications from the device using devicectl.
    private func loadApplications(preferredBundleID: String? = nil, previousBundleIDs: Set<String>? = nil) {
        print("📱 Loading applications for device: \(device.udid)")
        appsCancellable = DeviceCtl.listApplications(device.udid, includeAllApps: shouldShowSystemApps)
            .catch { error -> Just<DeviceCtl.ApplicationsList> in
                print("⚠️ Error loading applications: \(error)")
                return Just(DeviceCtl.ApplicationsList(apps: []))
            }
            .map { appsList -> [Application] in
                let apps = appsList.apps.compactMap(Application.init)
                print("✅ Loaded \(apps.count) applications from devicectl")
                return apps
            }
            .receive(on: DispatchQueue.main)
            .sink(receiveCompletion: { completion in
                print("🏁 Applications load completed: \(completion)")
            }, receiveValue: { apps in
                print("📦 Received \(apps.count) applications in view")
                self.allApplications = apps
                self.applications = apps

                self.selectPreferredApplication(from: apps, preferredBundleID: preferredBundleID, previousBundleIDs: previousBundleIDs)
                self.loadCurrentAppIcon()

                self.refreshFiles()
            })
    }

    private func loadCurrentAppIcon() {
        guard currentApplication.bundleIdentifier.isNotEmpty else {
            currentAppIcon = nil
            return
        }

        currentAppIcon = nil
        DeviceCtl.fetchAppIcon(device.udid, appBundleId: currentApplication.bundleIdentifier) { image in
            guard self.currentApplication.bundleIdentifier == self.lastBundleID else { return }
            self.currentAppIcon = image
        }
    }

    private func selectPreferredApplication(from apps: [Application], preferredBundleID: String?, previousBundleIDs: Set<String>?) {
        if let preferredBundleID, apps.contains(where: { $0.bundleIdentifier == preferredBundleID }) {
            lastBundleID = preferredBundleID
            return
        }

        if let previousBundleIDs {
            let newApplications = apps.filter { !previousBundleIDs.contains($0.bundleIdentifier) }

            if newApplications.count == 1, let newApplication = newApplications.first {
                lastBundleID = newApplication.bundleIdentifier
                return
            }
        }

        if apps.contains(where: { $0.bundleIdentifier == lastBundleID }) {
            return
        }

        lastBundleID = apps.first?.bundleIdentifier ?? ""
    }

    private func refreshFiles() {
        filesCancellable?.cancel()
        selectedFilePaths.removeAll()
        appFiles = []
        directoryEntriesByPath = [:]
        canDisplayFiles = false

        guard selectedApplication.bundleIdentifier.isNotEmpty else {
            explorerMessage = ""
            return
        }

        guard supportsFileOperations else {
            explorerMessage = fileOperationsDisabledReason
            return
        }

        isLoadingFiles = true
        explorerMessage = "Checking app container…"

        filesCancellable = DeviceCtl.listApplicationFiles(device.udid, appBundleId: selectedApplication.bundleIdentifier)
            .receive(on: DispatchQueue.main)
            .sink(receiveCompletion: { completion in
                self.isLoadingFiles = false

                if case .failure(let error) = completion {
                    self.canDisplayFiles = false
                    self.appFiles = []
                    self.directoryEntriesByPath = [:]
                    self.explorerMessage = self.message(for: error)
                }
            }, receiveValue: { filesList in
                self.appFiles = filesList.appFiles
                self.directoryEntriesByPath = Self.makeDirectoryEntries(from: filesList.appFiles)
                self.canDisplayFiles = true
                self.updateExplorerMessageForCurrentDirectory()
            })
    }

    private func navigateUp() {
        guard currentDirectory.isNotEmpty else { return }

        let pathComponents = currentDirectory.split(separator: "/").dropLast()
        currentDirectory = pathComponents.joined(separator: "/")
        selectedFilePaths.removeAll()
        updateExplorerMessageForCurrentDirectory()
    }

    private func open(_ entry: ExplorerEntry) {
        guard entry.isDirectory else { return }
        currentDirectory = entry.id
        selectedFilePaths.removeAll()
        updateExplorerMessageForCurrentDirectory()
    }

    private func updateExplorerMessageForCurrentDirectory() {
        guard supportsFileOperations else {
            explorerMessage = fileOperationsDisabledReason
            return
        }

        explorerMessage = explorerEntries.isEmpty ? "This folder is empty." : ""
    }

    private func uploadFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = "Upload"

        guard panel.runModal() == .OK else { return }

        let urls = panel.urls
        guard urls.isNotEmpty else { return }
        guard let destinationPath = uploadDestinationPath else {
            explorerMessage = "Open a writable folder such as Documents before uploading."
            return
        }

        fileOperationVerb = "Uploading"
        fileOperationCompletedCount = 0
        fileOperationTotalCount = urls.count
        isPerformingFileOperation = true
        explorerMessage = "Uploading \(urls.count) item\(urls.count == 1 ? "" : "s")…"

        DeviceCtl.copyItemsToApplicationContainer(device.udid, appBundleId: selectedApplication.bundleIdentifier, sourceURLs: urls, destinationPath: destinationPath, progress: { completedCount, totalCount in
            self.fileOperationCompletedCount = completedCount
            self.fileOperationTotalCount = totalCount
        }) { result in
            self.isPerformingFileOperation = false

            switch result {
            case .success:
                self.fileOperationCompletedCount = self.fileOperationTotalCount
                self.explorerMessage = "Upload complete."
                self.refreshFiles()
            case .failure(let error):
                self.explorerMessage = self.message(for: error)
            }
        }
    }

    private func downloadSelectedFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"

        guard panel.runModal() == .OK, let destinationDirectory = panel.url else { return }

        fileOperationVerb = "Downloading"
        fileOperationCompletedCount = 0
        fileOperationTotalCount = selectedExplorerEntries.count
        isPerformingFileOperation = true
        explorerMessage = "Downloading \(selectedExplorerEntries.count) item\(selectedExplorerEntries.count == 1 ? "" : "s")…"

        DeviceCtl.copyItemsFromApplicationContainer(device.udid, appBundleId: selectedApplication.bundleIdentifier, sourcePaths: selectedExplorerEntries.map(\.id), destinationDirectory: destinationDirectory, progress: { completedCount, totalCount in
            self.fileOperationCompletedCount = completedCount
            self.fileOperationTotalCount = totalCount
        }) { result in
            self.isPerformingFileOperation = false

            switch result {
            case .success:
                self.fileOperationCompletedCount = self.fileOperationTotalCount
                self.explorerMessage = "Download complete."
            case .failure(let error):
                self.explorerMessage = self.message(for: error)
            }
        }
    }

    private func confirmDeleteFiles() {
        shouldShowDeleteFilesConfirmation = true
    }

    private func deleteSelectedFiles() {
        let names = selectedExplorerEntries.map(\.name)

        isPerformingFileOperation = true
        explorerMessage = "Deleting \(names.count) item\(names.count == 1 ? "" : "s")…"

        DeviceCtl.deleteItemsFromApplicationContainer(device.udid, appBundleId: selectedApplication.bundleIdentifier, itemNames: names, inDirectory: currentDirectory) { result in
            self.isPerformingFileOperation = false

            switch result {
            case .success:
                self.explorerMessage = "Delete complete."
                self.refreshFiles()
            case .failure(let error):
                self.explorerMessage = self.message(for: error)
            }
        }
    }

    private func message(for error: DeviceCtl.Error) -> String {
        switch error {
        case .missingCommand:
            return "xcrun could not be launched."
        case .missingOutput:
            return fileOperationsDisabledReason
        case .unknown(let underlyingError):
            let description = underlyingError.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return description.isEmpty ? fileOperationsDisabledReason : description
        }
    }

}

private extension DeviceAppView {
    static func makeDirectoryEntries(from appFiles: [DeviceCtl.AppFile]) -> [String: [ExplorerEntry]] {
        var entriesByDirectory: [String: [String: ExplorerEntry]] = ["": [:]]

        for file in appFiles {
            let pathComponents = file.relativePath
                .split(separator: "/", omittingEmptySubsequences: true)
                .map(String.init)

            guard pathComponents.isNotEmpty else { continue }

            var parentDirectory = ""

            for (index, component) in pathComponents.enumerated() {
                let entryID = parentDirectory.isEmpty ? component : parentDirectory + "/" + component
                let isLeaf = index == pathComponents.count - 1

                let entry = ExplorerEntry(
                    id: entryID,
                    name: isLeaf ? file.name : component,
                    isDirectory: isLeaf ? file.isDirectory : true,
                    size: isLeaf ? file.size : nil,
                    lastModified: isLeaf ? file.lastModDate : nil
                )

                var siblings = entriesByDirectory[parentDirectory] ?? [:]
                if let existing = siblings[entryID] {
                    siblings[entryID] = existing.merging(with: entry)
                } else {
                    siblings[entryID] = entry
                }
                entriesByDirectory[parentDirectory] = siblings

                if isLeaf, file.isDirectory {
                    entriesByDirectory[entryID, default: [:]] = entriesByDirectory[entryID, default: [:]]
                }

                parentDirectory = entryID
            }
        }

        return entriesByDirectory.mapValues { siblings in
            siblings.values.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory {
                    return lhs.isDirectory && !rhs.isDirectory
                }

                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    struct ExplorerEntry: Identifiable, Hashable {
        let id: String
        let name: String
        let isDirectory: Bool
        let size: Int?
        let lastModified: Date?

        func merging(with other: ExplorerEntry) -> ExplorerEntry {
            ExplorerEntry(
                id: id,
                name: other.name,
                isDirectory: isDirectory || other.isDirectory,
                size: other.size ?? size,
                lastModified: other.lastModified ?? lastModified
            )
        }

        var sizeText: String {
            guard let size else { return "—" }
            return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        }

        var modifiedText: String {
            guard let lastModified else { return "—" }
            return DeviceAppView.fileDateFormatter.string(from: lastModified)
        }
    }

    static let fileDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}

extension Notification.Name {
    static let deviceAppInstallDidFinish = Notification.Name("deviceAppInstallDidFinish")
}

enum DeviceAppInstallNotification {
    static let bundleIdentifierKey = "bundleIdentifier"
}

struct DeviceAppView_Previews: PreviewProvider {
    static var previews: some View {
        DeviceAppView(device: .preview)
            .environmentObject(Preferences())
            .environmentObject(DeepLinksController())
    }
}
