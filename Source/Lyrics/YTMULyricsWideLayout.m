#import "YTMULyricsWideLayout.h"

const CGFloat YTMULyricsPanelRegularMinWidth = 700.0;
const CGFloat YTMULyricsPanelRegularMinHeight = 600.0;

NSString *const YTMULyricsWideLayoutKey = @"lyricsWideLayout";
NSString *const YTMULyricsWideAlignmentKey = @"lyricsWideAlignment";
NSString *const YTMULyricsWideBackgroundKey = @"lyricsWideBackground";
NSString *const YTMULyricsWideControlsKey = @"lyricsWideControls";
NSString *const YTMULyricsWideImmersiveKey = @"lyricsWideImmersive";
NSString *const YTMULyricsKeepScreenOnKey = @"lyricsKeepScreenOn";

BOOL YTMULyricsPanelSizeIsRegular(CGSize size) {
    return size.width >= YTMULyricsPanelRegularMinWidth && size.height >= YTMULyricsPanelRegularMinHeight;
}

YTMULyricsPanelLayoutMode YTMULyricsPanelLayoutModeForSize(CGSize size, BOOL wideLayoutEnabled) {
    if (!wideLayoutEnabled) return YTMULyricsPanelLayoutModeCompact;
    BOOL landscape = size.width > size.height;
    if (YTMULyricsPanelSizeIsRegular(size)) return landscape ? YTMULyricsPanelLayoutModeWide : YTMULyricsPanelLayoutModeTall;
    return landscape ? YTMULyricsPanelLayoutModePhoneWide : YTMULyricsPanelLayoutModePhone;
}

BOOL YTMULyricsPanelLayoutModeIsLarge(YTMULyricsPanelLayoutMode mode) {
    return mode == YTMULyricsPanelLayoutModeWide || mode == YTMULyricsPanelLayoutModeTall;
}

BOOL YTMULyricsPanelLayoutModeIsPhone(YTMULyricsPanelLayoutMode mode) {
    return mode == YTMULyricsPanelLayoutModePhone || mode == YTMULyricsPanelLayoutModePhoneWide;
}

CGFloat YTMULyricsPanelFontScale(YTMULyricsPanelLayoutMode mode, BOOL immersive) {
    // Apple Music sets iPad lyrics at about 34 pt; the default text size
    // (22) lands there in the wide layout. On a phone it is about 26 pt.
    // Putting the phone's player away does not change the size: the lines
    // would re-wrap each time it hides or comes back.
    switch (mode) {
        case YTMULyricsPanelLayoutModeWide: return immersive ? 1.75 : 1.5;
        case YTMULyricsPanelLayoutModeTall: return immersive ? 1.65 : 1.4;
        case YTMULyricsPanelLayoutModePhone: return 1.18;
        case YTMULyricsPanelLayoutModePhoneWide: return immersive ? 1.3 : 1.1;
        default: return 1.0;
    }
}

CGFloat YTMULyricsPanelFollowAnchor(YTMULyricsPanelLayoutMode mode, BOOL immersive) {
    switch (mode) {
        case YTMULyricsPanelLayoutModeWide: return immersive ? 0.36 : 0.34;
        case YTMULyricsPanelLayoutModeTall: return immersive ? 0.36 : 0.38;
        case YTMULyricsPanelLayoutModePhone: return 0.38;
        case YTMULyricsPanelLayoutModePhoneWide: return 0.40;
        default: return 0.48;
    }
}

NSArray<NSValue *> *YTMULyricsSpreadFrames(CGRect row, NSUInteger count, CGFloat side) {
    NSMutableArray<NSValue *> *frames = [NSMutableArray arrayWithCapacity:count];
    CGFloat y = CGRectGetMinY(row) + floor((row.size.height - side) / 2.0);
    CGFloat step = count > 1 ? (row.size.width - side) / (CGFloat)(count - 1) : 0.0;
    for (NSUInteger idx = 0; idx < count; idx++) {
        CGFloat x = count > 1 ? CGRectGetMinX(row) + round(step * (CGFloat)idx) : CGRectGetMidX(row) - floor(side / 2.0);
        [frames addObject:[NSValue valueWithCGRect:CGRectMake(x, y, side, side)]];
    }
    return frames;
}

const NSUInteger YTMULyricsWideToolButtonCount = 4;

static CGFloat YTMUClamp(CGFloat value, CGFloat low, CGFloat high) {
    return MIN(high, MAX(low, value));
}

// Height of the lyrics' attribution line under the lyrics.
static const CGFloat kAttributionHeight = 18.0;
// Square tool buttons (top right of the lyrics, lyrics-only toggle at the
// bottom right) and how far they sit from the panel's right edge.
static const CGFloat kToolButtonSize = 32.0;
static const CGFloat kToolButtonGap = 10.0;
static const CGFloat kToolButtonEdge = 22.0;
// The ⋯ button at the end of the title row.
static const CGFloat kRowButtonSize = 30.0;
// The phone's bottom row of tool buttons, and how far a phone on its side
// keeps its tool buttons from the edge.
static const CGFloat kPhoneToolButtonSize = 38.0;
static const CGFloat kPhoneToolButtonEdge = 14.0;
// The cover in the phone's header row.
static const CGFloat kPhoneArtworkSize = 52.0;
// Grabber at the top centre: what you see is 36 × 5, what you can hit is
// this.
static const CGFloat kGrabberWidth = 72.0;
static const CGFloat kGrabberHeight = 24.0;

@interface YTMULyricsWideLayoutSpec ()
@property (nonatomic, readwrite) YTMULyricsPanelLayoutMode mode;
@property (nonatomic, readwrite) BOOL immersive;
@property (nonatomic, readwrite) CGRect artworkFrame;
@property (nonatomic, readwrite) CGRect titleFrame;
@property (nonatomic, readwrite) CGRect artistFrame;
@property (nonatomic, readwrite) CGRect menuButtonFrame;
@property (nonatomic, readwrite) CGRect controlsFrame;
@property (nonatomic, readwrite) CGRect lyricsFrame;
@property (nonatomic, readwrite) CGRect attributionFrame;
@property (nonatomic, readwrite) CGRect grabberFrame;
@property (nonatomic, readwrite) CGRect immersiveButtonFrame;
@property (nonatomic, readwrite, copy) NSArray<NSValue *> *toolButtonFrames;
@property (nonatomic, readwrite) CGRect routeButtonFrame;
@property (nonatomic, readwrite) CGRect toolRowFrame;
@property (nonatomic, readwrite) CGFloat toolButtonSide;
@property (nonatomic, readwrite) NSTextAlignment titleAlignment;
@property (nonatomic, readwrite) CGFloat titleFontSize;
@property (nonatomic, readwrite) CGFloat artistFontSize;
@end

@implementation YTMULyricsWideLayoutSpec

- (instancetype)init {
    self = [super init];
    if (self) _toolButtonFrames = @[];
    return self;
}

// Title and artist on the left of a row whose right end holds the ⋯ menu.
- (void)ytmu_layoutTitleRowAtX:(CGFloat)x y:(CGFloat)y width:(CGFloat)width {
    CGFloat titleH = ceil(self.titleFontSize * 1.25);
    CGFloat artistH = ceil(self.artistFontSize * 1.25);
    CGFloat rowH = titleH + 2.0 + artistH;
    CGFloat buttonY = y + floor((rowH - kRowButtonSize) / 2.0);
    CGFloat maxX = x + width;
    self.menuButtonFrame = CGRectMake(maxX - kRowButtonSize, buttonY, kRowButtonSize, kRowButtonSize);
    CGFloat textRight = CGRectGetMinX(self.menuButtonFrame) - 10.0;
    CGFloat textW = MAX(60.0, textRight - x);
    self.titleFrame = CGRectMake(x, y, textW, titleH);
    self.artistFrame = CGRectMake(x, CGRectGetMaxY(self.titleFrame) + 2.0, textW, artistH);
}

- (CGFloat)ytmu_titleRowHeight {
    return ceil(self.titleFontSize * 1.25) + 2.0 + ceil(self.artistFontSize * 1.25);
}

+ (instancetype)specForBounds:(CGSize)bounds
                   safeInsets:(UIEdgeInsets)safe
                         mode:(YTMULyricsPanelLayoutMode)mode
                    immersive:(BOOL)immersive
                showsControls:(BOOL)showsControls
              controlsHeight:(CGFloat)controlsHeight
               centeredLyrics:(BOOL)centered {
    YTMULyricsWideLayoutSpec *spec = [[self alloc] init];
    spec.mode = mode;
    spec.immersive = immersive;
    if (mode == YTMULyricsPanelLayoutModeCompact) return spec;

    CGFloat W = bounds.width;
    CGFloat H = bounds.height;
    spec.grabberFrame = CGRectMake(floor((W - kGrabberWidth) / 2.0), safe.top + 2.0, kGrabberWidth, kGrabberHeight);
    spec.titleAlignment = NSTextAlignmentLeft;
    if (mode == YTMULyricsPanelLayoutModePhone) {
        [spec ytmu_layoutPhoneForBounds:bounds safeInsets:safe playerHidden:immersive showsControls:showsControls controlsHeight:controlsHeight];
        return spec;
    }

    BOOL wide = mode == YTMULyricsPanelLayoutModeWide;
    BOOL phoneWide = mode == YTMULyricsPanelLayoutModePhoneWide;
    // Whole points everywhere: a fractional origin blurs the cover's edge.
    CGFloat margin = round(phoneWide ? YTMUClamp(W * 0.04, 20.0, 32.0)
                           : wide ? YTMUClamp(W * 0.045, 32.0, 64.0) : YTMUClamp(W * 0.06, 32.0, 64.0));
    CGFloat left = safe.left + margin;
    CGFloat right = W - safe.right - margin;
    CGFloat toolX = W - safe.right - (phoneWide ? kPhoneToolButtonEdge : kToolButtonEdge) - kToolButtonSize;
    CGFloat bottomEdge = H - safe.bottom;

    spec.immersiveButtonFrame = CGRectMake(toolX, bottomEdge - (phoneWide ? 12.0 : 18.0) - kToolButtonSize, kToolButtonSize, kToolButtonSize);
    spec.toolButtonSide = kToolButtonSize;
    spec.titleFontSize = phoneWide ? 16.0 : YTMUClamp(round(MIN(W, H) * 0.024), 17.0, 22.0);
    spec.artistFontSize = spec.titleFontSize - 1.0;

    CGFloat attributionY = bottomEdge - (phoneWide ? 10.0 : 16.0) - kAttributionHeight;
    CGFloat lyricsBottom = attributionY - 4.0;
    CGFloat toolTop = safe.top + (phoneWide ? 12.0 : 14.0);

    if (immersive) {
        // Cover and title shrink to a header row; the lyrics take the page.
        spec.titleFontSize = 17.0;
        spec.artistFontSize = 15.0;
        spec.artworkFrame = CGRectMake(left, safe.top + 12.0, 46.0, 46.0);
        CGFloat textX = CGRectGetMaxX(spec.artworkFrame) + 12.0;
        // The row stops short of the grabber at the top centre.
        CGFloat rowW = MIN(MIN(floor(W * 0.42), 440.0), floor((W - kGrabberWidth) / 2.0) - 12.0 - left);
        CGFloat rowY = CGRectGetMidY(spec.artworkFrame) - floor([spec ytmu_titleRowHeight] / 2.0);
        [spec ytmu_layoutTitleRowAtX:textX y:rowY width:MAX(120.0, rowW - (textX - left))];
        spec.controlsFrame = CGRectZero;

        CGFloat available = toolX - 12.0 - left;
        CGFloat lyricsW = MIN(available, 820.0);
        CGFloat lyricsX = centered ? left + floor((available - lyricsW) / 2.0)
                                   : left + (wide ? MIN(floor((available - lyricsW) / 2.0), 120.0) : 0.0);
        CGFloat lyricsTop = CGRectGetMaxY(spec.artworkFrame) + 10.0;
        spec.lyricsFrame = CGRectMake(lyricsX, lyricsTop, lyricsW, MAX(120.0, lyricsBottom - lyricsTop));
        spec.attributionFrame = CGRectMake(lyricsX, attributionY, MIN(lyricsW, toolX - 12.0 - lyricsX), kAttributionHeight);
    } else if (phoneWide) {
        // Wide in a phone's height: the cover gives way to the title row
        // and the player, never the other way round.
        CGFloat contentW = right - left;
        CGFloat leftW = floor(contentW * 0.40);
        CGFloat gap = round(YTMUClamp(contentW * 0.05, 24.0, 44.0));
        CGFloat rightX = left + leftW + gap;
        CGFloat top = safe.top + 16.0;
        CGFloat bottom = bottomEdge - 12.0;
        CGFloat available = bottom - top;
        CGFloat rowH = [spec ytmu_titleRowHeight];
        CGFloat below = 12.0 + rowH + (showsControls ? 6.0 + controlsHeight : 0.0);
        CGFloat side = floor(MIN(leftW, available - below));
        side = MAX(side, 72.0);
        CGFloat columnW = MIN(leftW, MAX(side, 260.0));
        CGFloat columnX = left + floor((leftW - columnW) / 2.0);
        CGFloat startY = top + MAX(0.0, floor((available - side - below) / 2.0));

        spec.artworkFrame = CGRectMake(columnX + floor((columnW - side) / 2.0), startY, side, side);
        [spec ytmu_layoutTitleRowAtX:columnX y:CGRectGetMaxY(spec.artworkFrame) + 12.0 width:columnW];
        CGFloat rowBottom = MAX(CGRectGetMaxY(spec.artistFrame), CGRectGetMaxY(spec.menuButtonFrame));
        spec.controlsFrame = showsControls ? CGRectMake(columnX, rowBottom + 6.0, columnW, controlsHeight) : CGRectZero;

        // Under the grabber, which the screen's centre puts over this column.
        CGFloat lyricsTop = CGRectGetMaxY(spec.grabberFrame) + 2.0;
        CGFloat lyricsW = MAX(200.0, MIN(toolX - 14.0, right) - rightX);
        lyricsW = MIN(lyricsW, 640.0);
        spec.lyricsFrame = CGRectMake(rightX, lyricsTop, lyricsW, MAX(120.0, lyricsBottom - lyricsTop));
        spec.attributionFrame = CGRectMake(rightX, attributionY, MIN(lyricsW, toolX - 12.0 - rightX), kAttributionHeight);
    } else if (wide) {
        CGFloat contentW = right - left;
        CGFloat leftW = floor(contentW * 0.385);
        CGFloat gap = round(YTMUClamp(contentW * 0.085, 48.0, 120.0));
        CGFloat rightX = left + leftW + gap;

        // Cover, title row and player as one block, centred in the height.
        CGFloat top = safe.top + 34.0;
        CGFloat bottom = bottomEdge - 20.0;
        CGFloat available = bottom - top;
        CGFloat rowH = [spec ytmu_titleRowHeight];
        CGFloat below = 22.0 + rowH + (showsControls ? 16.0 + controlsHeight : 0.0);
        CGFloat side = floor(MIN(leftW, available - below));
        side = MAX(side, 140.0);
        CGFloat columnW = MIN(leftW, MAX(side, 300.0));
        CGFloat columnX = left + floor((leftW - columnW) / 2.0);
        CGFloat startY = top + MAX(0.0, floor((available - side - below) / 2.0));

        spec.artworkFrame = CGRectMake(columnX + floor((columnW - side) / 2.0), startY, side, side);
        [spec ytmu_layoutTitleRowAtX:columnX y:CGRectGetMaxY(spec.artworkFrame) + 22.0 width:columnW];
        CGFloat rowBottom = MAX(CGRectGetMaxY(spec.artistFrame), CGRectGetMaxY(spec.menuButtonFrame));
        spec.controlsFrame = showsControls ? CGRectMake(columnX, rowBottom + 16.0, columnW, controlsHeight) : CGRectZero;

        CGFloat lyricsTop = safe.top + 10.0;
        CGFloat lyricsW = MAX(200.0, MIN(toolX - 16.0, right) - rightX);
        lyricsW = MIN(lyricsW, 720.0);
        spec.lyricsFrame = CGRectMake(rightX, lyricsTop, lyricsW, MAX(120.0, lyricsBottom - lyricsTop));
        spec.attributionFrame = CGRectMake(rightX, attributionY, MIN(lyricsW, toolX - 12.0 - rightX), kAttributionHeight);
    } else {
        // Tall: cover on the left of a band across the top, title row and
        // player beside it, lyrics underneath.
        CGFloat top = safe.top + 34.0;
        CGFloat side = YTMUClamp(floor(W * 0.30), 180.0, 300.0);
        CGFloat textX = left + side + 28.0;
        CGFloat textW = MAX(160.0, right - textX);
        CGFloat rowH = [spec ytmu_titleRowHeight];
        CGFloat blockH = rowH + (showsControls ? 14.0 + controlsHeight : 0.0);
        CGFloat bandH = MAX(side, blockH);
        spec.artworkFrame = CGRectMake(left, top + floor((bandH - side) / 2.0), side, side);
        CGFloat blockY = top + floor((bandH - blockH) / 2.0);
        [spec ytmu_layoutTitleRowAtX:textX y:blockY width:textW];
        CGFloat rowBottom = MAX(CGRectGetMaxY(spec.artistFrame), CGRectGetMaxY(spec.menuButtonFrame));
        spec.controlsFrame = showsControls ? CGRectMake(textX, rowBottom + 14.0, MIN(textW, 480.0), controlsHeight) : CGRectZero;

        CGFloat lyricsTop = top + bandH + 24.0;
        toolTop = lyricsTop + 2.0;
        CGFloat available = toolX - 16.0 - left;
        CGFloat lyricsW = MIN(available, 720.0);
        CGFloat lyricsX = centered ? left + floor((available - lyricsW) / 2.0) : left;
        spec.lyricsFrame = CGRectMake(lyricsX, lyricsTop, lyricsW, MAX(120.0, lyricsBottom - lyricsTop));
        spec.attributionFrame = CGRectMake(lyricsX, attributionY, MIN(lyricsW, toolX - 12.0 - lyricsX), kAttributionHeight);
    }

    // A phone on its side stacks AirPlay among them: source, size,
    // translation, AirPlay, up next.
    CGFloat toolGap = phoneWide ? 8.0 : kToolButtonGap;
    NSUInteger slots = YTMULyricsWideToolButtonCount + (phoneWide ? 1 : 0);
    NSMutableArray<NSValue *> *column = [NSMutableArray array];
    for (NSUInteger idx = 0; idx < slots; idx++) {
        CGRect frame = CGRectMake(toolX, toolTop + (CGFloat)idx * (kToolButtonSize + toolGap), kToolButtonSize, kToolButtonSize);
        [column addObject:[NSValue valueWithCGRect:frame]];
    }
    if (phoneWide) {
        spec.routeButtonFrame = column[3].CGRectValue;
        [column removeObjectAtIndex:3];
    }
    spec.toolButtonFrames = column;
    return spec;
}

// Phone, portrait: the grabber, a header row, the lyrics, and the player
// over a row of tool buttons at the bottom.
- (void)ytmu_layoutPhoneForBounds:(CGSize)bounds
                       safeInsets:(UIEdgeInsets)safe
                     playerHidden:(BOOL)playerHidden
                    showsControls:(BOOL)showsControls
                   controlsHeight:(CGFloat)controlsHeight {
    CGFloat W = bounds.width;
    CGFloat H = bounds.height;
    CGFloat margin = round(YTMUClamp(W * 0.064, 20.0, 28.0));
    CGFloat left = safe.left + margin;
    CGFloat right = W - safe.right - margin;
    CGFloat contentW = MAX(120.0, right - left);
    self.titleFontSize = 17.0;
    self.artistFontSize = 15.0;
    self.toolButtonSide = kPhoneToolButtonSize;
    self.immersiveButtonFrame = CGRectZero;

    self.artworkFrame = CGRectMake(left, safe.top + 26.0, kPhoneArtworkSize, kPhoneArtworkSize);
    CGFloat textX = CGRectGetMaxX(self.artworkFrame) + 12.0;
    CGFloat rowY = CGRectGetMidY(self.artworkFrame) - floor([self ytmu_titleRowHeight] / 2.0);
    [self ytmu_layoutTitleRowAtX:textX y:rowY width:MAX(120.0, right - textX)];

    // Above the home indicator, or off the bottom edge on a phone with a
    // home button.
    CGFloat base = H - safe.bottom - (safe.bottom > 0.0 ? 4.0 : 14.0);
    self.toolRowFrame = CGRectMake(left, base - kPhoneToolButtonSize, contentW, kPhoneToolButtonSize);
    NSArray<NSValue *> *spots = YTMULyricsSpreadFrames(self.toolRowFrame, YTMULyricsWideToolButtonCount + 1, kPhoneToolButtonSize);
    self.toolButtonFrames = @[spots[0], spots[1], spots[2], spots[4]];
    self.routeButtonFrame = spots[3].CGRectValue;
    CGFloat playerTop = CGRectGetMinY(self.toolRowFrame);
    self.controlsFrame = CGRectZero;
    if (showsControls) {
        self.controlsFrame = CGRectMake(left, CGRectGetMinY(self.toolRowFrame) - 12.0 - controlsHeight, contentW, controlsHeight);
        playerTop = CGRectGetMinY(self.controlsFrame);
    }

    CGFloat attributionY = playerHidden ? base - kAttributionHeight : playerTop - 10.0 - kAttributionHeight;
    CGFloat lyricsTop = CGRectGetMaxY(self.artworkFrame) + 14.0;
    self.lyricsFrame = CGRectMake(left, lyricsTop, contentW, MAX(120.0, attributionY - 4.0 - lyricsTop));
    self.attributionFrame = CGRectMake(left, attributionY, contentW, kAttributionHeight);
}

@end

NSAttributedString *YTMULyricsScaledAttributedText(NSAttributedString *text, CGFloat scale, NSTextAlignment alignment) {
    if (!text.length) return text ?: [[NSAttributedString alloc] initWithString:@""];
    if (fabs(scale - 1.0) < 0.001 && alignment == NSTextAlignmentNatural) return text;
    NSMutableAttributedString *out = [text mutableCopy];
    NSRange whole = NSMakeRange(0, out.length);
    if (fabs(scale - 1.0) >= 0.001) {
        [text enumerateAttribute:NSFontAttributeName inRange:whole options:0 usingBlock:^(UIFont *font, NSRange range, __unused BOOL *stop) {
            if (![font isKindOfClass:[UIFont class]]) return;
            [out addAttribute:NSFontAttributeName value:[font fontWithSize:round(font.pointSize * scale * 2.0) / 2.0] range:range];
        }];
    }
    [text enumerateAttribute:NSParagraphStyleAttributeName inRange:whole options:0 usingBlock:^(NSParagraphStyle *style, NSRange range, __unused BOOL *stop) {
        NSMutableParagraphStyle *paragraph = [style isKindOfClass:[NSParagraphStyle class]] ? [style mutableCopy] : [[NSMutableParagraphStyle alloc] init];
        paragraph.alignment = alignment;
        if (fabs(scale - 1.0) >= 0.001) {
            paragraph.paragraphSpacing = round(paragraph.paragraphSpacing * scale);
            paragraph.lineSpacing = round(paragraph.lineSpacing * scale);
        }
        [out addAttribute:NSParagraphStyleAttributeName value:paragraph range:range];
    }];
    return out;
}

API_AVAILABLE(ios(13.4))
@interface YTMULyricsPointerHoverDelegate : NSObject <UIPointerInteractionDelegate>
@end

@implementation YTMULyricsPointerHoverDelegate
- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction styleForRegion:(__unused UIPointerRegion *)region {
    UIView *view = interaction.view;
    if (!view.window) return nil;
    UITargetedPreview *preview = [[UITargetedPreview alloc] initWithView:view];
    UIPointerHoverEffect *effect = [UIPointerHoverEffect effectWithPreview:preview];
    effect.prefersScaledContent = NO;
    effect.prefersShadow = NO;
    UIPointerShape *shape = [UIPointerShape shapeWithRoundedRect:CGRectInset(view.bounds, -8.0, 0.0) cornerRadius:12.0];
    return [UIPointerStyle styleWithEffect:effect shape:shape];
}
@end

void YTMULyricsEnablePointerEffect(UIButton *button) {
    if (@available(iOS 13.4, *)) {
        button.pointerInteractionEnabled = YES;
    }
}

void YTMULyricsAddPointerHover(UIView *view) {
    if (!view) return;
    if (@available(iOS 13.4, *)) {
        static YTMULyricsPointerHoverDelegate *delegate;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{ delegate = [[YTMULyricsPointerHoverDelegate alloc] init]; });
        for (id<UIInteraction> interaction in view.interactions) {
            if ([interaction isKindOfClass:[UIPointerInteraction class]]) return;
        }
        [view addInteraction:[[UIPointerInteraction alloc] initWithDelegate:delegate]];
    }
}
