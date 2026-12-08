//
//  WatchView.swift
//  ControlRoom
//
//  Created by Claude on 12/8/26.
//  Copyright © 2026 Paul Hudson. All rights reserved.
//

import AppKit
import SwiftUI

/// A wall of live thumbnails, one for each device or simulator being watched.
struct WatchView: View {
    @ObservedObject var watch: WatchController

    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 420), spacing: 16)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if watch.targets.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                        ForEach(watch.targets) { target in
                            WatchTile(
                                target: target,
                                status: watch.statuses[target.id] ?? .init(),
                                interval: watch.interval,
                                recording: watch.recordings[target.id],
                                recordingNote: watch.recordingNotes[target.id],
                                toggleRecording: { watch.toggleRecording(target.id) },
                                stop: { watch.stopWatching(target.id) }
                            )
                        }
                    }
                    .padding(.bottom)
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationSubtitle(watch.targets.isEmpty ? "Watch" : "Watching \(watch.targets.count)")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Frames are saved to:")
                    .foregroundColor(.secondary)

                Text(watch.folder.path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(watch.folder.path)

                Button("Choose…", action: chooseFolder)
                Button("Show in Finder", action: showFolder)
            }

            HStack(spacing: 8) {
                Picker("Refresh every:", selection: $watch.interval) {
                    ForEach(WatchController.intervals, id: \.self) { seconds in
                        Text(seconds == 1 ? "1 second" : "\(Int(seconds)) seconds").tag(seconds)
                    }
                }
                .fixedSize()
                .help("How long to wait after one picture of a screen before taking the next")

                Spacer()

                Button("Stop All", action: watch.stopAll)
                    .disabled(watch.targets.isEmpty)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "eye")
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text("Nothing is being watched")
                .font(.title3)
            Text("Click the eye next to a device or booted simulator in the list, or right-click one under Simulators or Devices and choose Start Watching.")
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Save Frames Here"
        panel.directoryURL = watch.folder

        guard panel.runModal() == .OK, let url = panel.url else { return }
        watch.folder = url
    }

    private func showFolder() {
        try? FileManager.default.createDirectory(at: watch.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([watch.folder])
    }
}

/// One watched screen: its latest picture, its name and a dot that says how fresh the picture is.
struct WatchTile: View {
    let target: WatchTarget
    let status: WatchController.Status
    /// How often pictures are taken, which decides how old one may be before the dot changes.
    let interval: TimeInterval
    /// Where a recording of this screen stands, or nil when it isn't being recorded.
    var recording: WatchController.RecordingState?
    /// How the last recording of this screen ended.
    var recordingNote: WatchController.RecordingNote?
    var toggleRecording: () -> Void = {}
    let stop: () -> Void

    var body: some View {
        // Checked once a second, but nothing on screen changes until the picture crosses an age limit.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let health = WatchController.health(of: status, now: context.date, interval: interval)

            VStack(alignment: .leading, spacing: 6) {
                screen(health)
                    .frame(height: 240)
                    .overlay(alignment: .topLeading) {
                        if recording == .recording || recording == .stopping {
                            recordingBadge
                        }
                    }

                HStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Self.color(for: health))
                            .frame(width: 9, height: 9)
                            .accessibilityLabel(Self.summary(for: health))

                        Text(target.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .help(Self.explanation(for: health, error: status.error))

                    Spacer(minLength: 4)

                    recordButton
                }

                Text(recordingNote?.text ?? target.kind.displayName)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .help(recordingNote?.text ?? "")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            DeviceHub.open(deviceID: target.id)
        }
        .contextMenu {
            if DeviceHub.isAvailable {
                Button("Open in Device Hub") { DeviceHub.open(deviceID: target.id) }
            }

            if let url = status.frameURL {
                Button("Show Frame in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }

            Divider()

            Button(recording == nil ? "Start Recording" : "Stop Recording", action: toggleRecording)
                .disabled(recording == .stopping)

            if let url = recordingNote?.url {
                Button("Show Recording in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }

            Divider()

            Button("Stop Watching", action: stop)
        }
    }

    /// A still marker on the picture while this screen is being recorded.
    private var recordingBadge: some View {
        Label("REC", systemImage: "record.circle.fill")
            .font(.caption.weight(.semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.red, in: Capsule())
            .padding(8)
            .accessibilityLabel("Recording")
    }

    /// Starts or stops a recording of this screen.
    @ViewBuilder
    private var recordButton: some View {
        switch recording {
        case nil:
            Button(action: toggleRecording) {
                Image(systemName: "record.circle")
            }
            .buttonStyle(.borderless)
            .help(target.kind == .device ? "Record this screen to a movie. The device must be connected by cable, and macOS may ask for camera access." : "Record this screen to a movie")
        case .starting?, .stopping?:
            ProgressView()
                .controlSize(.small)
                .help(recording == .starting ? "Starting the recording…" : "Saving the movie…")
        case .recording?:
            Button(action: toggleRecording) {
                Image(systemName: "stop.circle.fill")
                    .foregroundColor(.red)
            }
            .buttonStyle(.borderless)
            .help("Stop recording and save the movie")
        }
    }

    @ViewBuilder
    private func screen(_ health: WatchController.Health) -> some View {
        if health == .disconnected {
            // A screen that has gone away shows black rather than an old picture that looks current.
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.black)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.12))

                if let image = status.image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .padding(6)
                } else {
                    VStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Waiting for the first frame…")
                            .foregroundColor(.secondary)
                            .font(.caption)
                    }
                }
            }
        }
    }

    static func color(for health: WatchController.Health) -> Color {
        switch health {
        case .live: return .green
        case .stale: return .yellow
        case .disconnected: return .red
        }
    }

    static func summary(for health: WatchController.Health) -> String {
        switch health {
        case .live: return "Live"
        case .stale: return "Not updated recently"
        case .disconnected: return "Disconnected"
        }
    }

    /// The tooltip on a tile's name: what the dot means, and why the last capture failed if it did.
    static func explanation(for health: WatchController.Health, error: String?) -> String {
        let reason = error.map { " Last error: \($0)" } ?? ""

        switch health {
        case .live:
            return "Live. Double-click to open in Device Hub."
        case .stale:
            return "No new picture in the last few seconds." + reason
        case .disconnected:
            return "Disconnected: no picture for a while." + reason
        }
    }
}

/// The sidebar in Watch mode: everything that can be watched, each with an eye to switch it on or off.
struct WatchSidebarView: View {
    @ObservedObject var watch: WatchController
    let devices: [DeviceCtl.Device]
    let simulators: [Simulator]

    var body: some View {
        List {
            Section("Devices") {
                if devices.isEmpty {
                    Text("No connected devices")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(devices) { device in
                        row(for: WatchTarget(device: device), symbol: device.symbolName)
                    }
                }
            }

            Section("Simulators") {
                if simulators.isEmpty {
                    Text("No booted simulators")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(simulators) { simulator in
                        row(for: WatchTarget(simulator: simulator), symbol: "rectangle.portrait")
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(for target: WatchTarget, symbol: String) -> some View {
        let isWatching = watch.isWatching(target.id)

        return HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundColor(.secondary)
                .frame(width: 18)

            Text(target.name)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            Button {
                watch.toggle(target)
            } label: {
                Image(systemName: isWatching ? "eye.fill" : "eye")
                    .foregroundColor(isWatching ? .accentColor : .secondary)
            }
            .buttonStyle(.borderless)
            .help(isWatching ? "Stop watching" : "Start watching")
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button(isWatching ? "Stop Watching" : "Start Watching") { watch.toggle(target) }

            if DeviceHub.isAvailable {
                Button("Open in Device Hub") { DeviceHub.open(deviceID: target.id) }
            }
        }
    }
}

#if DEBUG
struct WatchView_Previews: PreviewProvider {
    static var previews: some View {
        WatchView(watch: WatchController())
            .frame(width: 800, height: 500)
    }
}
#endif
