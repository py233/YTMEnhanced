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
    if (!wideLayoutEnabled || !YTMULyricsPanelSizeIsRegular(size)) return YTMULyricsPanelLayoutModeCompact;
    return size.width > size.height ? YTMULyricsPanelLayoutModeWide : YTMULyricsPanelLayoutModeTall;
}

CGFloat YTMULyricsPanelFontScale(YTMULyricsPanelLayoutMode mode, BOOL immersive) {
    // Apple Music sets iPad lyrics at about 34 pt; the default text size
    // (22) lands there in the wide layout.
    switch (mode) {
        case YTMULyricsPanelLayoutModeWide: return immersive ? 1.75 : 1.5;
        case YTMULyricsPanelLayoutModeTall: return immersive ? 1.65 : 1.4;
        default: return 1.0;
    }
}

CGFloat YTMULyricsPanelFollowAnchor(YTMULyricsPanelLayoutMode mode, BOOL immersive) {
    switch (mode) {
        case YTMULyricsPanelLayoutModeWide: return immersive ? 0.36 : 0.34;
        case YTMULyricsPanelLayoutModeTall: return immersive ? 0.36 : 0.38;
        default: return 0.48;
    }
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
    BOOL wide = mode == YTMULyricsPanelLayoutModeWide;
    // Whole points everywhere: a fractional origin blurs the cover's edge.
    CGFloat margin = round(wide ? YTMUClamp(W * 0.045, 32.0, 64.0) : YTMUClamp(W * 0.06, 32.0, 64.0));
    CGFloat left = safe.left + margin;
    CGFloat right = W - safe.right - margin;
    CGFloat toolX = W - safe.right - kToolButtonEdge - kToolButtonSize;
    CGFloat bottomEdge = H - safe.bottom;

    spec.grabberFrame = CGRectMake(floor((W - kGrabberWidth) / 2.0), safe.top + 2.0, kGrabberWidth, kGrabberHeight);
    spec.immersiveButtonFrame = CGRectMake(toolX, bottomEdge - 18.0 - kToolButtonSize, kToolButtonSize, kToolButtonSize);
    spec.titleAlignment = NSTextAlignmentLeft;
    spec.titleFontSize = YTMUClamp(round(MIN(W, H) * 0.024), 17.0, 22.0);
    spec.artistFontSize = spec.titleFontSize - 1.0;

    CGFloat attributionY = bottomEdge - 16.0 - kAttributionHeight;
    CGFloat lyricsBottom = attributionY - 4.0;
    CGFloat toolTop = safe.top + 14.0;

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

    NSMutableArray<NSValue *> *tools = [NSMutableArray array];
    for (NSUInteger idx = 0; idx < YTMULyricsWideToolButtonCount; idx++) {
        CGRect frame = CGRectMake(toolX, toolTop + (CGFloat)idx * (kToolButtonSize + kToolButtonGap), kToolButtonSize, kToolButtonSize);
        [tools addObject:[NSValue valueWithCGRect:frame]];
    }
    spec.toolButtonFrames = tools;
    return spec;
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
