#import "YTMUSyncedLyricsView.h"
#import "../Utils/YTMUWeakProxy.h"
#import "YTMULyricsManager.h"
#import "YTMULyricsPlaybackState.h"
#import "YTMULyricsTextProcessor.h"
#import "YTMULyricsWideLayout.h"
#import "YTMUWordLyrics.h"
#import "../Headers/Localization.h"
#import "../Headers/YTPlayerViewController.h"
#import <MediaPlayer/MediaPlayer.h>

static NSString *YTMUSyncedLyricsLocalized(NSString *key, NSString *fallback) {
    return [NSBundle.ytmu_defaultBundle localizedStringForKey:key value:fallback table:nil] ?: (fallback ?: key);
}

static id YTMUSyncedLyricsBlurFilter(CGFloat radius) {
    static dispatch_once_t onceToken;
    static Class filterClass;
    static SEL filterSel;
    dispatch_once(&onceToken, ^{
        filterClass = NSClassFromString(@"CAFilter");
        filterSel = NSSelectorFromString(@"filterWithType:");
    });
    if (!filterClass || ![filterClass respondsToSelector:filterSel]) return nil;
    id (*makeFilter)(id, SEL, NSString *) = (id (*)(id, SEL, NSString *))[filterClass methodForSelector:filterSel];
    id filter = makeFilter(filterClass, filterSel, @"gaussianBlur");
    if (!filter) return nil;
    @try {
        [filter setValue:@(radius) forKey:@"inputRadius"];
    } @catch (__unused NSException *exception) {
        return nil;
    }
    return filter;
}

@interface YTMULyricLineView : UIControl
@property (nonatomic, strong) UILabel *timeLabel;
@property (nonatomic, strong) UILabel *mainLabel;
@property (nonatomic, strong) UILabel *romanLabel;
@property (nonatomic, strong) UILabel *translationLabel;
@property (nonatomic, copy) NSString *mainText;
@property (nonatomic, copy) NSString *romanText;
@property (nonatomic, copy) NSString *translationText;
@property (nonatomic) NSUInteger index;
@property (nonatomic) NSTimeInterval timeInMs;
@property (nonatomic) NSTimeInterval durationMs;
// When each word of the line is sung (ranges into the source text, which is
// `wordTextLength` long); empty when the source times only lines.
@property (nonatomic, copy) NSArray<YTMULyricWord *> *words;
@property (nonatomic) NSUInteger wordTextLength;
@property (nonatomic) NSTextAlignment textAlignment;
@property (nonatomic) UIFontWeight inactiveWeight;   // weight of the lines that are not current
@end

@implementation YTMULyricLineView

- (instancetype)init {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _timeLabel = [[UILabel alloc] init];
        _mainLabel = [[UILabel alloc] init];
        _romanLabel = [[UILabel alloc] init];
        _translationLabel = [[UILabel alloc] init];
        for (UILabel *label in @[_timeLabel, _mainLabel, _romanLabel, _translationLabel]) {
            label.numberOfLines = 0;
            label.translatesAutoresizingMaskIntoConstraints = NO;
            [self addSubview:label];
        }
        _timeLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.42];
        _timeLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
        _romanLabel.textColor = [UIColor secondaryLabelColor];
        _romanLabel.font = [UIFont italicSystemFontOfSize:16];
        _translationLabel.textColor = [UIColor labelColor];
        _translationLabel.alpha = 0.82;
        _inactiveWeight = UIFontWeightRegular;

        [NSLayoutConstraint activateConstraints:@[
            [_timeLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_timeLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_timeLabel.topAnchor constraintEqualToAnchor:self.topAnchor constant:9],
            [_mainLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_mainLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_mainLabel.topAnchor constraintEqualToAnchor:_timeLabel.bottomAnchor constant:2],
            [_romanLabel.leadingAnchor constraintEqualToAnchor:_mainLabel.leadingAnchor],
            [_romanLabel.trailingAnchor constraintEqualToAnchor:_mainLabel.trailingAnchor],
            [_romanLabel.topAnchor constraintEqualToAnchor:_mainLabel.bottomAnchor constant:3],
            [_translationLabel.leadingAnchor constraintEqualToAnchor:_mainLabel.leadingAnchor],
            [_translationLabel.trailingAnchor constraintEqualToAnchor:_mainLabel.trailingAnchor],
            [_translationLabel.topAnchor constraintEqualToAnchor:_romanLabel.bottomAnchor constant:3],
            [_translationLabel.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-9],
        ]];
    }
    return self;
}

- (void)setActive:(BOOL)active distance:(NSInteger)distance focusBlur:(BOOL)focusBlur {
    CGFloat alpha = 1.0;
    CGFloat blurRadius = 0.0;

    if (!active) {
        if (focusBlur) {
            NSInteger absDistance = labs(distance);
            if (absDistance == 1) {
                alpha = (distance > 0) ? 0.65 : 0.52;
                blurRadius = 1.6;
            } else if (absDistance == 2) {
                alpha = 0.40;
                blurRadius = 3.0;
            } else {
                alpha = 0.24;
                blurRadius = 5.5;
            }
        } else {
            alpha = 0.36;
        }
    }

    self.alpha = alpha;
    self.transform = CGAffineTransformIdentity;
    self.mainLabel.font = active ? [UIFont boldSystemFontOfSize:self.mainLabel.font.pointSize] : [UIFont systemFontOfSize:self.mainLabel.font.pointSize weight:self.inactiveWeight];
    self.layer.filters = nil;

    for (UILabel *label in @[self.timeLabel, self.mainLabel, self.romanLabel, self.translationLabel]) {
        if (label.layer.shouldRasterize) label.layer.shouldRasterize = NO;
        if (blurRadius > 0.01) {
            id filter = YTMUSyncedLyricsBlurFilter(blurRadius);
            label.layer.filters = filter ? @[filter] : nil;
        } else {
            label.layer.filters = nil;
        }
    }
}

- (NSAttributedString *)attributedText:(NSString *)text
                                  font:(UIFont *)font
                                active:(BOOL)active
                              progress:(CGFloat)progress
                          activeColor:(UIColor *)activeColor
                        inactiveColor:(UIColor *)inactiveColor {
    if (!text.length) return [[NSAttributedString alloc] initWithString:@""];
    CGFloat clamped = MIN(1.0, MAX(0.0, progress));
    CGFloat exactSplit = active ? (CGFloat)text.length * clamped : 0.0;
    NSUInteger split = MIN(text.length, (NSUInteger)floor(exactSplit));
    CGFloat fractional = exactSplit - floor(exactSplit);
    // Setting attributedText resets a label's alignment to the string's
    // own paragraph style, so the alignment has to travel in the string.
    NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
    paragraph.alignment = self.textAlignment;
    paragraph.lineBreakMode = NSLineBreakByWordWrapping;
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: active ? inactiveColor : activeColor,
        NSParagraphStyleAttributeName: paragraph,
    }];
    if (active && split > 0) {
        [out addAttribute:NSForegroundColorAttributeName value:activeColor range:NSMakeRange(0, split)];
    }
    if (active && fractional > 0.01 && split < text.length) {
        UIColor *blend = [self colorByBlendingFromColor:inactiveColor toColor:activeColor progress:fractional];
        [out addAttribute:NSForegroundColorAttributeName value:blend range:NSMakeRange(split, 1)];
    }
    return out;
}

- (UIColor *)colorByBlendingFromColor:(UIColor *)fromColor toColor:(UIColor *)toColor progress:(CGFloat)progress {
    CGFloat fr = 0, fg = 0, fb = 0, fa = 0;
    CGFloat tr = 0, tg = 0, tb = 0, ta = 0;
    if (![fromColor getRed:&fr green:&fg blue:&fb alpha:&fa]) {
        fr = fg = fb = 1.0;
        fa = 0.32;
    }
    if (![toColor getRed:&tr green:&tg blue:&tb alpha:&ta]) {
        tr = tg = tb = 1.0;
        ta = 1.0;
    }
    CGFloat t = MIN(1.0, MAX(0.0, progress));
    return [UIColor colorWithRed:fr + (tr - fr) * t
                           green:fg + (tg - fg) * t
                            blue:fb + (tb - fb) * t
                           alpha:fa + (ta - fa) * t];
}

- (void)updateKaraokeProgress:(CGFloat)progress active:(BOOL)active {
    UIColor *primary = [UIColor whiteColor];
    UIColor *secondary = [[UIColor whiteColor] colorWithAlphaComponent:0.58];
    UIColor *translation = [[UIColor whiteColor] colorWithAlphaComponent:0.78];
    UIColor *dim = [[UIColor whiteColor] colorWithAlphaComponent:0.32];

    self.mainLabel.attributedText = [self attributedText:self.mainText ?: @""
                                                    font:self.mainLabel.font
                                                  active:active
                                                progress:progress
                                             activeColor:primary
                                           inactiveColor:dim];
    self.romanLabel.attributedText = [self attributedText:self.romanText ?: @""
                                                     font:self.romanLabel.font
                                                   active:active
                                                 progress:progress
                                              activeColor:secondary
                                            inactiveColor:dim];
    self.translationLabel.attributedText = [self attributedText:self.translationText ?: @""
                                                           font:self.translationLabel.font
                                                         active:active
                                                       progress:active ? 1.0 : 0.0
                                                    activeColor:translation
                                                  inactiveColor:dim];
}

@end

// What one line shows: everything the line view is built from. Two results
// whose lines show the same, word times aside, need no rebuild.
@interface YTMUSyncedLineDisplay : NSObject
@property (nonatomic) NSTimeInterval timeInMs;
@property (nonatomic) NSTimeInterval durationMs;
@property (nonatomic, copy) NSString *timeText;        // "" without time codes
@property (nonatomic, copy) NSString *mainText;
@property (nonatomic, copy) NSString *romanText;
@property (nonatomic, copy) NSString *translationText;
@property (nonatomic, copy) NSArray<YTMULyricWord *> *words;
@property (nonatomic) NSUInteger wordTextLength;
- (BOOL)showsSameTextAs:(YTMUSyncedLineDisplay *)other;
@end

@implementation YTMUSyncedLineDisplay
- (BOOL)showsSameTextAs:(YTMUSyncedLineDisplay *)other {
    return other && self.timeInMs == other.timeInMs && self.durationMs == other.durationMs &&
           [self.timeText isEqualToString:other.timeText] && [self.mainText isEqualToString:other.mainText] &&
           [self.romanText isEqualToString:other.romanText] && [self.translationText isEqualToString:other.translationText] &&
           self.wordTextLength == other.wordTextLength;
}
@end

@interface YTMUSyncedLyricsView () <UIScrollViewDelegate>
@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *stateLabel;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIStackView *stackView;
@property (nonatomic, copy) NSArray<YTMULyricLineView *> *lineViews;
@property (nonatomic) NSInteger activeIndex;
@property (nonatomic, strong) CADisplayLink *displayLink;
// YES when the last look found the lyrics on screen (see -updateDisplayLinkState).
@property (nonatomic) BOOL onScreen;
@property (nonatomic, copy) NSString *lastReloadSignature;
@property (nonatomic, copy) NSString *lastReloadContentSignature;
// The result the line views were built from, what each line shows, and the
// rest of the content signature: a new result whose lines all show the same
// text and differ only in their word times (word times borrowed from another
// source landing after the lyrics) updates the lines in place.
@property (nonatomic, strong) YTMULyricsResult *lastReloadResult;
@property (nonatomic, copy) NSArray<YTMUSyncedLineDisplay *> *lastLineDisplays;
@property (nonatomic, copy) NSString *lastReloadRestSignature;
// Manual-scroll hold. `userInteracting` is YES from willBeginDragging until
// the touch ends (including the deceleration tail); `followHoldUntil` is
// the CACurrentMediaTime() the grace period runs to after that;
// `followRestorePending` remembers that the view is off its followed
// position and owes the user a scroll-back once the hold lifts.
@property (nonatomic) BOOL userInteracting;
@property (nonatomic) CFTimeInterval followHoldUntil;
@property (nonatomic) BOOL followRestorePending;
@property (nonatomic, strong) CAGradientLayer *edgeFadeMask;
@property (nonatomic) CGSize lastLayoutSize;
- (void)updatePlaybackTimeMs:(NSTimeInterval)timeMs animated:(BOOL)animated;
@end

@implementation YTMUSyncedLyricsView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.hidden = YES;
        self.clipsToBounds = NO;
        self.backgroundColor = [UIColor clearColor];
        self.layer.cornerRadius = 0;
        self.layer.cornerCurve = kCACornerCurveContinuous;

        _blurView = [[UIVisualEffectView alloc] initWithEffect:nil];
        _blurView.backgroundColor = [UIColor clearColor];
        _blurView.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_blurView];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        _titleLabel.textColor = [UIColor secondaryLabelColor];
        _titleLabel.numberOfLines = 1;
        _titleLabel.hidden = YES;
        [_blurView.contentView addSubview:_titleLabel];

        _stateLabel = [[UILabel alloc] init];
        _stateLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _stateLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
        _stateLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.72];
        _stateLabel.numberOfLines = 0;
        _stateLabel.textAlignment = NSTextAlignmentCenter;
        [_blurView.contentView addSubview:_stateLabel];

        _followResumeDelay = 3.0;
        _fontScale = 1.0;
        _lineAlignment = NSTextAlignmentNatural;
        _followAnchor = 0.48;
        _scrollView = [[UIScrollView alloc] init];
        _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
        _scrollView.showsVerticalScrollIndicator = NO;
        // Delegate callbacks only fire for user gestures (programmatic
        // setContentOffset does not go through them), which is exactly the
        // distinction the manual-scroll hold needs.
        _scrollView.delegate = self;
        [_blurView.contentView addSubview:_scrollView];

        _stackView = [[UIStackView alloc] init];
        _stackView.axis = UILayoutConstraintAxisVertical;
        _stackView.spacing = 2;
        _stackView.translatesAutoresizingMaskIntoConstraints = NO;
        [_scrollView addSubview:_stackView];

        [NSLayoutConstraint activateConstraints:@[
            [_blurView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_blurView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_blurView.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_blurView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],

            [_titleLabel.leadingAnchor constraintEqualToAnchor:_blurView.contentView.leadingAnchor constant:18],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:_blurView.contentView.trailingAnchor constant:-18],
            [_titleLabel.topAnchor constraintEqualToAnchor:_blurView.contentView.topAnchor constant:12],

            [_stateLabel.leadingAnchor constraintEqualToAnchor:_blurView.contentView.leadingAnchor constant:24],
            [_stateLabel.trailingAnchor constraintEqualToAnchor:_blurView.contentView.trailingAnchor constant:-24],
            [_stateLabel.centerYAnchor constraintEqualToAnchor:_blurView.contentView.centerYAnchor],

            [_scrollView.leadingAnchor constraintEqualToAnchor:_blurView.contentView.leadingAnchor],
            [_scrollView.trailingAnchor constraintEqualToAnchor:_blurView.contentView.trailingAnchor],
            [_scrollView.topAnchor constraintEqualToAnchor:_blurView.contentView.topAnchor],
            [_scrollView.bottomAnchor constraintEqualToAnchor:_blurView.contentView.bottomAnchor],

            [_stackView.leadingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.leadingAnchor],
            [_stackView.trailingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.trailingAnchor],
            [_stackView.topAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.topAnchor],
            [_stackView.bottomAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.bottomAnchor],
            [_stackView.widthAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.widthAnchor],
        ]];

        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadFromManager) name:YTMULyricsDidUpdateNotification object:nil];

        // Weak-proxy target: a CADisplayLink retains its target, the run loop
        // retains the link, so a direct `self` here is a cycle that kept every
        // instance alive forever (one leak per lyrics-panel open), each one
        // still rebuilding its line stack on every lyrics update.
        _displayLink = [CADisplayLink displayLinkWithTarget:[YTMUWeakProxy proxyWithTarget:self]
                                                   selector:@selector(displayLinkTick:)];
        _displayLink.preferredFramesPerSecond = 30;
        _displayLink.paused = YES;
        [_displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self.displayLink invalidate];
}

- (void)setHidden:(BOOL)hidden {
    BOOL wasHidden = self.hidden;
    [super setHidden:hidden];
    [self updateDisplayLinkState];
    if (wasHidden && !hidden) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self reloadFromManager];
        });
    }
}

- (void)setAlpha:(CGFloat)alpha {
    [super setAlpha:alpha];
    [self updateDisplayLinkState];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self updateDisplayLinkState];
    if (self.window) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self reloadFromManager];
        });
    }
}

- (BOOL)ytmu_isEffectivelyVisible {
    if (self.hidden || self.window == nil || self.alpha <= 0.01) return NO;
    UIView *view = self.superview;
    while (view) {
        if (view.hidden || view.alpha <= 0.01) return NO;
        view = view.superview;
    }
    return YES;
}

// The display link stops while this view is hidden or out of a window, the
// two changes it is told about (-setHidden:, -didMoveToWindow). Covered any
// other way (faded out, as the lyrics are while up next shows; under a
// hidden or faded view, as on the phone's lyrics tab while another tab is
// picked) it keeps ticking a few times a second, because nothing says when
// that ends, and the first look that finds the lyrics on screen again brings
// them up to date. It used to pause there and wait for a wake-up that never
// came: the lyrics stood still until the next song.
- (void)updateDisplayLinkState {
    BOOL attached = !self.hidden && self.window != nil;
    BOOL onScreen = attached && [self ytmu_isEffectivelyVisible];
    NSInteger rate = onScreen ? 30 : 4;
    if (self.displayLink.preferredFramesPerSecond != rate) self.displayLink.preferredFramesPerSecond = rate;
    self.displayLink.paused = !attached;
    BOOL cameBack = onScreen && !self.onScreen;
    self.onScreen = onScreen;
    if (cameBack) [self ytmu_catchUp];
}

// Back on screen: show where the song is now, at once. The lyrics have just
// come back (often from inside a fade-in animation), so they jump there
// rather than scroll or animate.
- (void)ytmu_catchUp {
    if (!self.lineViews.count) return;
    self.followRestorePending = YES;   // the place may be stale even if the line is not
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{
        [self updatePlaybackTimeMs:[self currentPlaybackTimeMs] animated:NO];
    }];
    [CATransaction commit];
}

- (void)displayLinkTick:(CADisplayLink *)displayLink {
    [self updateDisplayLinkState];
    if (!self.onScreen) return;
    [self updatePlaybackTimeMs:[self currentPlaybackTimeMs]];
}

- (CGFloat)userFontSize {
    CGFloat pointSize = (CGFloat)YTMULyricsSettingsInteger(@"lyricsFontPointSize", 0);
    if (pointSize > 0.0) return MIN(38.0, MAX(12.0, pointSize));
    NSString *size = YTMULyricsSettingsString(@"lyricsFontSize", @"small");
    if ([size isEqualToString:@"large"]) return 33;
    if ([size isEqualToString:@"medium"]) return 27;
    return 22;
}

- (CGFloat)baseFontSize {
    CGFloat scale = isfinite(self.fontScale) && self.fontScale > 0.1 ? self.fontScale : 1.0;
    return round([self userFontSize] * scale * 2.0) / 2.0;
}

- (CGFloat)effectiveFontSize {
    return [self baseFontSize];
}

#pragma mark - Layout

- (void)setFollowAnchor:(CGFloat)followAnchor {
    _followAnchor = isfinite(followAnchor) ? MIN(0.9, MAX(0.1, followAnchor)) : 0.48;
    [self setNeedsLayout];
}

- (void)setFadesEdges:(BOOL)fadesEdges {
    if (_fadesEdges == fadesEdges) return;
    _fadesEdges = fadesEdges;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    CGSize previous = self.lastLayoutSize;
    [super layoutSubviews];
    BOOL insetsChanged = [self updateEdgeFade];
    BOOL resized = !CGSizeEqualToSize(previous, self.bounds.size);
    self.lastLayoutSize = self.bounds.size;
    // A rotation or a layout switch moves the lines (and re-wraps them at
    // the new width); put the active one back where it belongs instead of
    // waiting for the next line change.
    if ((insetsChanged || (resized && previous.width > 0)) && self.lineViews.count && self.activeIndex >= 0) {
        if ([self isFollowSuspended]) {
            // The user is reading elsewhere; re-centre once the hold lifts.
            self.followRestorePending = YES;
            return;
        }
        [self.blurView layoutIfNeeded];
        [self.scrollView layoutIfNeeded];
        [self scrollToActiveLineAnimated:NO];
        // Multi-line labels settle their height on a second layout pass
        // after a width change, so the offset just set can be off by the
        // re-wrapped lines above (the current line ended up near the top or
        // bottom after rotating or leaving lyrics-only mode, until the next
        // line change). Settle again on the next display-link tick.
        self.followRestorePending = YES;
    }
}

// Returns YES when the scroll insets changed.
- (BOOL)updateEdgeFade {
    UIEdgeInsets insets = UIEdgeInsetsZero;
    if (self.fadesEdges) {
        CGFloat h = MAX(1.0, self.bounds.size.height);
        if (!self.edgeFadeMask) {
            self.edgeFadeMask = [CAGradientLayer layer];
            self.edgeFadeMask.colors = @[(id)[UIColor clearColor].CGColor, (id)[UIColor blackColor].CGColor,
                                         (id)[UIColor blackColor].CGColor, (id)[UIColor clearColor].CGColor];
        }
        CGFloat fade = MIN(0.16, 64.0 / h);
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.edgeFadeMask.frame = self.bounds;
        self.edgeFadeMask.locations = @[@0.0, @(fade), @(1.0 - fade), @1.0];
        [CATransaction commit];
        if (self.layer.mask != self.edgeFadeMask) self.layer.mask = self.edgeFadeMask;
        insets = UIEdgeInsetsMake(floor(h * self.followAnchor * 0.85), 0.0, floor(h * (1.0 - self.followAnchor) * 0.85), 0.0);
        if (@available(iOS 11.0, *)) {
            self.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        }
    } else {
        if (self.layer.mask == self.edgeFadeMask && self.edgeFadeMask) self.layer.mask = nil;
        if (@available(iOS 11.0, *)) {
            self.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAutomatic;
        }
    }
    if (UIEdgeInsetsEqualToEdgeInsets(self.scrollView.contentInset, insets)) return NO;
    self.scrollView.contentInset = insets;
    return YES;
}

- (NSTimeInterval)timelineEndMs {
    NSTimeInterval end = 0;
    for (YTMULyricLineView *line in self.lineViews ?: @[]) {
        NSTimeInterval duration = isfinite(line.durationMs) && line.durationMs > 0 ? line.durationMs : 0;
        end = MAX(end, line.timeInMs + duration);
    }
    YTMULyricsResult *result = [YTMULyricsManager sharedManager].currentResult;
    for (YTMULyricLine *line in result.lines ?: @[]) {
        NSTimeInterval duration = isfinite(line.durationMs) && line.durationMs > 0 ? line.durationMs : 0;
        end = MAX(end, line.timeInMs + duration);
    }
    return end;
}

- (NSTimeInterval)normalizedPlaybackTimeMsForRawTime:(NSTimeInterval)rawTime
                                           duration:(NSTimeInterval)duration
                                      timelineEndMs:(NSTimeInterval)timelineEndMs {
    if (!isfinite(rawTime) || rawTime < 0) return -1;
    if (timelineEndMs > 1000.0) {
        NSTimeInterval timelineSeconds = timelineEndMs / 1000.0;
        if (rawTime <= timelineSeconds * 1.5 && rawTime * 1000.0 <= timelineEndMs * 1.5) return rawTime * 1000.0;
        if (rawTime <= timelineEndMs * 1.5) return rawTime;
    }
    if (isfinite(duration) && duration > 0) {
        if (duration > 10000.0) {
            NSTimeInterval durationSeconds = duration / 1000.0;
            if (rawTime <= durationSeconds * 1.5) return rawTime * 1000.0;
            if (rawTime <= duration * 1.5) return rawTime;
        }
        if (rawTime > duration * 1.5 && rawTime <= duration * 1500.0) return rawTime;
    }
    return rawTime * 1000.0;
}

- (NSTimeInterval)currentPlaybackTimeMs {
    if (self.playerViewController) {
        [[YTMULyricsPlaybackState sharedState] notePlayerViewController:self.playerViewController];
        @try {
            NSTimeInterval playerTime = self.playerViewController.currentVideoMediaTime;
            NSTimeInterval duration = self.playerViewController.currentVideoTotalMediaTime;
            YTMULyricsResult *result = [YTMULyricsManager sharedManager].currentResult;
            if ((!isfinite(duration) || duration <= 0) && result.duration > 0) duration = result.duration;
            NSTimeInterval timeMs = [self normalizedPlaybackTimeMsForRawTime:playerTime
                                                                    duration:duration
                                                               timelineEndMs:[self timelineEndMs]];
            if (timeMs >= 0) {
                [[YTMULyricsPlaybackState sharedState] notePlaybackTimeMs:timeMs];
                return timeMs;
            }
        } @catch (__unused NSException *exception) {
        }
    }

    return [[YTMULyricsPlaybackState sharedState] currentPlaybackTimeMs];
}

// YES when at least one line that needs romanization has it; lines the
// endpoint skipped render without a romaji row (see the manager's partial
// batch caching).
- (BOOL)hasAnyRomanizationForResult:(YTMULyricsResult *)result {
    NSArray<NSString *> *sourceLines = result.lineTexts ?: @[];
    NSString *sourceLanguage = @"auto";
    for (NSString *line in sourceLines) {
        if ([YTMULyricsTextProcessor hasJapaneseKana:line ?: @""]) {
            sourceLanguage = @"ja";
            break;
        }
    }
    for (NSUInteger idx = 0; idx < sourceLines.count; idx++) {
        NSString *text = [sourceLines[idx] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![YTMULyricsTextProcessor needsRomanizationForText:text preferredLanguage:sourceLanguage]) continue;
        NSString *roman = [self romanizedLineForResult:result index:idx fallbackLine:idx < result.lines.count ? result.lines[idx] : nil];
        if ([roman stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length) return YES;
    }
    return NO;
}

- (NSString *)romanizedLineForResult:(YTMULyricsResult *)result index:(NSUInteger)index fallbackLine:(YTMULyricLine *)line {
    if (index < result.romanizedLineTexts.count) return result.romanizedLineTexts[index] ?: @"";
    return line.romanizedText ?: @"";
}

- (NSArray<NSString *> *)emptyLineStates {
    NSString *mode = YTMULyricsSettingsString(@"lyricsDefaultText", @"♪");
    if ([mode isEqualToString:@"dots"]) return @[@".", @"..", @"..."];
    if ([mode isEqualToString:@"bullets"]) return @[@"•", @"••", @"•••"];
    if ([mode isEqualToString:@"dash"]) return @[@"———"];
    if ([mode isEqualToString:@"space"]) return @[@" "];
    return @[@"♪"];
}

- (NSString *)textForEmptyLineAtTime:(NSTimeInterval)timeMs line:(YTMULyricLine *)line {
    NSArray *states = [self emptyLineStates];
    if (states.count <= 1 || !isfinite(line.durationMs) || line.durationMs <= 0) return states.firstObject ?: @"";
    CGFloat progress = MIN(1, MAX(0, (timeMs - line.timeInMs) / line.durationMs));
    NSUInteger idx = MIN(states.count - 1, (NSUInteger)floor((states.count - 1) * progress));
    return states[idx];
}

- (NSString *)nowPlayingTitleForManager:(YTMULyricsManager *)manager {
    YTMULyricsSearchInfo *info = manager.lastSearchInfo;
    NSString *title = [info.title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *artist = [info.artist stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (artist.length && title.length) return [NSString stringWithFormat:@"%@ · %@", artist, title];
    if (title.length) return title;
    if (artist.length) return artist;
    return manager.activeVideoId.length ? manager.activeVideoId : YTMUSyncedLyricsLocalized(@"SYNCED_LYRICS", @"Synced lyrics");
}

- (void)clearLineViews {
    for (UIView *view in self.stackView.arrangedSubviews) {
        [self.stackView removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    self.lineViews = @[];
    self.lastLineDisplays = nil;
    self.activeIndex = -1;
    // New content means the old reading position is meaningless; follow
    // immediately. (`userInteracting` is owned by the delegate callbacks —
    // if a finger is genuinely down it stays down.)
    self.followHoldUntil = 0;
    self.followRestorePending = NO;
}

- (UIFontWeight)inactiveLineWeight {
    return self.boldLines ? UIFontWeightBold : UIFontWeightRegular;
}

- (void)applyBaseFontSizeToExistingLines:(CGFloat)base {
    if (!self.lineViews.count) return;

    [UIView performWithoutAnimation:^{
        NSInteger activeIndex = self.activeIndex;
        for (YTMULyricLineView *lineView in self.lineViews) {
            BOOL active = (NSInteger)lineView.index == activeIndex;
            lineView.inactiveWeight = [self inactiveLineWeight];
            lineView.mainLabel.font = active ? [UIFont boldSystemFontOfSize:base] : [UIFont systemFontOfSize:base weight:lineView.inactiveWeight];
            lineView.romanLabel.font = [UIFont italicSystemFontOfSize:base * 0.78];
            lineView.translationLabel.font = [UIFont systemFontOfSize:base * 0.88 weight:UIFontWeightRegular];
            [lineView updateKaraokeProgress:active ? 1.0 : 0.0 active:active];
        }
        [self setNeedsLayout];
        [self layoutIfNeeded];
        [self.scrollView layoutIfNeeded];
        [self.stackView layoutIfNeeded];
    }];
    [self updatePlaybackTimeMs:[self currentPlaybackTimeMs] animated:NO];
}

- (void)reloadFromManager {
    [self updateDisplayLinkState];
    // Nothing to show when we are not in a window; -didMoveToWindow reloads
    // the moment we are. Skipping here is what keeps a hidden-but-retained
    // instance from rebuilding its whole line stack on every lyrics update.
    if (!self.window) return;

    YTMULyricsManager *manager = [YTMULyricsManager sharedManager];
    self.titleLabel.text = [self nowPlayingTitleForManager:manager];
    CGFloat base = [self baseFontSize];
    NSString *restSignature = [NSString stringWithFormat:@"%ld|%lu|%@|%@|%@|%@|%@|%@|%ld|%@",
                           (long)manager.state,
                           (unsigned long)manager.translationRevision,
                           YTMULyricsSettingsString(@"lyricsConvertChinese", @"disabled"),
                           YTMULyricsSettingsString(@"lyricsLineEffect", @"fancy"),
                           YTMULyricsSettingsString(@"lyricsDefaultText", @"♪"),
                           YTMULyricsSettingsBool(@"lyricsRomanization", YES) ? @"1" : @"0",
                           YTMULyricsSettingsBool(@"lyricsShowTimeCodes", NO) ? @"1" : @"0",
                           YTMULyricsSettingsBool(@"lyricsFocusBlur", YES) ? @"1" : @"0",
                           (long)self.lineAlignment,
                           manager.lastErrorMessage ?: @""];
    NSString *contentSignature = [NSString stringWithFormat:@"%lu|%@", (unsigned long)manager.resultRevision, restSignature];
    NSString *signature = [NSString stringWithFormat:@"%@|%.1f|%d", contentSignature, base, self.boldLines ? 1 : 0];
    if ([self ytmu_updateWordsInPlaceForResult:manager.currentResult restSignature:restSignature]) {
        self.lastReloadSignature = signature;
        self.lastReloadContentSignature = contentSignature;
        [self updatePlaybackTimeMs:[self currentPlaybackTimeMs] animated:NO];
        return;
    }
    if ([signature isEqualToString:self.lastReloadSignature]) {
        [self updatePlaybackTimeMs:[self currentPlaybackTimeMs] animated:NO];
        return;
    }
    if ([contentSignature isEqualToString:self.lastReloadContentSignature] &&
        self.lineViews.count &&
        manager.currentResult.hasText) {
        self.lastReloadSignature = signature;
        [self applyBaseFontSizeToExistingLines:base];
        return;
    }
    self.lastReloadSignature = signature;
    self.lastReloadContentSignature = contentSignature;
    self.lastReloadRestSignature = restSignature;
    self.lastReloadResult = manager.currentResult;

    [self clearLineViews];
    self.scrollView.hidden = YES;
    self.stateLabel.hidden = NO;

    if (manager.state == YTMULyricsFetchStateFetching && !manager.currentResult.hasText) {
        self.stateLabel.text = YTMUSyncedLyricsLocalized(@"LYRICS_STATE_SEARCHING", @"Searching lyrics...");
        return;
    }
    if (manager.state == YTMULyricsFetchStateError) {
        self.stateLabel.text = manager.lastErrorMessage.length ? manager.lastErrorMessage : YTMUSyncedLyricsLocalized(@"LYRICS_STATE_NO_LYRICS", @"No lyrics found");
        return;
    }
    YTMULyricsResult *result = manager.currentResult;
    if (!result.hasText) {
        self.stateLabel.text = YTMUSyncedLyricsLocalized(@"LYRICS_STATE_NO_LYRICS", @"No lyrics found");
        return;
    }

    self.scrollView.hidden = NO;
    self.stateLabel.hidden = YES;
    NSArray<YTMUSyncedLineDisplay *> *displays = [self ytmu_lineDisplaysForResult:result manager:manager];
    self.lastLineDisplays = displays;

    NSMutableArray<YTMULyricLineView *> *lineViews = [NSMutableArray array];
    for (NSUInteger i = 0; i < displays.count; i++) {
        YTMUSyncedLineDisplay *display = displays[i];
        YTMULyricLineView *lineView = [[YTMULyricLineView alloc] init];
        lineView.index = i;
        lineView.timeInMs = display.timeInMs;
        lineView.durationMs = display.durationMs;
        lineView.words = display.words;
        lineView.wordTextLength = display.wordTextLength;
        lineView.textAlignment = self.lineAlignment;
        lineView.timeLabel.textAlignment = self.lineAlignment;
        lineView.timeLabel.hidden = !display.timeText.length;
        lineView.timeLabel.text = display.timeText;
        lineView.inactiveWeight = [self inactiveLineWeight];
        lineView.mainLabel.font = [UIFont systemFontOfSize:base weight:lineView.inactiveWeight];
        lineView.mainLabel.textColor = [UIColor whiteColor];
        lineView.mainText = display.mainText;
        lineView.mainLabel.text = lineView.mainText;
        lineView.romanLabel.font = [UIFont italicSystemFontOfSize:base * 0.78];
        lineView.romanText = display.romanText;
        lineView.romanLabel.text = lineView.romanText;
        lineView.translationLabel.font = [UIFont systemFontOfSize:base * 0.88 weight:UIFontWeightRegular];
        lineView.translationText = display.translationText;
        lineView.translationLabel.text = lineView.translationText;
        [lineView addTarget:self action:@selector(lineTapped:) forControlEvents:UIControlEventTouchUpInside];
        YTMULyricsAddPointerHover(lineView);
        [lineView setActive:NO distance:NSIntegerMax focusBlur:NO];
        [self.stackView addArrangedSubview:lineView];
        [lineViews addObject:lineView];
    }

    self.lineViews = lineViews;
    [self setNeedsLayout];
    [self layoutIfNeeded];
    [self.scrollView layoutIfNeeded];
    [self.stackView layoutIfNeeded];
    [self updatePlaybackTimeMs:[self currentPlaybackTimeMs] animated:NO];
}

// What each line of `result` shows under the current settings — the one
// place that decides it, for the rebuild and for the in-place check alike.
- (NSArray<YTMUSyncedLineDisplay *> *)ytmu_lineDisplaysForResult:(YTMULyricsResult *)result manager:(YTMULyricsManager *)manager {
    NSString *convertMode = YTMULyricsSettingsString(@"lyricsConvertChinese", @"disabled");
    BOOL romanizationEnabled = YTMULyricsSettingsBool(@"lyricsRomanization", YES);
    BOOL showTimeCodes = YTMULyricsSettingsBool(@"lyricsShowTimeCodes", NO);
    NSArray<NSString *> *translations = manager.translatedLines ?: @[];
    BOOL showRomanization = romanizationEnabled && [self hasAnyRomanizationForResult:result];
    NSString *emptyLine = [self emptyLineStates].firstObject;

    NSArray<YTMULyricLine *> *synced = result.lines;
    NSArray<NSString *> *plain = result.isSynced ? @[] : result.lineTexts;
    NSUInteger count = result.isSynced ? synced.count : plain.count;
    // Each line is a UIControl with four labels and a dozen constraints,
    // built synchronously. Providers reject absurd line counts already;
    // this is the last line of defence for the main thread.
    static const NSUInteger kMaxRenderedLines = 600;
    if (count > kMaxRenderedLines) {
        YTMULyricsLog(@"synced view truncating %lu lines to %lu", (unsigned long)count, (unsigned long)kMaxRenderedLines);
        count = kMaxRenderedLines;
    }
    NSMutableArray<YTMUSyncedLineDisplay *> *displays = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) {
        YTMULyricLine *line = result.isSynced ? synced[i] : [YTMULyricLine lineWithTime:@"" timeInMs:0 durationMs:0 text:plain[i]];
        NSString *text = [YTMULyricsTextProcessor convertChineseText:line.text ?: @"" mode:convertMode];
        YTMUSyncedLineDisplay *display = [[YTMUSyncedLineDisplay alloc] init];
        display.timeInMs = line.timeInMs;
        display.durationMs = line.durationMs;
        display.timeText = showTimeCodes && line.time.length ? [NSString stringWithFormat:@"[%@]", line.time] : @"";
        display.mainText = text.length ? text : emptyLine;
        NSString *roman = showRomanization ? [self romanizedLineForResult:result index:i fallbackLine:line] : @"";
        display.romanText = [[YTMULyricsTextProcessor simplifyUnicode:roman] isEqualToString:[YTMULyricsTextProcessor simplifyUnicode:text]] ? @"" : roman;
        NSString *translation = i < translations.count ? translations[i] : @"";
        translation = [YTMULyricsTextProcessor convertChineseText:translation mode:convertMode];
        display.translationText = [[YTMULyricsTextProcessor simplifyUnicode:translation] isEqualToString:[YTMULyricsTextProcessor simplifyUnicode:text]] ? @"" : translation;
        display.words = line.words ?: @[];
        display.wordTextLength = line.text.length;
        [displays addObject:display];
    }
    return displays;
}

// A new result whose lines all show what the ones on screen show and differ
// only in their word times (borrowed word times landing): hand the line
// views their words and keep the scroll position, instead of rebuilding
// every line. Anything else that changed — romanization or a translation
// arriving, a setting — rebuilds.
- (BOOL)ytmu_updateWordsInPlaceForResult:(YTMULyricsResult *)result restSignature:(NSString *)restSignature {
    YTMULyricsResult *previous = self.lastReloadResult;
    if (!result || !previous || result == previous || !result.isSynced || !previous.isSynced) return NO;
    if (![restSignature isEqualToString:self.lastReloadRestSignature]) return NO;
    NSArray<YTMUSyncedLineDisplay *> *old = self.lastLineDisplays;
    if (result.lines.count != old.count || old.count != self.lineViews.count) return NO;
    NSArray<YTMUSyncedLineDisplay *> *displays = [self ytmu_lineDisplaysForResult:result manager:[YTMULyricsManager sharedManager]];
    if (displays.count != old.count) return NO;
    for (NSUInteger i = 0; i < displays.count; i++) {
        if (![displays[i] showsSameTextAs:old[i]]) return NO;
    }
    for (NSUInteger i = 0; i < displays.count; i++) {
        self.lineViews[i].words = displays[i].words;
        self.lineViews[i].wordTextLength = displays[i].wordTextLength;
    }
    self.lastReloadResult = result;
    self.lastLineDisplays = displays;
    return YES;
}

- (void)lineTapped:(YTMULyricLineView *)sender {
    if (!self.playerViewController || sender.timeInMs <= 0) return;
    // Choosing a line is the end of browsing: follow again right away and
    // let the seek-induced line change do the scrolling.
    self.followHoldUntil = 0;
    self.followRestorePending = NO;
    // Display highlights a line when currentTime + offset >= line.timeInMs (see
    // updatePlaybackTimeMs:animated:, which does timeMs += lyricsTimingOffsetMs).
    // To land on the tapped line, seek to the moment it becomes current, i.e.
    // line.timeInMs - offset. Read the offset the same way so they stay in sync.
    NSTimeInterval offsetMs = (NSTimeInterval)YTMULyricsSettingsInteger(@"lyricsTimingOffsetMs", 0);
    NSTimeInterval seekMs = sender.timeInMs - offsetMs + 10;
    if (seekMs < 0) seekMs = 0;
    [self.playerViewController seekToTime:seekMs / 1000.0];
}

#pragma mark - Manual-scroll hold

- (BOOL)isFollowSuspended {
    return self.userInteracting || CACurrentMediaTime() < self.followHoldUntil;
}

- (void)beginUserInteraction {
    self.userInteracting = YES;
}

- (void)endUserInteraction {
    self.userInteracting = NO;
    self.followHoldUntil = CACurrentMediaTime() + MAX(self.followResumeDelay, 0);
    // Whatever the user did, the view is (or may be) away from the followed
    // position now; once the grace runs out, scroll back even if the active
    // line has not changed in the meantime.
    self.followRestorePending = YES;
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    [self beginUserInteraction];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (decelerate) return;   // the deceleration tail is still the same interaction
    [self endUserInteraction];
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    [self endUserInteraction];
}

- (void)scrollViewDidScrollToTop:(UIScrollView *)scrollView {
    // Status-bar tap: a user scroll that skips the dragging callbacks.
    [self endUserInteraction];
}

- (CGPoint)followOffsetForLineAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.lineViews.count) return self.scrollView.contentOffset;
    YTMULyricLineView *lineView = self.lineViews[index];
    CGRect target = [self.scrollView convertRect:lineView.bounds fromView:lineView];
    UIEdgeInsets inset = self.scrollView.contentInset;
    if (@available(iOS 11.0, *)) inset = self.scrollView.adjustedContentInset;
    CGFloat height = self.scrollView.bounds.size.height;
    CGFloat offsetY = CGRectGetMidY(target) - height * self.followAnchor;
    CGFloat minOffset = -inset.top;
    CGFloat maxOffset = MAX(minOffset, self.scrollView.contentSize.height + inset.bottom - height);
    return CGPointMake(0, MIN(MAX(offsetY, minOffset), maxOffset));
}

- (void)scrollToActiveLineAnimated:(BOOL)animated {
    CGPoint contentOffset = [self followOffsetForLineAtIndex:self.activeIndex];
    self.followRestorePending = NO;
    if (!animated) {
        [UIView performWithoutAnimation:^{
            self.scrollView.contentOffset = contentOffset;
        }];
        return;
    }
    [UIView animateWithDuration:0.45
                          delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseInOut
                     animations:^{
        self.scrollView.contentOffset = contentOffset;
    } completion:nil];
}

- (void)updatePlaybackTimeMs:(NSTimeInterval)timeMs {
    [self updatePlaybackTimeMs:timeMs animated:YES];
}

// How much of the current line is lit: it follows the words where the line's
// words are timed (like the lyrics scroll wherever lines are timed), and the
// whole line lights otherwise. A line timed only by its start is never
// filled by guesswork — spreading it over the time to the next line ran
// ahead through instrumental gaps and fell behind on quick lines.
- (CGFloat)fillForLine:(YTMULyricLineView *)line atTimeMs:(NSTimeInterval)timeMs {
    if (!line.words.count) return 1.0;
    return YTMULyricWordsFill(line.words, line.wordTextLength, timeMs);
}

- (void)updatePlaybackTimeMs:(NSTimeInterval)timeMs animated:(BOOL)animated {
    if (![self ytmu_isEffectivelyVisible] || !self.lineViews.count) {
        [self updateDisplayLinkState];
        return;
    }
    timeMs += (NSTimeInterval)YTMULyricsSettingsInteger(@"lyricsTimingOffsetMs", 0);
    if (timeMs < 0) timeMs = 0;
    NSTimeInterval timelineEnd = [self timelineEndMs];
    if (timelineEnd > 1000.0 && timeMs > timelineEnd * 1.5 && timeMs / 1000.0 <= timelineEnd * 1.5) {
        timeMs /= 1000.0;
    }
    NSInteger current = -1;
    for (NSUInteger i = 0; i < self.lineViews.count; i++) {
        YTMULyricLineView *line = self.lineViews[i];
        if (line.timeInMs <= timeMs && timeMs < line.timeInMs + MAX(line.durationMs, 800)) {
            current = (NSInteger)i;
            break;
        }
        if (line.timeInMs <= timeMs) current = (NSInteger)i;
    }
    if (current < 0) current = 0;
    if (current == self.activeIndex) {
        YTMULyricLineView *line = self.lineViews[current];
        if (!line.mainLabel.text.length || [line.mainLabel.text isEqualToString:[self emptyLineStates].firstObject]) {
            YTMULyricsResult *result = [YTMULyricsManager sharedManager].currentResult;
            if (current < (NSInteger)result.lines.count && !result.lines[current].text.length) {
                line.mainText = [self textForEmptyLineAtTime:timeMs line:result.lines[current]];
            }
        }
        [line updateKaraokeProgress:[self fillForLine:line atTimeMs:timeMs] active:YES];
        // The display link lands here ~30×/s, which is what lets a hold
        // expire mid-line: the moment it lifts, drift back to the active
        // line instead of waiting for the next line change.
        if (self.followRestorePending && ![self isFollowSuspended]) {
            [self scrollToActiveLineAnimated:animated];
        }
        return;
    }

    self.activeIndex = current;
    BOOL focusBlur = YTMULyricsSettingsBool(@"lyricsFocusBlur", YES);
    void (^stateUpdates)(void) = ^{
        for (NSUInteger i = 0; i < self.lineViews.count; i++) {
            BOOL isActive = (NSInteger)i == current;
            NSInteger distance = (NSInteger)i - current;
            [self.lineViews[i] setActive:isActive distance:distance focusBlur:focusBlur];
        }
    };
    if (animated) {
        [UIView animateWithDuration:0.25 animations:stateUpdates];
    } else {
        [UIView performWithoutAnimation:stateUpdates];
    }

    for (NSUInteger i = 0; i < self.lineViews.count; i++) {
        YTMULyricLineView *line = self.lineViews[i];
        BOOL isCurrent = (NSInteger)i == current;
        [line updateKaraokeProgress:isCurrent ? [self fillForLine:line atTimeMs:timeMs] : 0.0 active:isCurrent];
    }

    if ([self isFollowSuspended]) {
        // The user is reading somewhere else: keep the highlight moving (all
        // of the above ran) but leave their scroll position alone, and owe
        // them a scroll-back for when the hold lifts.
        self.followRestorePending = YES;
        return;
    }
    [self scrollToActiveLineAnimated:animated];
}

@end
