// The mark belongs to the WebKit view. Detaching a tab naturally hides it;
// neither pointing nor reattaching it needs a new window or a responder.
@interface BNKAgentMarker : NSView
@property NSPoint target;
@property CGFloat zoom;
@end

@implementation BNKAgentMarker
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (BOOL)acceptsFirstResponder { return NO; }
- (void)viewDidMoveToWindow { self.needsDisplay = YES; }

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    WKWebView *web = (id)self.superview;
    NSRect area = self.visibleRect;
    NSPoint p = self.target;
    if (web.pageZoom != self.zoom || web.magnification != 1 || !NSPointInRect(p,area)) return;
    [NSBezierPath clipRect:area];
    NSColor *violet = [NSColor colorWithSRGBRed:0.40 green:0.18 blue:0.90 alpha:1];
    NSColor *ink = [NSColor colorWithSRGBRed:0.13 green:0.09 blue:0.22 alpha:1];
    NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x-9,p.y-9,18,18)];
    [NSColor.whiteColor setStroke];
    ring.lineWidth = 5;
    [ring stroke];
    [violet setStroke];
    ring.lineWidth = 3;
    [ring stroke];
    NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x-3,p.y-3,6,6)];
    [NSColor.whiteColor setStroke];
    dot.lineWidth = 3;
    [dot stroke];
    [violet setFill];
    [dot fill];

    // Only the caption can move to make room. Never clamp an offscreen
    // point to the edge or cover the target with the label in a narrow pane.
    NSString *label = self.accessibilityLabel;
    NSDictionary *style = @{NSFontAttributeName:[NSFont systemFontOfSize:12 weight:NSFontWeightSemibold],
                            NSForegroundColorAttributeName:NSColor.whiteColor};
    NSSize text = [label sizeWithAttributes:style];
    CGFloat w = ceil(text.width)+18, h = ceil(text.height)+9;
    area = NSInsetRect(area,4,4);
    if (w > NSWidth(area) || h > NSHeight(area)) return;
    CGFloat x = p.x+15, y = p.y-h/2;
    if (x+w > NSMaxX(area)) x = p.x-15-w;
    if (x < NSMinX(area)) {
        x = MAX(NSMinX(area),MIN(p.x-w/2,NSMaxX(area)-w));
        y = p.y+15+h <= NSMaxY(area) ? p.y+15 : p.y-15-h;
        if (y < NSMinY(area)) return;
    }
    y = MAX(NSMinY(area),MIN(y,NSMaxY(area)-h));
    NSRect rect = NSMakeRect(x,y,w,h);
    NSBezierPath *capsule = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:h/2 yRadius:h/2];
    [ink setFill];
    [capsule fill];
    [NSColor.whiteColor setStroke];
    [capsule stroke];
    [label drawAtPoint:NSMakePoint(x+9,y+(h-text.height)/2) withAttributes:style];
}
@end

static Object PlaceMarker(BNKTab *tab, NSString *ticket, NSString *label, Object point) {
    WKWebView *web = tab.web;
    if (![ticket isEqual:tab.markerTicket] || !web.navigationDelegate || tab.provisional || tab.pageLocked ||
        tab.handoff || !tab.mainDocument)
        return Problem(@"not_actionable",@"The page changed before the marker could be shown.");
    CGFloat zoom = web.pageZoom;
    NSPoint p = NSMakePoint([point[@"x"] doubleValue]*zoom,[point[@"y"] doubleValue]*zoom);
    if (!point[@"x"] || !point[@"y"] || !isfinite(p.x) || !isfinite(p.y) || web.magnification != 1 ||
        !NSPointInRect(p,NSMakeRect(0,0,NSWidth(web.bounds),NSHeight(web.bounds))))
        return Problem(@"not_actionable",@"The point is outside the visible page.");
    BNKAgentMarker *marker = (id)tab.agentMarker;
    BOOL changed = !marker || !NSEqualPoints(marker.target,p) || ![marker.accessibilityLabel isEqual:label];
    if (!marker) {
        marker = [[BNKAgentMarker alloc] initWithFrame:web.bounds];
        marker.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        marker.clipsToBounds = YES;
        marker.accessibilityElement = YES;
        marker.accessibilityRole = NSAccessibilityStaticTextRole;
        [web addSubview:marker positioned:NSWindowAbove relativeTo:nil];
        tab.agentMarker = marker;
    }
    marker.identifier = ticket;
    marker.accessibilityLabel = label;
    marker.target = p;
    marker.zoom = zoom;
    marker.needsDisplay = YES;
    return @{@"changed":@(changed),@"attached":@((BOOL)(web.window != nil && !tab.offscreen))};
}
