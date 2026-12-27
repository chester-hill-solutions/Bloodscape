// Embed the tracked source image at link time so the standalone Blood binary
// does not depend on its launch directory or a copied runtime asset.
__asm__(
    ".section __DATA,__const\n"
    ".globl _crab_brand_image_start\n"
    "_crab_brand_image_start:\n"
    ".incbin \"output/imagegen/Crab.iconset/icon_256x256.png\"\n"
    ".globl _crab_brand_image_end\n"
    "_crab_brand_image_end:\n"
    ".previous\n"
);

extern const unsigned char crab_brand_image_start[];
extern const unsigned char crab_brand_image_end[];

static NSImage *CrabBrandImage(void) {
    static NSImage *mark;
    if (!mark) mark = [[NSImage alloc] initWithData:[NSData dataWithBytes:crab_brand_image_start
        length:(uintptr_t)crab_brand_image_end - (uintptr_t)crab_brand_image_start]];
    return mark;
}

// A native start surface over a blank view. It never navigates to a service,
// injects browser history into page content or creates a second address field.
@interface CrabStartView : NSView
@property(nonatomic,strong) NSImageView *mark;
@property(nonatomic,strong) NSTextField *name, *hint;
@property(nonatomic,copy) NSArray<NSButton *> *links;
@end

@implementation CrabStartView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    [NSColor.windowBackgroundColor setFill];
    NSRectFill(dirty);
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}
- (instancetype)initWithFrame:(NSRect)frame controller:(CrabWindowController *)ui {
    if (!(self=[super initWithFrame:frame])) return nil;
    self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    BOOL private = ActiveProfileIncognito(ui);
    self.accessibilityLabel = private ? @"Private start page" : @"Start page";
    _mark = [NSImageView imageViewWithImage:private ?
        SymbolImage(@"hand.raised.fill",@"",38,NSFontWeightRegular,NSColor.systemPurpleColor) : CrabBrandImage()];
    _mark.imageScaling = NSImageScaleProportionallyUpOrDown;
    _name = [NSTextField labelWithString:private ? @"Private browsing" : @"CrabScape"];
    _name.font = [NSFont systemFontOfSize:29 weight:NSFontWeightBold];
    _name.alignment = NSTextAlignmentCenter;
    _hint = [NSTextField wrappingLabelWithString:private ?
        @"This space won’t save your browsing history. Files you download stay on this Mac." :
        @"To ask about a passage, highlight it and choose Share with Agent from the right-click menu."];
    _hint.alignment = NSTextAlignmentCenter;
    _hint.textColor = NSColor.secondaryLabelColor;
    _hint.font = [NSFont systemFontOfSize:13];
    for (NSView *view in @[_name,_mark,_hint]) [self addSubview:view];
    NSMutableArray *links = [NSMutableArray array];
    for (NSArray *row in @[
        @[@"magnifyingglass",@"Search or enter a website",@"⌘L",NSStringFromSelector(@selector(focusLocation:))],
        @[@"macwindow.on.rectangle",@"Switch to Tab",@"⇧⌘O",NSStringFromSelector(@selector(showTabs:))],
        @[@"command",@"Command Palette",@"⌘K",NSStringFromSelector(@selector(showCommands:))],
        @[@"person.crop.circle.badge.plus",@"Connect an Agent…",@"",NSStringFromSelector(@selector(showSetup:))]
    ]) {
        if (private && links.count==3) break;
        NSButton *button = [NSButton buttonWithTitle:row[1] target:ui action:NSSelectorFromString(row[3])];
        BOOL primary = !links.count;
        button.image = SymbolImage(row[0],@"",14,NSFontWeightMedium,
            primary ? NSColor.controlAccentColor : NSColor.secondaryLabelColor);
        button.imagePosition = NSImageLeading;
        button.imageHugsTitle = YES;
        button.bezelStyle = primary ? NSBezelStyleRounded : NSBezelStyleInline;
        button.bordered = primary;
        button.controlSize = NSControlSizeLarge;
        button.alignment = NSTextAlignmentLeft;
        button.focusRingType = NSFocusRingTypeExterior;
        button.toolTip = [row[2] length] ? [NSString stringWithFormat:@"%@ (%@)",row[1],row[2]] : row[1];
        button.accessibilityLabel = button.toolTip;
        if ([row[2] length]) {
            NSTextField *key = [NSTextField labelWithString:row[2]];
            key.alignment = NSTextAlignmentRight;
            key.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
            key.textColor = NSColor.secondaryLabelColor;
            key.accessibilityElement = NO;
            key.tag = 1;
            [button addSubview:key];
        }
        [self addSubview:button];
        [links addObject:button];
    }
    _links = links;
    return self;
}
- (void)layout {
    [super layout];
    CGFloat w = NSWidth(self.bounds), h = NSHeight(self.bounds);
    CGFloat width = MIN(344,MAX(1,w-38));
    CGFloat left = floor((w-width)/2);
    _hint.hidden = h < 366 || width < 277;
    _mark.hidden = h < 292 || width < 210;
    _name.hidden = h < 240 || width < 173;
    CGFloat rowHeight = h < 240 ? 32 : 38;
    CGFloat y = floor(MAX(4,(h-(_links.count*rowHeight+(_mark.hidden ? 0 : 62)+
        (_name.hidden ? 0 : 58)+(_hint.hidden ? 0 : 63)+10))*.44));
    if (!_mark.hidden) { _mark.frame = NSMakeRect(floor((w-52)/2),y,52,52); y+=62; }
    if (!_name.hidden) {
        _name.font = [NSFont systemFontOfSize:width<250 ? 21 : 29 weight:NSFontWeightBold];
        _name.frame = NSMakeRect(left,y,width,40);
        y+=58;
    }
    for (NSButton *link in _links) {
        BOOL primary = link==_links.firstObject;
        CGFloat pad = primary ? 0 : 10;
        link.frame = NSMakeRect(left+pad,y,MAX(1,width-2*pad),rowHeight);
        link.font = [NSFont systemFontOfSize:width<274 ? 12 : 14 weight:primary ? NSFontWeightMedium : NSFontWeightRegular];
        NSView *key = [link viewWithTag:1];
        key.hidden = width < 274;
        key.frame = NSMakeRect(NSWidth(link.frame)-(primary ? 66 : 56),floor((rowHeight-18)/2),46,18);
        y+=rowHeight+(primary ? 10 : 0);
    }
    if (!_hint.hidden) _hint.frame = NSMakeRect(left+4,y+18,width-8,56);
}
@end

static void UpdateStartView(CrabWindowController *ui, WKWebView *web, NSString *url) {
    NSView *host = web.superview;
    if (![host isKindOfClass:CrabPaneView.class]) return;
    BOOL show = [url isEqual:@"about:blank"];
    for (NSView *child in host.subviews) {
        if ([child isKindOfClass:CrabStartView.class]) {
            if (!show) [child removeFromSuperview];
            return;
        }
    }
    if (!show) return;
    CrabStartView *start = [[CrabStartView alloc] initWithFrame:web.frame controller:ui];
    [host addSubview:start positioned:NSWindowAbove relativeTo:web];
}
