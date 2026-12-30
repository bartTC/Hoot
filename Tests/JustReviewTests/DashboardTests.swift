import AppKit
import SwiftUI
import XCTest
@testable import JustReview

final class DashboardTests: XCTestCase {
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
