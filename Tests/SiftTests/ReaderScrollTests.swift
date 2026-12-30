import AppKit
import SwiftUI
import XCTest
@testable import Sift

/// Hovering an email's content must still scroll the conversation.
@MainActor
final class ReaderScrollTests: XCTestCase {
    private struct Host: View {
        let html: String
        @State var height: CGFloat = 200
        var body: some View {
            ScrollView {
                VStack(spacing: 0) {
                    ScrollView(.horizontal) { Color.red.frame(width: 900, height: 80) }
                    MessageWebView(html: html, allowRemote: false, height: $height).frame(height: height)
                }
            }
        }
    }

    private func spin(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    /// Waits until `done`, at most 5 seconds.
    private func wait(_ done: () -> Bool) {
        let end = Date().addingTimeInterval(5)
        while !done(), Date() < end { spin(0.05) }
    }

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { all(type, in: $0) }
    }

    func testScrollOverEmailMovesConversation() throws {
        _ = NSApplication.shared
        let html = (0..<80).map { "<p>Line \($0) with enough words in it to wrap when narrow</p>" }.joined()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Host(html: html))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        wait { (find(host)?.frame.height ?? 0) > 1500 }
        let outer = try XCTUnwrap(all(NSScrollView.self, in: host).first)
        let web = try XCTUnwrap(find(host))
        let tall = web.frame.height
        XCTAssertGreaterThan(tall, 1500, "sized to the whole email")

        func scroll(at point: NSPoint) throws -> CGFloat {
            let before = outer.contentView.bounds.origin.y
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -40, wheel2: 0, wheel3: 0))
            let event = try XCTUnwrap(NSEvent(cgEvent: cg))
            let hit = try XCTUnwrap(host.hitTest(host.superview!.convert(point, from: nil)))
            hit.scrollWheel(with: event)
            wait { outer.contentView.bounds.origin.y != before }
            return outer.contentView.bounds.origin.y - before
        }
        XCTAssertGreaterThan(try scroll(at: NSPoint(x: 250, y: 380)), 0, "over a horizontal row")
        XCTAssertGreaterThan(try scroll(at: NSPoint(x: 250, y: 100)), 0, "over the email")

        window.setContentSize(NSSize(width: 250, height: 400)); wait { web.frame.height > tall }
        let narrow = web.frame.height
        XCTAssertGreaterThan(narrow, tall, "grows when text rewraps")
        window.setContentSize(NSSize(width: 500, height: 400)); wait { abs(web.frame.height - tall) < 2 }
        XCTAssertEqual(web.frame.height, tall, accuracy: 2, "shrinks back")
    }

    private func find(_ v: NSView) -> PassthroughWebView? {
        if let w = v as? PassthroughWebView { return w }
        for s in v.subviews { if let w = find(s) { return w } }
        return nil
    }
}
