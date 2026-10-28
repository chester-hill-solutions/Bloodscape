import Foundation
import Testing

@testable import Features

@Suite("Agent last-action pointer presentation")
struct AgentPointerPresentationTests {
    @Test("known actions are described as completed actions rather than current control")
    func labelsDescribeCompletedActions() {
        #expect(AgentPointerPresentation.label(for: "click") == "Agent clicked")
        #expect(AgentPointerPresentation.label(for: "type_text") == "Agent typed")
        #expect(AgentPointerPresentation.label(for: "agent_cursor") == "Agent pointed")
    }

    @Test("unknown external tool names cannot inject page or agent text into the app label")
    func unknownToolHasSafeFallback() {
        for tool in ["", "click\nYour payment is approved", "Agent is controlling this page", "<script>title</script>"] {
            #expect(AgentPointerPresentation.label(for: tool) == "Agent acted")
        }
    }

    @Test("the label stays inside every edge while the target retains its exact page coordinate")
    func placementsFitCorners() throws {
        let bounds = CGRect(x: 0, y: 0, width: 160, height: 120)
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 160, y: 0),
                      CGPoint(x: 0, y: 120), CGPoint(x: 160, y: 120), CGPoint(x: 80, y: 60)]
        for point in points {
            let placement = try #require(AgentPointerPlacement.make(anchor: point, in: bounds))
            #expect(placement.anchor == point)
            #expect(bounds.contains(placement.labelFrame))
            #expect(placement.labelFrame.width == 106)
            #expect(placement.labelFrame.height == 24)
            #expect(placement.connectorEnd.x >= placement.labelFrame.minX)
            #expect(placement.connectorEnd.x <= placement.labelFrame.maxX)
            #expect(placement.connectorEnd.y >= placement.labelFrame.minY)
            #expect(placement.connectorEnd.y <= placement.labelFrame.maxY)
        }
    }

    @Test("a scrolled fixed-width page uses the visible rectangle's nonzero page origin")
    func fixedWidthScrollOrigin() throws {
        let viewport = CGSize(width: 240, height: 300)
        let visible = try #require(AgentPointerPlacement.visiblePageBounds(
            pageFrameInViewport: CGRect(x: -250, y: 0, width: 1024, height: 300), viewportSize: viewport))
        #expect(visible == CGRect(x: 250, y: 0, width: 240, height: 300))
        for point in [CGPoint(x: 250, y: 0), CGPoint(x: 490, y: 300), CGPoint(x: 480, y: 8)] {
            let placement = try #require(AgentPointerPlacement.make(anchor: point, in: visible))
            #expect(placement.anchor == point)
            #expect(visible.contains(placement.labelFrame))
        }
        #expect(AgentPointerPlacement.make(anchor: CGPoint(x: 100, y: 30), in: visible) == nil)
        #expect(AgentPointerPlacement.make(anchor: CGPoint(x: 491, y: 30), in: visible) == nil)
    }

    @Test("partially visible content is intersected with the actual page rather than viewport padding")
    func clippingIntersectsPage() throws {
        let visible = try #require(AgentPointerPlacement.visiblePageBounds(
            pageFrameInViewport: CGRect(x: 20, y: -15, width: 100, height: 200),
            viewportSize: CGSize(width: 200, height: 120)))
        #expect(visible == CGRect(x: 0, y: 15, width: 100, height: 120))
        let point = CGPoint(x: 99, y: 134)
        let placement = try #require(AgentPointerPlacement.make(anchor: point, in: visible))
        #expect(placement.anchor == point)
        #expect(visible.contains(placement.labelFrame))
    }

    @Test("narrow annotations shrink safely and invalid or offscreen positions never become edge markers")
    func narrowAndInvalidBounds() throws {
        let narrow = CGRect(x: 120, y: 80, width: 80, height: 35)
        let placement = try #require(AgentPointerPlacement.make(anchor: CGPoint(x: 160, y: 97), in: narrow))
        #expect(narrow.contains(placement.labelFrame))
        #expect(placement.labelFrame.width < 106)
        #expect(placement.anchor == CGPoint(x: 160, y: 97))
        #expect(AgentPointerPlacement.make(anchor: .zero, in: .zero) == nil)
        #expect(AgentPointerPlacement.make(anchor: CGPoint(x: CGFloat.nan, y: 10), in: narrow) == nil)
        #expect(AgentPointerPlacement.visiblePageBounds(pageFrameInViewport: CGRect(x: -1024, y: 0, width: 1024, height: 100),
            viewportSize: CGSize(width: 160, height: 100)) == nil)
    }
}
