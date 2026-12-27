// Person-only WebKit viewport capture. This view covers one pane and never
// asks for screen recording, writes to the clipboard or touches the DOM.
static NSImage *SnipClaw(void) {
    return [NSImage imageWithSize:NSMakeSize(16,16) flipped:YES drawingHandler:^BOOL(NSRect bounds) {
        (void)bounds;
        NSBezierPath *shell = [NSBezierPath bezierPath];
        [shell moveToPoint:NSMakePoint(3.3,10.3)];
        [shell curveToPoint:NSMakePoint(11.6,.8) controlPoint1:NSMakePoint(.9,6) controlPoint2:NSMakePoint(4.6,.5)];
        [shell curveToPoint:NSMakePoint(11.7,1.8) controlPoint1:NSMakePoint(12.3,.8) controlPoint2:NSMakePoint(12.5,1.4)];
        [shell curveToPoint:NSMakePoint(8.5,4.4) controlPoint1:NSMakePoint(10.3,2.4) controlPoint2:NSMakePoint(9.2,3.5)];
        [shell lineToPoint:NSMakePoint(7.2,4.6)];
        [shell lineToPoint:NSMakePoint(7.6,5.8)];
        [shell curveToPoint:NSMakePoint(7,8.4) controlPoint1:NSMakePoint(7.2,6.5) controlPoint2:NSMakePoint(7,7.5)];
        [shell curveToPoint:NSMakePoint(9.8,6.7) controlPoint1:NSMakePoint(8.1,8) controlPoint2:NSMakePoint(9,7.5)];
        [shell lineToPoint:NSMakePoint(11,7)];
        [shell lineToPoint:NSMakePoint(11,5.6)];
        [shell curveToPoint:NSMakePoint(13.7,2.7) controlPoint1:NSMakePoint(12.2,4.8) controlPoint2:NSMakePoint(13,3.7)];
        [shell curveToPoint:NSMakePoint(14.7,2.9) controlPoint1:NSMakePoint(14.1,2.2) controlPoint2:NSMakePoint(14.5,2.3)];
        [shell curveToPoint:NSMakePoint(5.7,12.3) controlPoint1:NSMakePoint(16.1,9) controlPoint2:NSMakePoint(11.1,14.4)];
        [shell lineToPoint:NSMakePoint(4.1,14.7)];
        [shell curveToPoint:NSMakePoint(1.2,12.6) controlPoint1:NSMakePoint(3.4,16.1) controlPoint2:NSMakePoint(.1,13.9)];
        [shell closePath];
        [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:1 green:0.502 blue:0.216 alpha:1]
            endingColor:[NSColor colorWithSRGBRed:0.863 green:0.133 blue:0.137 alpha:1]] drawInBezierPath:shell angle:78];

        NSBezierPath *wrist = [NSBezierPath bezierPath];
        [wrist moveToPoint:NSMakePoint(3.3,10.3)];
        [wrist curveToPoint:NSMakePoint(5.7,12.3) controlPoint1:NSMakePoint(3.8,11.3) controlPoint2:NSMakePoint(4.7,12.1)];
        [wrist lineToPoint:NSMakePoint(5,13.4)];
        [wrist curveToPoint:NSMakePoint(3.3,10.3) controlPoint1:NSMakePoint(4,12.9) controlPoint2:NSMakePoint(3.3,11.8)];
        [wrist closePath];
        [[NSColor colorWithSRGBRed:0.718 green:0.137 blue:0.114 alpha:1] setFill];
        [wrist fill];

        NSBezierPath *glint = [NSBezierPath bezierPath];
        [glint moveToPoint:NSMakePoint(3.9,7)];
        [glint curveToPoint:NSMakePoint(9.2,2.1) controlPoint1:NSMakePoint(3.9,4.8) controlPoint2:NSMakePoint(6.2,2.6)];
        [glint curveToPoint:NSMakePoint(4.9,7) controlPoint1:NSMakePoint(7,3) controlPoint2:NSMakePoint(5.5,4.6)];
        [glint curveToPoint:NSMakePoint(3.9,7) controlPoint1:NSMakePoint(4.7,7.9) controlPoint2:NSMakePoint(3.9,7.8)];
        [glint closePath];
        [[NSColor colorWithSRGBRed:1 green:0.714 blue:0.431 alpha:1] setFill];
        [glint fill];
        return YES;
    }];
}

typedef NS_ENUM(NSInteger, CrabInk) { InkCrop, InkPen, InkArrow, InkBox, InkRedact };

static NSRect MarkBounds(NSPoint a, NSPoint b) {
    return NSMakeRect(MIN(a.x,b.x), MIN(a.y,b.y), fabs(a.x-b.x), fabs(a.y-b.y));
}

@interface CrabMark : NSObject
@property(nonatomic) CrabInk ink;
@property(nonatomic) NSPoint start, end;
@property(nonatomic,strong) NSBezierPath *stroke;
- (void)draw;
@end
@implementation CrabMark
- (void)draw {
    NSRect rect = MarkBounds(_start, _end);
    if (_ink == InkRedact) {
        // Solid black is baked into the flattened image before encoding.
        [NSGraphicsContext saveGraphicsState];
        [NSGraphicsContext currentContext].shouldAntialias = NO;
        [NSColor.blackColor setFill];
        NSRectFill(NSIntegralRect(NSInsetRect(rect,-1,-1)));
        [NSGraphicsContext restoreGraphicsState];
        return;
    }
    NSBezierPath *path = _stroke.copy;
    if (_ink == InkBox) path = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:3 yRadius:3];
    if (_ink == InkArrow) {
        path = [NSBezierPath bezierPath];
        [path moveToPoint:_start];
        [path lineToPoint:_end];
        CGFloat angle = atan2(_end.y-_start.y,_end.x-_start.x);
        CGFloat size = MIN(16, hypot(rect.size.width,rect.size.height)/2);
        for (int side=-1; side<=1; side+=2) {
            [path moveToPoint:_end];
            [path lineToPoint:NSMakePoint(_end.x-size*cos(angle+.46*side),_end.y-size*sin(angle+.46*side))];
        }
    }
    path.lineCapStyle = NSLineCapStyleRound;
    path.lineJoinStyle = NSLineJoinStyleRound;
    path.lineWidth = 5;
    [[NSColor colorWithWhite:1 alpha:.82] setStroke];
    [path stroke];
    path.lineWidth = 3;
    [[NSColor colorWithSRGBRed:.92 green:.15 blue:.09 alpha:1] setStroke];
    [path stroke];
}
@end

// Work in flipped view points throughout the gesture. Only at export map to
// actual WebKit pixels and round inward, so pixels outside the crop stay out.
static CrabSnip *FlattenSnip(NSImage *frozen, NSSize viewport, NSRect selection, NSArray<CrabMark *> *marks) {
    CGImageRef original = [frozen CGImageForProposedRect:NULL context:nil hints:nil];
    if (!original || viewport.width <= 0 || viewport.height <= 0 || NSIsEmptyRect(selection)) return nil;
    CGFloat sx = CGImageGetWidth(original)/viewport.width, sy = CGImageGetHeight(original)/viewport.height;
    CGFloat x = ceil(NSMinX(selection)*sx), y = ceil(NSMinY(selection)*sy);
    CGFloat w = floor(NSMaxX(selection)*sx)-x, h = floor(NSMaxY(selection)*sy)-y;
    if (w < 1 || h < 1) return nil;
    CGImageRef crop = CGImageCreateWithImageInRect(original, CGRectMake(x,y,w,h));
    if (!crop) return nil;
    // Mask source pixels before any resampling. A filter kernel at the edge
    // of a shrinking redaction must not blend private colours into its rim.
    CGContextRef masked = NULL;
    for (CrabMark *mark in marks) {
        if (mark.ink != InkRedact) continue;
        if (!masked) {
            CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            masked = CGBitmapContextCreate(NULL,(size_t)w,(size_t)h,8,0,space,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
            CGColorSpaceRelease(space);
            if (!masked) { CGImageRelease(crop); return nil; }
            CGContextDrawImage(masked,CGRectMake(0,0,w,h),crop);
            CGContextSetRGBFillColor(masked,0,0,0,1);
            CGContextSetShouldAntialias(masked,false);
        }
        NSRect r = MarkBounds(mark.start,mark.end);
        CGRect area = CGRectMake(NSMinX(r)*sx-x,h+y-NSMaxY(r)*sy,NSWidth(r)*sx,NSHeight(r)*sy);
        CGContextFillRect(masked, CGRectIntegral(area));
    }
    if (masked) {
        CGImageRelease(crop);
        crop = CGBitmapContextCreateImage(masked);
        CGContextRelease(masked);
        if (!crop) return nil;
    }
    CGFloat scale = MIN(1,1440/MAX(w,h));
    CrabSnip *result = nil;
    for (int attempt=0; attempt<6 && !result; ++attempt,scale*=.72) {
        @autoreleasepool {
            size_t width = MAX(1, (size_t)floor(w*scale)), height = MAX(1, (size_t)floor(h*scale));
            CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            CGContextRef cg = CGBitmapContextCreate(NULL, width, height, 8, width*4, space,
                kCGBitmapByteOrder32Little | (uint32_t)kCGImageAlphaPremultipliedFirst);
            CGColorSpaceRelease(space);
            if (!cg) break;
            CGRect bounds = CGRectMake(0,0,width,height);
            CGContextSetRGBFillColor(cg,1,1,1,1);
            CGContextFillRect(cg,bounds);
            CGContextSetInterpolationQuality(cg,kCGInterpolationHigh);
            CGContextDrawImage(cg,bounds,crop);
            CGContextTranslateCTM(cg,0,height);
            // Negate the floating-point scale, never the unsigned pixel count.
            CGContextScaleCTM(cg,width*sx/w,-(height*sy/h));
            CGContextTranslateCTM(cg,-x/sx,-y/sy);
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:cg flipped:YES];
            for (CrabMark *mark in marks) if (mark.ink!=InkRedact) [mark draw];
            // An opaque redaction always covers ink added after it.
            for (CrabMark *mark in marks) if (mark.ink==InkRedact) [mark draw];
            [NSGraphicsContext restoreGraphicsState];
            CGImageRef image = CGBitmapContextCreateImage(cg);
            CGContextRelease(cg);
            if (!image) break;
            NSString *png = Snapshot(image,nil,@"Snip")[@"screenshot"][@"data"];
            CGImageRelease(image);
            if (!png.length || png.length > 524288) continue;
            NSData *bytes = [[NSData alloc] initWithBase64EncodedString:png options:0];
            NSImage *preview = [[NSImage alloc] initWithData:bytes];
            if (!preview || !bytes.length || bytes.length > 384 * 1024) continue;
            result = [CrabSnip new];
            result.png = png;
            result.receipt = @{@"width":@(width), @"height":@(height), @"bytes":@(bytes.length)};
            result.preview = preview;
        }
    }
    CGImageRelease(crop);
    return result;
}

// Exercise the actual AppKit export rather than a duplicate transform in the
// test. No browser window, real page, clipboard or persistent file is used.
uint64_t crab_ui_check_snip(uint64_t scale) {
    @autoreleasepool {
        if (scale!=1 && scale!=2) return 0;
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:100*scale
            pixelsHigh:80*scale bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
            colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        rep.size = NSMakeSize(100,80);
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [NSColor.greenColor setFill];
        NSRectFill(NSMakeRect(0,0,100,80));
        [NSColor.blueColor setFill];
        NSRectFill(NSMakeRect(0,0,100,30));
        [NSGraphicsContext restoreGraphicsState];
        NSImage *image = [[NSImage alloc] initWithSize:rep.size];
        [image addRepresentation:rep];
        CrabMark *cover = [CrabMark new], *box = [CrabMark new];
        cover.ink = InkRedact;
        cover.start = NSMakePoint(65,26);
        cover.end = NSMakePoint(48,15);
        box.ink = InkBox;
        box.start = NSMakePoint(20,20);
        box.end = NSMakePoint(56,36);
        CrabSnip *snip = FlattenSnip(image,rep.size,NSMakeRect(10,10,60,32),@[cover,box]);
        NSBitmapImageRep *png = [NSBitmapImageRep imageRepWithData:[[NSData alloc] initWithBase64EncodedString:snip.png options:0]];
        if (png.pixelsWide != 60*(NSInteger)scale || png.pixelsHigh != 32*(NSInteger)scale) return 0;
        NSColor *(^color)(NSInteger,NSInteger) = ^NSColor *(NSInteger x, NSInteger y) {
            return [[png colorAtX:x*scale y:y*scale] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        };
        NSColor *mask = color(46,10), *ink = color(24,10);
        return color(1,1).greenComponent>.9 && ink.redComponent>.8 && ink.greenComponent<.4 &&
            mask.alphaComponent==1 && mask.redComponent==0 && mask.greenComponent==0 && mask.blueComponent==0;
    }
}

static void BeginSnip(CrabWindowController *ui);

@interface CrabMarkup : NSView
@property(nonatomic,weak) CrabWindowController *owner;
@property(nonatomic,weak) WKWebView *web;
@property(nonatomic,copy) NSDictionary *source;
@property(nonatomic) NSUInteger intent, strokePoints;
@property(nonatomic) NSSize viewport;
@property(nonatomic,strong) NSImage *frozen;
@property(nonatomic,strong) NSMutableArray<CrabMark *> *marks;
@property(nonatomic,strong) CrabMark *drawing;
@property(nonatomic) NSRect crop, previousCrop;
@property(nonatomic) NSPoint down;
@property(nonatomic) BOOL selecting, rendering;
@property(nonatomic,strong) CrabSnip *review;
@property(nonatomic,strong) NSSegmentedControl *tools;
@property(nonatomic,strong) NSButton *undo, *preview;
@property(nonatomic,strong) NSTextField *hint;
@property(nonatomic,strong) NSView *bar, *card;
@property(nonatomic,strong) NSAlert *details;
@end

@implementation CrabMarkup
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)current {
    CrabWindowController *ui = _owner;
    return ui && ui->_markup == self && CaptureCurrent(ui,_source,_web,_intent) &&
        _web.window == ui->_window && _web.superview == self.superview && NSEqualSizes(_web.bounds.size,_viewport);
}
- (BOOL)chosen {
    return [self current] && ChosenWindow(self.window);
}
- (BOOL)ownsFocus {
    NSResponder *focus = self.window.firstResponder;
    return [focus isKindOfClass:NSView.class] && [(NSView *)focus isDescendantOf:self];
}
- (void)resetCursorRects {
    if (!_review && _frozen) [self addCursorRect:self.bounds cursor:NSCursor.crosshairCursor];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    CrabWindowController *ui = _owner;
    if (ui && ui->_markup == self && !NSEqualSizes(size,_viewport)) StopMarkup(ui);
}
- (void)drawRect:(NSRect)dirty {
    [NSColor.windowBackgroundColor setFill];
    NSRectFill(dirty);
    if (_frozen) [_frozen drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    if (!_frozen || _review) {
        [[NSColor colorWithWhite:0 alpha:.54] setFill];
        NSRectFillUsingOperation(self.bounds,NSCompositingOperationSourceOver);
        return;
    }
    NSBezierPath *veil = [NSBezierPath bezierPathWithRect:self.bounds];
    veil.windingRule = NSWindingRuleEvenOdd;
    if (!NSIsEmptyRect(_crop)) [veil appendBezierPathWithRect:_crop];
    [[NSColor colorWithWhite:0 alpha:.34] setFill];
    [veil fill];
    if (!NSIsEmptyRect(_crop)) {
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(_crop);
        for (CrabMark *mark in _marks) if (mark.ink!=InkRedact) [mark draw];
        [_drawing draw];
        for (CrabMark *mark in _marks) if (mark.ink==InkRedact) [mark draw];
        [NSGraphicsContext restoreGraphicsState];
        [NSColor.whiteColor setStroke];
        [NSBezierPath strokeRect:NSInsetRect(_crop,-1.5,-1.5)];
        [[NSColor colorWithSRGBRed:.08 green:.49 blue:1 alpha:1] setStroke];
        [NSBezierPath strokeRect:NSInsetRect(_crop,-.5,-.5)];
    }
}
- (void)update {
    BOOL ready = NSWidth(_crop)>=4 && NSHeight(_crop)>=4;
    for (NSInteger i=1; i<=InkRedact; ++i) [_tools setEnabled:ready forSegment:i];
    _undo.enabled = !_rendering && _marks.count>0;
    _preview.enabled = ready && !_rendering;
    if (!_frozen) _hint.stringValue = @"Capturing this page…";
    else if (_rendering) _hint.stringValue = @"Preparing preview…";
    else if (!ready) _hint.stringValue = @"Drag to select an area  ·  Space for the whole view";
    else _hint.stringValue = [NSString stringWithFormat:@"%.0f × %.0f pt   ·   %@",
        NSWidth(_crop), NSHeight(_crop), _tools.selectedSegment == InkCrop ? @"Drag again to adjust the area" :
        _tools.selectedSegment == InkRedact ? @"Cover private details with solid black" : @"Draw inside the selection"];
    self.needsDisplay = YES;
}
- (void)positionBar {
    CGFloat margin = 12;
    CGFloat x = floor((NSWidth(self.bounds)-NSWidth(_bar.frame))/2);
    CGFloat y = margin;
    if (!NSIsEmptyRect(_crop) && NSMinY(_crop)<NSHeight(_bar.frame)+margin+8 && NSMaxY(_crop)<NSHeight(self.bounds)-NSHeight(_bar.frame)-margin)
        y = NSHeight(self.bounds)-NSHeight(_bar.frame)-margin;
    [_bar setFrameOrigin:NSMakePoint(x,y)];
}
- (NSView *)panel:(NSSize)size {
    NSVisualEffectView *panel = [[CrabPanelView alloc] initWithFrame:NSMakeRect(0,0,size.width,size.height)];
    panel.wantsLayer = YES;
    panel.layer.cornerRadius = 13;
    panel.layer.masksToBounds = YES;
    return panel;
}
- (void)prepare {
    _marks = [NSMutableArray array];
    self.accessibilityLabel = @"Snip selection. Drag a rectangle or press Space, then use arrow keys to move, Shift and arrows to resize. Return previews. Escape cancels.";
    _bar = [self panel:NSMakeSize(MIN(474,NSWidth(self.bounds)-12),73)];
    CGFloat width = NSWidth(_bar.frame);
    _tools = [NSSegmentedControl segmentedControlWithLabels:@[@"Crop",@"Pen",@"Arrow",@"Box",@"Redact"] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(changeTool:)];
    _tools.selectedSegment = InkCrop;
    _tools.accessibilityLabel = @"Drawing tool";
    _tools.frame = NSMakeRect(9,33,width-52,30);
    [_bar addSubview:_tools];
    _undo = ShareIcon(@"arrow.uturn.backward",@"Undo drawing",self,@selector(undoMark:));
    _undo.frame = NSMakeRect(width-40,35,30,30);
    [_bar addSubview:_undo];
    NSButton *details = ShareIcon(@"rectangle.dashed",@"Capture details",self,@selector(captureDetails:));
    details.frame = NSMakeRect(8,4,27,27);
    [_bar addSubview:details];
    _hint = [NSTextField labelWithString:@""];
    _hint.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    _hint.frame = NSMakeRect(40,9,width-200,18);
    _hint.lineBreakMode = NSLineBreakByTruncatingTail;
    [_bar addSubview:_hint];
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancelOperation:)];
    cancel.frame = NSMakeRect(width-161,2,68,31);
    cancel.bordered = NO;
    [_bar addSubview:cancel];
    _preview = [NSButton buttonWithTitle:@"Preview" target:self action:@selector(previewImage:)];
    _preview.bezelColor = NSColor.controlAccentColor;
    _preview.keyEquivalent = @"\r";
    _preview.keyEquivalentModifierMask = 0;
    _preview.frame = NSMakeRect(width-95,1,90,32);
    [_bar addSubview:_preview];
    [self addSubview:_bar];
    [self positionBar];
    [self update];
    [self.window makeFirstResponder:self];
    [self.window invalidateCursorRectsForView:self];
}
- (void)changeTool:(id)sender {
    if (![self chosen]) return;
    [self update];
    [self.window makeFirstResponder:self];
}
- (void)undoMark:(id)sender {
    if (![self chosen] || _rendering || _review) return;
    if (_marks.count) [_marks removeLastObject];
    [self update];
    [self.window makeFirstResponder:self];
}
- (void)cancelOperation:(id)sender {
    if (!ChosenWindow(self.window)) return;
    if (_selecting || _drawing) {
        if (_selecting) _crop = _previousCrop;
        _drawing = nil;
        _selecting = NO;
        _bar.hidden = NO;
        [self update];
        return;
    }
    CrabWindowController *ui = _owner;
    if (ui && ui->_markup == self) StopMarkup(ui);
}
- (void)captureDetails:(id)sender {
    if (![self chosen] || _details || !_frozen || _review || _rendering) return;
    NSRect r = NSIsEmptyRect(_crop) ? self.bounds : _crop;
    NSArray *values = @[@(NSMinX(r)), @(NSMinY(r)), @(NSWidth(r)), @(NSHeight(r))];
    NSArray *labels = @[@"Left",@"Top",@"Width",@"Height"];
    NSMutableArray<NSTextField *> *fields = [NSMutableArray array];
    NSView *form = [[NSView alloc] initWithFrame:NSMakeRect(0,0,300,120)];
    for (NSInteger i=0; i<4; ++i) {
        NSTextField *label = [NSTextField labelWithString:labels[i]];
        label.frame = NSMakeRect(0,97-i*30,90,20);
        [form addSubview:label];
        NSTextField *field = [NSTextField textFieldWithString:[values[i] stringValue]];
        field.accessibilityLabel = labels[i];
        field.frame = NSMakeRect(96,94-i*30,190,24);
        [form addSubview:field];
        [fields addObject:field];
    }
    _details = [NSAlert new];
    _details.messageText = @"Capture details";
    _details.informativeText = [NSString stringWithFormat:@"Choose a rectangle within the %.0f × %.0f point view. Measure from its top left.",NSWidth(self.bounds),NSHeight(self.bounds)];
    _details.accessoryView = form;
    [_details addButtonWithTitle:@"Set Area"];
    [_details addButtonWithTitle:@"Cancel"];
    _details.window.initialFirstResponder = fields.firstObject;
    [_details beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        NSWindow *sheet = self.details.window;
        self.details = nil;
        AfterSheet(self.owner, self.window, sheet, ^{
            if (![self current]) return;
            if (self.window.firstResponder == self.window) [self.window makeFirstResponder:self];
            if (response != NSAlertFirstButtonReturn) return;
            NSInteger v[4] = {0};
            BOOL valid = YES;
            for (NSUInteger i=0; i<4; ++i) {
                NSScanner *scan = [NSScanner scannerWithString:fields[i].stringValue];
                if (![scan scanInteger:&v[i]] || !scan.isAtEnd || v[i]<0 || v[i]>100000) valid = NO;
            }
            NSRect area = NSMakeRect(v[0],v[1],v[2],v[3]);
            if (!valid || v[2]<4 || v[3]<4 || !NSContainsRect(self.bounds,area)) {
                self.hint.stringValue = @"Area must fit within the page.";
                return;
            }
            self.crop = area;
            [self positionBar];
            [self update];
        });
    }];
}
- (NSPoint)point:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSRect r = _drawing ? _crop : self.bounds;
    return NSMakePoint(MAX(NSMinX(r),MIN(NSMaxX(r),p.x)),MAX(NSMinY(r),MIN(NSMaxY(r),p.y)));
}
- (void)mouseDown:(NSEvent *)event {
    if (_review || _rendering || !_frozen || ![self current]) return;
    [self.window makeFirstResponder:self];
    _down = [self point:event];
    if (_tools.selectedSegment==InkCrop) {
        _selecting = YES;
        _previousCrop = _crop;
        _crop = NSZeroRect;
    } else {
        if (!NSPointInRect(_down,_crop)) return;
        if (_marks.count>=100) { _hint.stringValue=@"100 marks · Undo a mark to continue."; return; }
        _drawing = [CrabMark new];
        _drawing.ink = _tools.selectedSegment;
        _drawing.start = _drawing.end = _down;
        _drawing.stroke = [NSBezierPath bezierPath];
        [_drawing.stroke moveToPoint:_down];
        _strokePoints = 0;
    }
    _bar.hidden = YES;
    self.needsDisplay = YES;
}
- (void)mouseDragged:(NSEvent *)event {
    NSPoint p = [self point:event];
    if (_selecting) _crop = MarkBounds(_down,p);
    if (_drawing) {
        _drawing.end = p;
        if (_drawing.ink==InkPen && _strokePoints++<4096) [_drawing.stroke lineToPoint:p];
    }
    self.needsDisplay = YES;
}
- (void)mouseUp:(NSEvent *)event {
    if (!_selecting && !_drawing) return;
    [self mouseDragged:event];
    if (_selecting && (NSWidth(_crop)<4 || NSHeight(_crop)<4)) _crop = _previousCrop;
    if (_drawing) [_marks addObject:_drawing];
    _drawing = nil;
    _selecting = NO;
    _bar.hidden = NO;
    [self positionBar];
    [self update];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (![self ownsFocus] || ![self chosen]) return NO;
    if ((event.modifierFlags & NSEventModifierFlagCommand) && [event.charactersIgnoringModifiers isEqual:@"z"] && !_review) {
        [self undoMark:nil];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
- (void)keyDown:(NSEvent *)event {
    if (![self ownsFocus] || ![self chosen]) return;
    if (event.keyCode==53) { [self cancelOperation:nil]; return; }
    if (!_frozen || _rendering) return;
    if (event.keyCode==36 || event.keyCode==76) {
        if (_review) [self attach:nil]; else [self previewImage:nil];
        return;
    }
    if (_review) { [super keyDown:event]; return; }
    NSString *key = event.charactersIgnoringModifiers.lowercaseString;
    if ([key isEqual:@"d"]) { [self captureDetails:nil]; return; }
    if ([key isEqual:@" "]) _crop = self.bounds;
    else if (event.keyCode>=123 && event.keyCode<=126) {
        if (NSIsEmptyRect(_crop)) _crop = NSInsetRect(self.bounds,NSWidth(self.bounds)/4,NSHeight(self.bounds)/4);
        CGFloat step = (event.modifierFlags & NSEventModifierFlagOption) ? 10 : 1;
        CGFloat dx = event.keyCode==123 ? -step : event.keyCode==124 ? step : 0;
        CGFloat dy = event.keyCode==126 ? -step : event.keyCode==125 ? step : 0;
        NSRect r = _crop;
        if (event.modifierFlags & NSEventModifierFlagShift) {
            r.size.width += dx;
            r.size.height += dy;
        } else r = NSOffsetRect(r,dx,dy);
        if (NSContainsRect(self.bounds,r) && NSWidth(r)>=4 && NSHeight(r)>=4) _crop = r;
    } else {
        NSUInteger tool = [@[@"c",@"p",@"a",@"b",@"r"] indexOfObject:key];
        if (tool==NSNotFound || ![_tools isEnabledForSegment:(NSInteger)tool]) { [super keyDown:event]; return; }
        _tools.selectedSegment = (NSInteger)tool;
    }
    [self positionBar];
    [self update];
}
- (void)edit:(id)sender {
    if (![self chosen]) return;
    [_card removeFromSuperview];
    _card = nil;
    _review = nil;
    _bar.hidden = NO;
    [self.window makeFirstResponder:self];
    [self.window invalidateCursorRectsForView:self];
    [self update];
}
- (void)retake:(id)sender {
    CrabWindowController *ui = _owner;
    if (![self chosen]) return;
    StopMarkup(ui);
    BeginSnip(ui);
}
- (void)attach:(id)sender {
    if (![self chosen] || !_review) return;
    CrabWindowController *ui = _owner;
    if (!gClipDrafts[ui->_activeTab].snip) {
        NSUInteger count = gSentSnips.count;
        for (CrabClipDraft *item in gClipDrafts.allValues) if (item.snip) count++;
        if (count >= 24) {
            PanelNotice(ui->_window, @"There are 24 open snips. Remove a draft snip or cancel a waiting request, then try again.");
            return;
        }
    }
    CrabClipDraft *draft = DraftForPage(_source);
    draft.snip = _review;
    draft.anchor = NSZeroRect;
    StopMarkup(ui);
    ClipsChanged(ui->_activeTab);
    if (ui->_chatPane.hidden || ui->_workSwitcher.selectedSegment == 1) { ReviewClips(ui,nil); return; }
    [ui->_window makeFirstResponder:ui->_chatInput];
}
- (void)showReview {
    _bar.hidden = YES;
    CGFloat w = MIN(548,NSWidth(self.bounds)-24), h = MIN(414,NSHeight(self.bounds)-24);
    _card = [self panel:NSMakeSize(w,h)];
    [_card setFrameOrigin:NSMakePoint(floor((NSWidth(self.bounds)-w)/2), floor((NSHeight(self.bounds)-h)/2))];
    NSTextField *title = [NSTextField labelWithString:ActiveProfileIncognito(_owner) ? @"Private snip · In memory" : @"Review snip"];
    title.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    title.frame = NSMakeRect(16,h-36,w-150,22);
    [_card addSubview:title];
    NSTextField *size = [NSTextField labelWithString:_review.dimensions];
    size.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
    size.alignment = NSTextAlignmentRight;
    size.frame = NSMakeRect(w-146,h-34,130,20);
    [_card addSubview:size];
    NSTextField *site = [NSTextField labelWithString:WebOrigin(_web.URL)];
    site.font = [NSFont systemFontOfSize:11];
    site.textColor = NSColor.secondaryLabelColor;
    site.lineBreakMode = NSLineBreakByTruncatingMiddle;
    site.frame = NSMakeRect(16,h-53,w-32,18);
    site.toolTip = _source[@"url"];
    [_card addSubview:site];
    NSImageView *image = [NSImageView imageViewWithImage:_review.preview];
    image.frame = NSMakeRect(14,54,w-28,h-112);
    image.imageScaling = NSImageScaleProportionallyDown;
    image.accessibilityLabel = [@"Image to attach, " stringByAppendingString:_review.dimensions];
    [_card addSubview:image];
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancelOperation:)];
    cancel.frame = NSMakeRect(9,9,67,32);
    cancel.bordered = NO;
    NSButton *edit = [NSButton buttonWithTitle:@"Edit" target:self action:@selector(edit:)];
    edit.frame = NSMakeRect(75,9,56,32);
    NSButton *retake = [NSButton buttonWithTitle:@"Retake" target:self action:@selector(retake:)];
    retake.frame = NSMakeRect(132,9,74,32);
    NSButton *attach = [NSButton buttonWithTitle:@"Attach to Chat" target:self action:@selector(attach:)];
    attach.frame = NSMakeRect(w-146,8,136,34);
    attach.bezelColor = NSColor.controlAccentColor;
    attach.keyEquivalent = @"\r";
    attach.keyEquivalentModifierMask = 0;
    for (NSButton *button in @[cancel,edit,retake,attach]) [_card addSubview:button];
    [self addSubview:_card];
    [self.window invalidateCursorRectsForView:self];
    self.needsDisplay = YES;
}
- (void)previewImage:(id)sender {
    if (![self chosen] || !_preview.enabled || _review || _rendering) return;
    _rendering = YES;
    [self update];
    // Render from this immutable image/geometry, never from a second capture.
    NSImage *image = _frozen;
    NSSize viewport = _viewport;
    NSRect area = _crop;
    NSArray *marks = _marks.copy;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        CrabSnip *snip = FlattenSnip(image,viewport,area,marks);
        dispatch_async(dispatch_get_main_queue(), ^{
            CrabWindowController *ui = self.owner;
            if (!ui || ui->_markup != self) return;
            if (![self current]) { StopMarkup(ui); return; }
            self.rendering = NO;
            if (!snip) {
                [self update];
                self.hint.stringValue = @"Image too large. Try a smaller area.";
                return;
            }
            self.review = snip;
            [self showReview];
        });
    });
}
@end

static void StopMarkup(CrabWindowController *ui) {
    if (!ui || !ui->_markup) return;
    CrabMarkup *editor = ui->_markup;
    BOOL restore = !ui->_retired && ui->_activeTab.length && ChosenWindow(ui->_window) && [editor ownsFocus] &&
        editor.web.window == ui->_window && editor.web == gViews[ui->_activeTab];
    ui->_markup = nil;
    if (editor.details && ui->_window.attachedSheet==editor.details.window)
        [ui->_window endSheet:editor.details.window returnCode:NSAlertSecondButtonReturn];
    [editor removeFromSuperview];
    if (restore) [ui->_window makeFirstResponder:editor.web];
}

static void BeginSnip(CrabWindowController *ui) {
    if (!ui || ui->_retired || !ChosenWindow(ui->_window) || ui->_pageConsent || ui->_chooser) return;
    if (ui->_markup) { StopMarkup(ui); return; }
    CrabWebView *web = ui->_activeTab.length ? (id)gViews[ui->_activeTab] : nil;
    if (TransientAddress(web.URL.absoluteString)) { PanelNotice(ui->_window, @"Finish signing in before sharing this page."); return; }
    if (web.window != ui->_window || web.loading || !WebOrigin(web.URL).length) {
        PanelNotice(ui->_window, @"Open a web page and let it finish loading before using Snip.");
        return;
    }
    if (NSWidth(web.bounds)<386 || NSHeight(web.bounds)<240) {
        PanelNotice(ui->_window, @"Make the page pane larger to use Snip.");
        return;
    }
    PageError(ui, web, nil);
    CrabMarkup *editor = [[CrabMarkup alloc] initWithFrame:web.frame];
    editor.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    editor.viewport = web.bounds.size;
    editor.web = web;
    editor.owner = ui;
    editor.intent = ++ui->_captureIntent;
    editor.source = PageSource(ui,web);
    ui->_markup = editor;
    [web.superview addSubview:editor positioned:NSWindowAbove relativeTo:web];
    [editor prepare];
    WKSnapshotConfiguration *config = [WKSnapshotConfiguration new];
    config.rect = web.bounds;
    config.afterScreenUpdates = YES;
    CGFloat limit = 4096 / MAX(web.window.backingScaleFactor,1);
    config.snapshotWidth = @(NSWidth(web.bounds)*MIN(1,limit/MAX(NSWidth(web.bounds),NSHeight(web.bounds))));
    [web takeSnapshotWithConfiguration:config completionHandler:^(NSImage *shot, NSError *error) {
        if (ui->_markup != editor) return;
        if (![editor current]) { StopMarkup(ui); return; }
        if (error || !shot) {
            StopMarkup(ui);
            PageError(ui, web, @"Couldn’t capture the page. Try Snip again.");
            return;
        }
        editor.frozen = shot;
        [editor update];
        [editor.window invalidateCursorRectsForView:editor];
    }];
}
