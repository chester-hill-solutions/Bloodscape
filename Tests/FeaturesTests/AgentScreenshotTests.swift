import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The screenshot seam: viewport capture unchanged, full-page metadata carried honestly, and the
/// downscale still bounding the delivered image.
@MainActor
@Suite("Screenshots")
struct AgentScreenshotTests {

    private struct Harness {
        var controller: BrowserController
        var tab: FakeEngineTab
        var itemID: SidebarItemID
    }

    private func png(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    private func makeHarness() -> Harness {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )
        let item = SidebarItem(content: .tab(TabContent(url: nil)))
        let space = Space(
            title: "Agent",
            profileID: agentProfile,
            unpinned: [item],
            content: [ContentPane(itemID: item.id)]
        )
        workspace.windows[0].spaces.append(space)
        workspace.windows[0].activeSpaceID = space.id

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        _ = controller.makeTab(for: item.id, in: NSView(), bounds: .zero)
        return Harness(controller: controller, tab: engine.createdTabs.last!, itemID: item.id)
    }

    @Test("a full-page capture carries the measured height and the truncation flag")
    func fullPageMetadata() async throws {
        let harness = makeHarness()
        harness.tab.pageCapture = EnginePageCapture(
            png: png(width: 40, height: 3000),
            pageHeight: 30_000,
            capturedHeight: 20_000,
            isTruncated: true
        )
        let shot = try await harness.controller.agentPageScreenshot(
            itemID: harness.itemID, fullPage: true, maxPixelSize: 1200, timeout: .seconds(1)
        )
        #expect(harness.tab.requestedFullPageCaptures == [true])
        #expect(shot.pageHeight == 30_000)
        #expect(shot.capturedHeight == 20_000)
        #expect(shot.isTruncated)
        #expect(shot.png.isEmpty == false)
        // `max_pixel_size` still bounds the delivered long edge.
        #expect(max(shot.pixelWidth, shot.pixelHeight) <= 1200)
    }

    @Test("the default capture is still the viewport and carries no full-page metadata")
    func viewportCaptureUnchanged() async throws {
        let harness = makeHarness()
        harness.tab.pageCapture = EnginePageCapture(png: png(width: 40, height: 30))
        let shot = try await harness.controller.agentPageScreenshot(
            itemID: harness.itemID, maxPixelSize: 1200, timeout: .seconds(1)
        )
        #expect(harness.tab.requestedFullPageCaptures == [false])
        #expect(shot.pageHeight == nil)
        #expect(shot.capturedHeight == nil)
        #expect(shot.isTruncated == false)
    }
}
