//
//  DeviceControlView.swift
//  ControlRoom
//
//  Created by GitHub Copilot on 02/06/2026.
//

import SwiftUI

/// A tabbed control view for physical devices. Similar layout to `ControlView` but
/// with device-specific tabs (System + Apps). Uses `DevicesController` for apps data.
struct DeviceControlView: View {
    let device: DeviceCtl.Device
    @ObservedObject var devicesController: DevicesController

    var body: some View {
        TabView {
            // System tab reuses the DeviceDetailView content
            DeviceDetailView(device: device, devicesController: devicesController)
            // Apps tab loads apps itself using DeviceCtl
            DeviceAppView(device: device)
            // Screenshot, appearance and orientation
            DeviceControlsView(device: device)
            // Location simulation, on the same map screen the simulators use
            DeviceLocationView(device: device)
            // What is running on the device, and quitting one of them
            DeviceProcessesView(device: device)
            // Diagnostics tab removed – DeviceDiagnosticsView not yet implemented
        }
        .navigationSubtitle([device.marketingName ?? device.name, device.osDescription].compactMap { $0 }.joined(separator: " – "))
    }
}


#if DEBUG
struct DeviceControlView_Previews: PreviewProvider {
    static var previews: some View {
        DeviceControlView(device: .preview, devicesController: DevicesController())
            .frame(width: 700, height: 400)
    }
}
#endif
