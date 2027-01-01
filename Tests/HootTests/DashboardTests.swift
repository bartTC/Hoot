import AppKit
import SwiftUI
import XCTest
@testable import Hoot

final class DashboardTests: XCTestCase {
    /// macOS leaves a toolbar blank that is first created while the window is in full screen,
    /// as when an item is opened in a start window without one.
    @MainActor
    func testStartWindowHasAToolbar() async throws {
        _ = NSApplication.shared
        let host = NSHostingController(rootView: ContentView(model: RepoModel(), handle: WindowHandle()))
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 900, height: 700))
        defer { window.contentViewController = nil }
        for _ in 0..<50 where window.toolbar == nil {
            host.view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(window.toolbar?.items.map(\.itemIdentifier), [.flexibleSpace])
    }

    @MainActor
    func testDropDestinationFillsStartWindowAfterResizing() throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: ContentView(model: RepoModel(), handle: WindowHandle()))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }

        // Measure the native drop destination, since the hosting view always fills the window.
        func dropTarget(in view: NSView) -> NSView? {
            if !view.registeredDraggedTypes.isEmpty { return view }
            return view.subviews.compactMap { dropTarget(in: $0) }.first
        }

        for size in [NSSize(width: 900, height: 700), NSSize(width: 1280, height: 800)] {
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            let target = try XCTUnwrap(dropTarget(in: host))
            XCTAssertEqual(target.convert(target.bounds, to: host), host.bounds)
        }
    }
}
