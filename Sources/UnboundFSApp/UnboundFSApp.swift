// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import SwiftUI

final class UnboundFSAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pure menu bar utility: no Dock icon or menu bar takeover.
        NSApp.setActivationPolicy(.accessory)
    }
}

@main
struct UnboundFSApp: App {
    @NSApplicationDelegateAdaptor(UnboundFSAppDelegate.self) private var appDelegate
    @StateObject private var viewModel = UnboundFSAppViewModel()

    var body: some Scene {
        MenuBarExtra {
            DriveListPopoverView(viewModel: viewModel)
        } label: {
            menuBarIcon
        }
        .menuBarExtraStyle(.window)
    }

    @ViewBuilder
    private var menuBarIcon: some View {
        let activeCount = viewModel.managedReadWriteMounts.count
        let labelText = activeCount == 0
            ? "UnboundFS"
            : "UnboundFS — \(activeCount) Read/Write drive\(activeCount == 1 ? "" : "s") active"
        HStack(spacing: 3) {
            if let templateImage = Self.loadShearMenuBarTemplate() {
                Image(nsImage: templateImage)
            } else {
                Image(systemName: "externaldrive")
            }
            if activeCount > 0 {
                Text("\(activeCount)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
        }
        .accessibilityLabel(labelText)
    }

    /// Loads the approved monochrome Shear template PNG from the `.app` bundle's Resources
    /// (black + alpha only, rendered as a macOS template image per `design/brand/GUIDELINES.md`).
    private static func loadShearMenuBarTemplate() -> NSImage? {
        if let named = NSImage(named: NSImage.Name("UnboundFSMenubarTemplate")) {
            named.isTemplate = true
            return named
        }
        if let url = Bundle.main.url(forResource: "UnboundFSMenubarTemplate", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            image.size = NSSize(width: 18, height: 18)
            image.isTemplate = true
            return image
        }
        return nil
    }
}
#endif
