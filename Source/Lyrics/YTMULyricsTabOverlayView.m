#import "YTMULyricsTabOverlayView.h"
#import "YTMULyricsPanelSupport.h"
#import <MediaPlayer/MediaPlayer.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <objc/runtime.h>
#import "YTMULyricsManager.h"
#import "YTMULyricsPlaybackState.h"
#import "YTMULyricsTextProcessor.h"
#import "YTMULyricsArtwork.h"
#import "../Utils/YTMUWeakProxy.h"
#import "../Utils/YTMUKVC.h"
#import "../Translation/YTMUTranslationTypes.h"

// A view whose backing layer is a gradient: the dimming over the blurred
// cover backdrop, resized by layout like any other view.
@interface YTMULyricsGradientView : UIView
@end

@implementation YTMULyricsGradientView
+ (Class)layerClass {
    return [CAGradientLayer class];
}
@end

// Sees every touch on the panel and never recognizes: the phone's player
// stays while a finger is down (scrubbing, scrolling the lyrics) and its
// idle timer starts again when the last one lifts.
@interface YTMULyricsTouchWatcher : UIGestureRecognizer
@property (copy, nonatomic) void (^touchesBegan)(void);
@property (copy, nonatomic) void (^touchesEnded)(void);
@property (readonly, nonatomic) BOOL touching;
@end

@implementation YTMULyricsTouchWatcher {
    NSUInteger _count;
}

- (instancetype)initWithTarget:(id)target action:(SEL)action {
    self = [super initWithTarget:target action:action];
    if (self) {
        self.cancelsTouchesInView = NO;
        self.delaysTouchesBegan = NO;
        self.delaysTouchesEnded = NO;
    }
    return self;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    BOOL first = _count == 0;
    _count += touches.count;
    if (first) {
        _touching = YES;
        if (self.touchesBegan) self.touchesBegan();
    }
}

- (void)ytmu_lift:(NSUInteger)lifted {
    _count = lifted >= _count ? 0 : _count - lifted;
    if (_count == 0) self.state = UIGestureRecognizerStateFailed;   // -reset reports the lift
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    [self ytmu_lift:touches.count];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    [self ytmu_lift:touches.count];
}

- (void)reset {
    [super reset];
    _count = 0;
    if (_touching) {
        _touching = NO;
        if (self.touchesEnded) self.touchesEnded();
    }
}

- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)preventedGestureRecognizer {
    return NO;
}

- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)preventingGestureRecognizer {
    return NO;
}
@end

static NSString *const YTMULyricsBackdropDriftKey = @"ytmu.backdropDrift";
static const NSInteger YTMULyricsSheetValueLabelTag = 901;

typedef NS_ENUM(NSInteger, YTMULyricsSheetAccessory) {
    YTMULyricsSheetAccessoryNone,
    YTMULyricsSheetAccessoryChevron,
    YTMULyricsSheetAccessoryCycle,
    YTMULyricsSheetAccessoryCheckmark,
};

// A menu is a column of full-width row buttons, and a plain scroll view
// hands a drag that starts on a button to the button, so the menu only
// scrolled from its title bar. Here a drag always scrolls; a tap still
// reaches the row.
//
// The title bar (pinnedHeader) is laid out at the top of what is on screen,
// so the rows scroll under it. On a card it moves the card: a drag that
// starts there is the card's, not the scroll view's.
@interface YTMULyricsSheetScrollView : UIScrollView
@property (strong, nonatomic) UIView *pinnedHeader;
@property (assign, nonatomic) BOOL headerMovesSheet;
@end

@implementation YTMULyricsSheetScrollView
- (BOOL)touchesShouldCancelInContentView:(UIView *)view {
    return YES;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer == self.panGestureRecognizer && self.headerMovesSheet && self.pinnedHeader) {
        CGPoint point = [gestureRecognizer locationInView:self.pinnedHeader];
        if ([self.pinnedHeader pointInside:point withEvent:nil]) return NO;
    }
    return [super gestureRecognizerShouldBegin:gestureRecognizer];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UIView *header = self.pinnedHeader;
    if (!header) return;
    CGRect frame = header.frame;
    frame.origin = CGPointMake(0.0, self.contentOffset.y);
    frame.size.width = self.bounds.size.width;
    header.frame = frame;
    if (self.subviews.lastObject != header) [self bringSubviewToFront:header];
}
@end

// Where cards open once the user has dragged one: for this run of the app,
// while the window keeps the size it had then.
static CGPoint YTMULyricsCardOrigin;
static CGSize YTMULyricsCardOriginHostSize;
static BOOL YTMULyricsCardOriginSet;

static const CGFloat YTMULyricsSheetHeaderHeight = 46.0;

@interface YTMULyricsTabOverlayView () <UIGestureRecognizerDelegate>
@property (readwrite, nonatomic) YTMULyricsPanelLayoutMode layoutMode;
@property (readwrite, nonatomic) YTMULyricsWideLayoutSpec *currentSpec;
@property (readwrite, nonatomic) BOOL sheetIsCard;
@property (assign, nonatomic) CGSize lastLayoutSize;
@property (retain, nonatomic) NSTimer *nowPlayingTimer;
@property (copy, nonatomic) NSString *artworkDisplayKey;
@property (weak, nonatomic) UIView *sheetAnchorView;
@property (readwrite, nonatomic) UIPanGestureRecognizer *dismissPan;
@property (readwrite, nonatomic) BOOL showingQueue;
@property (readwrite, weak, nonatomic) UIView *sheetHeaderView;
@property (readwrite, weak, nonatomic) UIButton *sheetBackButton;
// The next sheet replaces the open one in place (menu ⇄ one of its pages)
// instead of closing it and opening anew.
@property (assign, nonatomic) BOOL sheetNavigating;
// The next sheet is one of the menu's pages: it gets a back button.
@property (assign, nonatomic) BOOL sheetOpensWithBack;
// Where the menu was scrolled to when one of its pages opened.
@property (assign, nonatomic) CGFloat menuScrollOffset;
@property (assign, nonatomic) BOOL restoreMenuScroll;
@property (readwrite, copy, nonatomic) NSArray<UIImageView *> *backdropBlobViews;
@property (readwrite, strong, nonatomic) UIColor *plainBackdropColor;
@property (assign, nonatomic) CGFloat backdropLuminance;
@property (readwrite, strong, nonatomic) UIView *routeButtonView;
@property (readwrite, nonatomic) BOOL playerHidden;
@property (strong, nonatomic) NSTimer *playerHideTimer;
@property (strong, nonatomic) YTMULyricsTouchWatcher *touchWatcher;
@property (strong, nonatomic) UITapGestureRecognizer *playerTap;
@end

// VoiceOver cannot drag: activating the grabber closes the panel.
@interface YTMULyricsGrabberButton : UIButton
@property (copy, nonatomic) void (^activateHandler)(void);
@end

@implementation YTMULyricsGrabberButton
- (BOOL)accessibilityActivate {
    if (!self.activateHandler) return NO;
    self.activateHandler();
    return YES;
}
@end

@implementation YTMULyricsTabOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.clipsToBounds = YES;
        self.userInteractionEnabled = YES;
        self.backgroundColor = [UIColor colorWithRed:0.035 green:0.095 blue:0.135 alpha:0.99];

        // Large-screen backdrop: the cover, heavily softened, under a dark
        // gradient. Hidden in the compact layout.
        self.backgroundImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        self.backgroundImageView.contentMode = UIViewContentModeScaleAspectFill;
        self.backgroundImageView.clipsToBounds = YES;
        self.backgroundImageView.userInteractionEnabled = NO;
        self.backgroundImageView.hidden = YES;
        [self addSubview:self.backgroundImageView];

        // Animated backdrop: soft patches of the cover's colours that
        // drift, turn and breathe over it.
        // Each patch sits in a holder: the holder circles and breathes,
        // the patch inside turns (two transforms on one layer would fight).
        NSMutableArray<UIImageView *> *blobs = [NSMutableArray array];
        for (NSUInteger idx = 0; idx < 3; idx++) {
            UIView *holder = [[UIView alloc] initWithFrame:CGRectZero];
            holder.userInteractionEnabled = NO;
            holder.hidden = YES;
            UIImageView *blob = [[UIImageView alloc] initWithFrame:CGRectZero];
            blob.contentMode = UIViewContentModeScaleToFill;
            blob.userInteractionEnabled = NO;
            blob.alpha = 0.92;
            [holder addSubview:blob];
            [self addSubview:holder];
            [blobs addObject:blob];
        }
        self.backdropBlobViews = blobs;

        YTMULyricsGradientView *dim = [[YTMULyricsGradientView alloc] initWithFrame:CGRectZero];
        CAGradientLayer *gradient = (CAGradientLayer *)dim.layer;
        gradient.colors = @[(id)[[UIColor blackColor] colorWithAlphaComponent:0.34].CGColor,
                            (id)[[UIColor blackColor] colorWithAlphaComponent:0.46].CGColor,
                            (id)[[UIColor blackColor] colorWithAlphaComponent:0.62].CGColor];
        gradient.locations = @[@0.0, @0.55, @1.0];
        dim.userInteractionEnabled = NO;
        dim.hidden = YES;
        self.backgroundDimView = dim;
        [self addSubview:dim];

        self.artworkShadowView = [[UIView alloc] initWithFrame:CGRectZero];
        self.artworkShadowView.backgroundColor = [UIColor clearColor];
        self.artworkShadowView.userInteractionEnabled = NO;
        self.artworkShadowView.layer.shadowColor = [UIColor blackColor].CGColor;
        self.artworkShadowView.layer.shadowOpacity = 0.45;
        self.artworkShadowView.layer.shadowRadius = 26.0;
        self.artworkShadowView.layer.shadowOffset = CGSizeMake(0.0, 14.0);
        self.artworkShadowView.hidden = YES;
        [self addSubview:self.artworkShadowView];

        self.artworkImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        self.artworkImageView.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.10];
        self.artworkImageView.contentMode = UIViewContentModeScaleAspectFill;
        self.artworkImageView.clipsToBounds = YES;
        self.artworkImageView.layer.cornerRadius = 8.0;
        self.artworkImageView.layer.cornerCurve = kCACornerCurveContinuous;
        self.artworkImageView.userInteractionEnabled = YES;
        UITapGestureRecognizer *artworkTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(ytmu_artworkTapped:)];
        [self.artworkImageView addGestureRecognizer:artworkTap];
        [self addSubview:self.artworkImageView];

        self.nowPlayingTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.nowPlayingTitleLabel.backgroundColor = [UIColor clearColor];
        self.nowPlayingTitleLabel.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightBold];
        self.nowPlayingTitleLabel.textColor = [UIColor whiteColor];
        self.nowPlayingTitleLabel.numberOfLines = 1;
        self.nowPlayingTitleLabel.adjustsFontSizeToFitWidth = YES;
        self.nowPlayingTitleLabel.minimumScaleFactor = 0.72;
        [self addSubview:self.nowPlayingTitleLabel];

        self.nowPlayingArtistLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.nowPlayingArtistLabel.backgroundColor = [UIColor clearColor];
        self.nowPlayingArtistLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        self.nowPlayingArtistLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.66];
        self.nowPlayingArtistLabel.numberOfLines = 1;
        self.nowPlayingArtistLabel.adjustsFontSizeToFitWidth = YES;
        self.nowPlayingArtistLabel.minimumScaleFactor = 0.76;
        [self addSubview:self.nowPlayingArtistLabel];

        self.menuButton = [UIButton buttonWithType:UIButtonTypeSystem];
        UIImage *menuImage = nil;
        if (@available(iOS 13.0, *)) menuImage = [UIImage systemImageNamed:@"ellipsis"];
        if (menuImage) {
            [self.menuButton setImage:menuImage forState:UIControlStateNormal];
        } else {
            [self.menuButton setTitle:@"..." forState:UIControlStateNormal];
            self.menuButton.titleLabel.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightBold];
        }
        self.menuButton.tintColor = [UIColor whiteColor];
        self.menuButton.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.12];
        self.menuButton.layer.cornerRadius = 17.0;
        self.menuButton.clipsToBounds = YES;
        [self.menuButton addTarget:self action:@selector(ytmu_presentLyricsMenu:) forControlEvents:UIControlEventTouchUpInside];
        YTMULyricsEnablePointerEffect(self.menuButton);
        [self addSubview:self.menuButton];

        self.headerSeparatorView = [[UIView alloc] initWithFrame:CGRectZero];
        self.headerSeparatorView.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.13];
        [self addSubview:self.headerSeparatorView];

        self.sourceScrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
        self.sourceScrollView.backgroundColor = [UIColor clearColor];
        self.sourceScrollView.showsHorizontalScrollIndicator = NO;
        self.sourceScrollView.alwaysBounceHorizontal = YES;
        self.sourceScrollView.hidden = YES;
        [self addSubview:self.sourceScrollView];

        NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
        NSArray *options = YTMULyricsPageSourceOptions();
        for (NSUInteger idx = 0; idx < options.count; idx++) {
            UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
            button.tag = idx;
            [button setTitle:options[idx][@"title"] forState:UIControlStateNormal];
            button.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
            button.contentEdgeInsets = UIEdgeInsetsMake(6, 13, 6, 13);
            button.layer.cornerRadius = 15.0;
            button.clipsToBounds = YES;
            [button addTarget:self action:@selector(ytmu_selectLyricsSource:) forControlEvents:UIControlEventTouchUpInside];
            [self.sourceScrollView addSubview:button];
            [buttons addObject:button];
        }
        self.sourceButtons = buttons;

        self.lyricsTextView = [[UITextView alloc] initWithFrame:CGRectZero];
        self.lyricsTextView.backgroundColor = [UIColor clearColor];
        self.lyricsTextView.editable = NO;
        self.lyricsTextView.selectable = YES;
        self.lyricsTextView.scrollEnabled = YES;
        self.lyricsTextView.showsVerticalScrollIndicator = NO;
        self.lyricsTextView.textContainerInset = UIEdgeInsetsZero;
        self.lyricsTextView.textContainer.lineFragmentPadding = 0;
        self.lyricsTextView.textColor = [UIColor whiteColor];
        [self addSubview:self.lyricsTextView];

        self.syncedLyricsView = [[YTMUSyncedLyricsView alloc] initWithFrame:CGRectZero];
        self.syncedLyricsView.backgroundColor = [UIColor clearColor];
        self.syncedLyricsView.hidden = YES;
        [self addSubview:self.syncedLyricsView];

        UISwipeGestureRecognizer *left = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(ytmu_cycleLyricsSource:)];
        left.direction = UISwipeGestureRecognizerDirectionLeft;
        [self.lyricsTextView addGestureRecognizer:left];
        UISwipeGestureRecognizer *right = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(ytmu_cycleLyricsSource:)];
        right.direction = UISwipeGestureRecognizerDirectionRight;
        [self.lyricsTextView addGestureRecognizer:right];

        UISwipeGestureRecognizer *syncedLeft = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(ytmu_cycleLyricsSource:)];
        syncedLeft.direction = UISwipeGestureRecognizerDirectionLeft;
        [self.syncedLyricsView addGestureRecognizer:syncedLeft];
        UISwipeGestureRecognizer *syncedRight = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(ytmu_cycleLyricsSource:)];
        syncedRight.direction = UISwipeGestureRecognizerDirectionRight;
        [self.syncedLyricsView addGestureRecognizer:syncedRight];

        self.attributionLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.attributionLabel.backgroundColor = [UIColor clearColor];
        self.attributionLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
        self.attributionLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.58];
        self.attributionLabel.numberOfLines = 2;
        self.attributionLabel.adjustsFontSizeToFitWidth = YES;
        self.attributionLabel.minimumScaleFactor = 0.82;
        [self addSubview:self.attributionLabel];

        self.controlsView = [[YTMULyricsNowPlayingControlsView alloc] initWithFrame:CGRectZero];
        self.controlsView.hidden = YES;
        [self addSubview:self.controlsView];

        self.sourceChipButton = [self ytmu_toolButtonWithSymbol:@"music.note.list" action:@selector(ytmu_sourceChipTapped:)];
        self.textSizeChipButton = [self ytmu_toolButtonWithSymbol:@"textformat.size" action:@selector(ytmu_textSizeChipTapped:)];
        self.translateButton = [self ytmu_toolButtonWithSymbol:@"character.bubble" action:@selector(ytmu_toggleTranslation)];
        self.translateButton.accessibilityLabel = YTMULyricsPageLocalized(@"BILINGUAL_LYRICS", @"Bilingual lyrics");
        self.queueButton = [self ytmu_toolButtonWithSymbol:@"list.bullet" action:@selector(ytmu_toggleQueue)];
        self.queueButton.accessibilityLabel = YTMULyricsPageLocalized(@"LYRICS_UP_NEXT", @"Up next");
        self.queueView = [[YTMULyricsQueueView alloc] initWithFrame:CGRectZero];
        self.queueView.hidden = YES;
        self.queueView.alpha = 0.0;
        [self insertSubview:self.queueView aboveSubview:self.attributionLabel];
        self.immersiveButton = [self ytmu_toolButtonWithSymbol:@"arrow.up.left.and.arrow.down.right" action:@selector(ytmu_toggleImmersive)];
        self.immersiveButton.accessibilityLabel = YTMULyricsPageLocalized(@"LYRICS_IMMERSIVE", @"Lyrics only");

        // AirPlay for the phone layouts' tool buttons: AVKit's picker on a
        // tool button's square, opening the system's route menu itself.
        Class pickerClass = NSClassFromString(@"AVRoutePickerView");
        if (pickerClass && [pickerClass isSubclassOfClass:[UIView class]]) {
            UIView *square = [[UIView alloc] initWithFrame:CGRectZero];
            square.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.14];
            square.layer.cornerRadius = 10.0;
            square.layer.cornerCurve = kCACornerCurveContinuous;
            square.clipsToBounds = YES;
            square.hidden = YES;
            UIView *picker = [[pickerClass alloc] initWithFrame:CGRectZero];
            picker.tintColor = [UIColor whiteColor];
            YTMUSafeSetValueForKey(picker, @"activeTintColor", [UIColor colorWithRed:0.42 green:0.78 blue:1.0 alpha:1.0]);
            picker.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [square addSubview:picker];
            [self addSubview:square];
            self.routeButtonView = square;
        }
        self.playerIdleSeconds = 4.0;

        // Apple-style grabber: a pill at the top centre to pull the panel
        // down by.
        YTMULyricsGrabberButton *grabber = [YTMULyricsGrabberButton buttonWithType:UIButtonTypeCustom];
        __weak YTMULyricsTabOverlayView *weakOverlay = self;
        grabber.activateHandler = ^{ [weakOverlay ytmu_closePanel]; };
        self.grabberButton = grabber;
        UIView *pill = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 36.0, 5.0)];
        pill.userInteractionEnabled = NO;
        pill.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.42];
        pill.layer.cornerRadius = 2.5;
        pill.tag = 902;
        [self.grabberButton addSubview:pill];
        self.grabberButton.accessibilityLabel = YTMULyricsPageLocalized(@"LYRICS_KEY_CLOSE", @"Close lyrics");
        self.grabberButton.hidden = YES;
        [self.grabberButton addTarget:self action:@selector(ytmu_grabberTapped) forControlEvents:UIControlEventTouchUpInside];
        YTMULyricsEnablePointerEffect(self.grabberButton);
        [self addSubview:self.grabberButton];

        // Pulling down anywhere but the lyrics, the queue and the controls
        // drags the large layouts closed, as in Apple Music. The panel
        // controller is the one that moves; it adds itself as a target.
        self.dismissPan = [[UIPanGestureRecognizer alloc] init];
        self.dismissPan.delegate = self;
        self.dismissPan.enabled = NO;
        self.dismissPan.maximumNumberOfTouches = 1;
        [self addGestureRecognizer:self.dismissPan];

        // The phone's player: kept while a finger is down, brought back by
        // a tap anywhere once it has gone.
        __weak YTMULyricsTabOverlayView *weakSelf = self;
        self.touchWatcher = [[YTMULyricsTouchWatcher alloc] initWithTarget:nil action:nil];
        self.touchWatcher.delegate = self;
        self.touchWatcher.touchesBegan = ^{
            [weakSelf.playerHideTimer invalidate];
            weakSelf.playerHideTimer = nil;
        };
        self.touchWatcher.touchesEnded = ^{ [weakSelf ytmu_schedulePlayerHide]; };
        [self addGestureRecognizer:self.touchWatcher];
        self.playerTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(ytmu_playerTapped:)];
        self.playerTap.cancelsTouchesInView = NO;
        self.playerTap.delegate = self;
        [self addGestureRecognizer:self.playerTap];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(ytmu_appPlayingDidChange:)
                                                     name:YTMULyricsAppPlayingDidChangeNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(ytmu_voiceOverDidChange:)
                                                     name:UIAccessibilityVoiceOverStatusDidChangeNotification
                                                   object:nil];

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(ytmu_renderTabOverlay)
                                                     name:YTMULyricsDidUpdateNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(ytmu_handleLyricsSettingsDidChange:)
                                                     name:YTMULyricsSettingsDidChangeNotification
                                                   object:nil];
        [self ytmu_updateSourceButtons];
        [self ytmu_updateNowPlayingHeader];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_nowPlayingTimer invalidate];
    [_playerHideTimer invalidate];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    BOOL resized = !CGSizeEqualToSize(size, self.lastLayoutSize);
    self.lastLayoutSize = size;
    // A card is anchored to a button that a rotation moves; close it rather
    // than leave it floating at the old spot. (Bottom sheets resize with
    // their host and stay.)
    if (resized && self.sheetIsCard && self.sheetContentView) [self ytmu_dismissSheet];
    // The patches' orbits are sized to the screen.
    if (resized && self.backdropBlobViews.firstObject.superview.hidden == NO) {
        [self ytmu_stopBlobAnimations];
        [self ytmu_updateBackdropAnimation];
    }

    YTMULyricsPanelLayoutMode mode = [self ytmu_resolvedLayoutMode];
    BOOL modeChanged = mode != self.layoutMode;
    if (modeChanged) {
        if (self.sheetContentView) [self ytmu_dismissSheet];
        self.layoutMode = mode;
        [self ytmu_applyLayoutStyle];
    }
    if (mode == YTMULyricsPanelLayoutModeCompact) {
        self.currentSpec = nil;
        [self ytmu_layoutCompact];
    } else {
        [self ytmu_layoutRegular];
    }
    if (modeChanged) {
        // The lyrics change size with the layout: render them again.
        self.lastRenderSignature = nil;
        [self ytmu_renderTabOverlay];
        UIViewController *controller = [self ytmu_presentingViewController];
        if (@available(iOS 11.0, *)) [controller setNeedsUpdateOfHomeIndicatorAutoHidden];
        // The panel shows its close button only in the compact layout.
        if (controller.view != self) [controller.view setNeedsLayout];
    }
}

- (void)ytmu_layoutCompact {
    CGFloat sideInset = MAX(24.0, MIN(34.0, self.bounds.size.width * 0.07));
    CGFloat bottomInset = 12.0;
    CGFloat safeTop = 0.0;
    CGFloat safeRight = 0.0;
    if (@available(iOS 11.0, *)) {
        bottomInset += self.safeAreaInsets.bottom;
        safeTop = self.safeAreaInsets.top;
        safeRight = self.safeAreaInsets.right;
    }
    CGFloat attributionHeight = self.attributionLabel.text.length ? 30.0 : 0.0;
    CGFloat headerTop = safeTop + 8.0;
    CGFloat artworkSize = 48.0;
    CGFloat closeReserve = 46.0;
    CGFloat menuSize = 34.0;
    CGFloat menuX = self.bounds.size.width - safeRight - sideInset - closeReserve - menuSize;
    if (menuX < sideInset + artworkSize + 16.0) menuX = self.bounds.size.width - safeRight - sideInset - menuSize;
    self.artworkImageView.frame = CGRectMake(sideInset, headerTop, artworkSize, artworkSize);
    self.menuButton.frame = CGRectMake(menuX, headerTop + 7.0, menuSize, menuSize);

    CGFloat labelX = CGRectGetMaxX(self.artworkImageView.frame) + 14.0;
    CGFloat labelRight = MIN(menuX - 12.0, self.bounds.size.width - safeRight - sideInset);
    CGFloat labelWidth = MAX(80.0, labelRight - labelX);
    self.nowPlayingTitleLabel.frame = CGRectMake(labelX, headerTop + 4.0, labelWidth, 22.0);
    self.nowPlayingArtistLabel.frame = CGRectMake(labelX, CGRectGetMaxY(self.nowPlayingTitleLabel.frame) + 1.0, labelWidth, 19.0);
    self.headerSeparatorView.frame = CGRectMake(sideInset,
                                                CGRectGetMaxY(self.artworkImageView.frame) + 18.0,
                                                self.bounds.size.width - sideInset * 2.0 - safeRight,
                                                1.0 / MAX(1.0, UIScreen.mainScreen.scale));

    self.sourceScrollView.frame = CGRectMake(sideInset, CGRectGetMaxY(self.headerSeparatorView.frame), self.bounds.size.width - sideInset * 2.0, 1.0);

    CGFloat textY = CGRectGetMaxY(self.headerSeparatorView.frame) + 12.0;
    CGFloat attributionY = self.bounds.size.height - bottomInset - attributionHeight;
    self.lyricsTextView.frame = CGRectMake(sideInset,
                                           textY,
                                           self.bounds.size.width - sideInset * 2.0,
                                           MAX(80.0, attributionY - textY - 10.0));
    self.syncedLyricsView.frame = self.lyricsTextView.frame;
    self.attributionLabel.frame = CGRectMake(sideInset, attributionY, self.bounds.size.width - sideInset * 2.0, attributionHeight);
    self.queueView.frame = CGRectZero;
    [self ytmu_layoutSourceButtons];
}

- (void)ytmu_renderTabOverlay {
    if (!YTMULyricsPageReplacementEnabled()) {
        self.hidden = YES;
        return;
    }

    YTMULyricsManager *manager = [YTMULyricsManager sharedManager];
    [self ytmu_updateNowPlayingHeader];
    BOOL canDisplayResult = manager.currentResult.hasText &&
                            (manager.state == YTMULyricsFetchStateDone || manager.state == YTMULyricsFetchStateFetching);
    BOOL useSynced = manager.currentResult.isSynced && canDisplayResult;
    self.lyricsTextView.hidden = useSynced;
    self.syncedLyricsView.hidden = !useSynced;
    self.syncedLyricsView.playerViewController = self.playerViewController;
    if (!self.syncedLyricsView.playerViewController) {
        self.syncedLyricsView.playerViewController = [YTMULyricsPlaybackState sharedState].playerViewController;
    }
    self.controlsView.playerViewController = self.syncedLyricsView.playerViewController;

    NSString *signature = [NSString stringWithFormat:@"%ld|%lu|%lu|%@|%.0f|%ld|%@|%@|%@|%@|%@|%@|%ld|%d|%ld",
                           (long)manager.state,
                           (unsigned long)manager.resultRevision,
                           (unsigned long)manager.translationRevision,
                           YTMULyricsPageString(@"lyricsPreferredSource", @"auto"),
                           YTMULyricsPageBaseFontSize(),
                           (long)YTMULyricsPageTimingOffsetMs(),
                           YTMULyricsPageString(@"lyricsConvertChinese", @"disabled"),
                           YTMULyricsPageString(@"lyricsLineEffect", @"fancy"),
                           YTMULyricsPageString(@"lyricsDefaultText", @"♪"),
                           YTMULyricsPageBool(@"lyricsRomanization") ? @"1" : @"0",
                           YTMULyricsPageBool(@"lyricsShowTimeCodes") ? @"1" : @"0",
                           manager.translationAttribution ?: @"",
                           (long)self.layoutMode,
                           [self ytmu_isImmersive] ? 1 : 0,
                           (long)[self ytmu_lyricsAlignment]];
    if ([signature isEqualToString:self.lastRenderSignature]) {
        if (useSynced) [self.syncedLyricsView reloadFromManager];
        return;
    }
    self.lastRenderSignature = signature;

    if (useSynced) {
        [self.syncedLyricsView reloadFromManager];
    } else {
        NSAttributedString *text = YTMULyricsPageAttributedText(self.lyricsTextView, @"");
        if (self.layoutMode != YTMULyricsPanelLayoutModeCompact) {
            text = YTMULyricsScaledAttributedText(text, YTMULyricsPanelFontScale(self.layoutMode, [self ytmu_isImmersive]), [self ytmu_lyricsAlignment]);
        }
        self.lyricsTextView.attributedText = text;
    }
    self.attributionLabel.text = YTMULyricsPageAttributionText();
    [self ytmu_updateSourceButtons];
    [self ytmu_updateChipTitles];
    [self setNeedsLayout];

    YTMULyricsLog(@"lyrics tab overlay rendered state=%ld source=%@ lines=%lu translated=%lu",
                  (long)manager.state,
                  manager.currentResult.sourceName ?: @"<none>",
                  (unsigned long)manager.displayLineTexts.count,
                  (unsigned long)manager.translatedLines.count);
}

- (void)ytmu_updateNowPlayingHeader {
    NSString *title = YTMULyricsPageNowPlayingTitle();
    NSString *artist = YTMULyricsPageNowPlayingArtist();
    BOOL textChanged = NO;
    if (![self.nowPlayingTitleLabel.text isEqualToString:title]) { self.nowPlayingTitleLabel.text = title; textChanged = YES; }
    if (![self.nowPlayingArtistLabel.text isEqualToString:artist]) { self.nowPlayingArtistLabel.text = artist; textChanged = YES; }
    // The lyrics-only header hugs the title, so a new title moves the ⋯.
    if (textChanged && self.layoutMode != YTMULyricsPanelLayoutModeCompact && [self ytmu_isImmersive]) [self setNeedsLayout];
    if (self.layoutMode == YTMULyricsPanelLayoutModeCompact) {
        UIImage *artwork = YTMULyricsPageNowPlayingArtwork(CGSizeMake(96.0, 96.0));
        self.artworkImageView.image = artwork;
        self.artworkImageView.backgroundColor = artwork ? [UIColor clearColor] : [[UIColor whiteColor] colorWithAlphaComponent:0.10];
        self.artworkDisplayKey = nil;
        return;
    }

    // Large layout: the cover is shown big, so prefer the full-resolution
    // thumbnail from the player response; until it arrives (or when there
    // is none) use the lock-screen artwork.
    [self ytmu_refreshHighResArtwork];
    UIImage *image = self.highResArtwork;
    NSString *displayKey = nil;
    if (image) {
        displayKey = [@"hd|" stringByAppendingString:self.highResArtworkURL ?: @""];
    } else {
        image = YTMULyricsPageNowPlayingArtwork(CGSizeMake(600.0, 600.0));
        displayKey = image ? [NSString stringWithFormat:@"np|%@|%@", title ?: @"", artist ?: @""] : @"none";
    }
    if ([displayKey isEqualToString:self.artworkDisplayKey]) return;
    self.artworkDisplayKey = displayKey;
    UIImage *backdrop = YTMULyricsBlurredBackdropImage(image);
    NSArray<UIImage *> *blobImages = YTMULyricsBackdropBlobImages(backdrop, self.backdropBlobViews.count);
    self.backdropLuminance = backdrop ? YTMULyricsImageAverageLuminance(backdrop) : 0.0;
    self.plainBackdropColor = YTMULyricsPlainBackdropColor(image);
    [self ytmu_applyBackdropDim];
    BOOL animated = self.window != nil && self.artworkImageView.image != nil;
    void (^setBlobs)(void) = ^{
        for (NSUInteger idx = 0; idx < self.backdropBlobViews.count; idx++) {
            self.backdropBlobViews[idx].image = idx < blobImages.count ? blobImages[idx] : nil;
        }
    };
    void (^apply)(void) = ^{
        self.artworkImageView.image = image;
        self.artworkImageView.backgroundColor = image ? [UIColor clearColor] : [[UIColor whiteColor] colorWithAlphaComponent:0.10];
        self.backgroundImageView.image = backdrop;
        setBlobs();
        [self ytmu_applyBackdropColor];
    };
    if (animated) {
        [UIView transitionWithView:self.artworkImageView duration:0.35 options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction animations:^{
            self.artworkImageView.image = image;
            self.artworkImageView.backgroundColor = image ? [UIColor clearColor] : [[UIColor whiteColor] colorWithAlphaComponent:0.10];
        } completion:nil];
        [UIView transitionWithView:self.backgroundImageView duration:0.6 options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction animations:^{
            self.backgroundImageView.image = backdrop;
        } completion:nil];
        for (UIImageView *blob in self.backdropBlobViews) {
            [UIView transitionWithView:blob duration:0.6 options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction animations:^{} completion:nil];
        }
        setBlobs();
        [UIView animateWithDuration:0.6 delay:0.0 options:UIViewAnimationOptionAllowUserInteraction animations:^{
            [self ytmu_applyBackdropColor];
        } completion:nil];
    } else {
        apply();
    }
}

- (void)ytmu_refreshHighResArtwork {
    NSString *thumbnail = YTMULyricsArtworkThumbnailURLForPlayer([self ytmu_player]);
    NSURL *url = YTMULyricsArtworkResizedURL(thumbnail, 1200);
    NSString *key = url.absoluteString;
    // No response right now (between songs): keep what is on screen.
    if (!key.length || [key isEqualToString:self.highResArtworkURL]) return;
    self.highResArtworkURL = key;
    YTMULyricsArtworkLoader *loader = [YTMULyricsArtworkLoader sharedLoader];
    self.highResArtwork = [loader cachedImageForKey:key];
    if (self.highResArtwork) return;
    __weak YTMULyricsTabOverlayView *weakSelf = self;
    [loader loadImageForKey:key url:url completion:^(UIImage *image) {
        YTMULyricsTabOverlayView *strongSelf = weakSelf;
        if (!strongSelf || !image || ![strongSelf.highResArtworkURL isEqualToString:key]) return;
        strongSelf.highResArtwork = image;
        if (strongSelf.layoutMode != YTMULyricsPanelLayoutModeCompact) [strongSelf ytmu_updateNowPlayingHeader];
    }];
}

- (UIViewController *)ytmu_presentingViewController {
    UIResponder *responder = self;
    while (responder) {
        if ([responder isKindOfClass:[UIViewController class]]) return (UIViewController *)responder;
        responder = responder.nextResponder;
    }
    UIViewController *controller = UIApplication.sharedApplication.keyWindow.rootViewController;
    while (controller.presentedViewController) controller = controller.presentedViewController;
    return controller;
}

- (UIView *)ytmu_sheetHostView {
    UIViewController *controller = [self ytmu_presentingViewController];
    return controller.view ?: self;
}

- (UIColor *)ytmu_sheetBackgroundColor {
    return [UIColor colorWithRed:0.095 green:0.105 blue:0.120 alpha:0.98];
}

- (UIColor *)ytmu_sheetSeparatorColor {
    return [[UIColor whiteColor] colorWithAlphaComponent:0.075];
}

// The space a card may take in `host`: inside the safe area, off the edges.
- (CGRect)ytmu_cardAreaInHost:(UIView *)host {
    UIEdgeInsets safe = UIEdgeInsetsZero;
    if (@available(iOS 11.0, *)) safe = host.safeAreaInsets;
    UIEdgeInsets margins = UIEdgeInsetsMake(MAX(16.0, safe.top + 8.0), safe.left + 16.0,
                                            MAX(24.0, safe.bottom + 12.0), safe.right + 16.0);
    return UIEdgeInsetsInsetRect(host.bounds, margins);
}

static CGRect YTMULyricsClampCardFrame(CGRect frame, CGRect area) {
    frame.size.width = MIN(frame.size.width, MAX(0.0, area.size.width));
    frame.size.height = MIN(frame.size.height, MAX(0.0, area.size.height));
    frame.origin.x = MIN(MAX(frame.origin.x, CGRectGetMinX(area)), CGRectGetMaxX(area) - frame.size.width);
    frame.origin.y = MIN(MAX(frame.origin.y, CGRectGetMinY(area)), CGRectGetMaxY(area) - frame.size.height);
    return frame;
}

- (void)ytmu_prepareSheetWithHeight:(CGFloat)height title:(NSString *)title {
    // Going from the menu to one of its pages (or back) swaps the sheet in
    // place: same spot, same backdrop, a quick cross-fade.
    UIView *previous = (self.sheetNavigating && self.sheetBackdropView) ? self.sheetContentView : nil;
    BOOL hasBack = self.sheetOpensWithBack;
    self.sheetNavigating = NO;
    self.sheetOpensWithBack = NO;
    UIView *backdrop = nil;
    CGRect previousFrame = CGRectZero;
    if (previous) {
        backdrop = self.sheetBackdropView;
        previousFrame = CGRectMake(previous.center.x - previous.bounds.size.width / 2.0,
                                   previous.center.y - previous.bounds.size.height / 2.0,
                                   previous.bounds.size.width, previous.bounds.size.height);
        self.sheetContentView = nil;
        self.sheetValueLabel = nil;
        previous.userInteractionEnabled = NO;
        [UIView animateWithDuration:0.12 delay:0.0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
            previous.alpha = 0.0;
        } completion:^(__unused BOOL finished) {
            [previous removeFromSuperview];
        }];
    } else {
        [self ytmu_dismissSheet];
    }
    UIView *host = [self ytmu_sheetHostView];
    UIEdgeInsets safe = UIEdgeInsetsZero;
    if (@available(iOS 11.0, *)) safe = host.safeAreaInsets;
    // 0.5 host-height cap was too tight for the source menu after we
    // grew to 7 rows (7 × 48 + 54 title + safe.bottom ≈ 424pt, which
    // hits the 50% cap on common ~844pt screens and clips the home-
    // indicator area). Allow up to 0.62 so the last row stays
    // tappable, while still preventing absurd sheets on big lists.
    CGFloat sheetHeight = MIN(host.bounds.size.height * 0.62, height + safe.bottom);
    BOOL card = YTMULyricsPanelLayoutModeIsLarge(self.layoutMode);
    self.sheetIsCard = card;

    if (!backdrop) {
        backdrop = [[UIView alloc] initWithFrame:host.bounds];
        backdrop.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:card ? 0.18 : 0.32];
        backdrop.alpha = 0.0;
        backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(ytmu_dismissSheet)];
        [backdrop addGestureRecognizer:tap];
        [host addSubview:backdrop];
        self.sheetBackdropView = backdrop;
    }

    // The sheet scrolls, so a menu taller than the space it gets (a phone
    // in landscape, a card near the bottom) stays reachable.
    YTMULyricsSheetScrollView *sheet = [[YTMULyricsSheetScrollView alloc] initWithFrame:CGRectMake(0.0,
                                                                        host.bounds.size.height,
                                                                        host.bounds.size.width,
                                                                        sheetHeight)];
    sheet.backgroundColor = [self ytmu_sheetBackgroundColor];
    sheet.showsHorizontalScrollIndicator = NO;
    sheet.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    sheet.delaysContentTouches = NO;
    sheet.canCancelContentTouches = YES;
    sheet.alwaysBounceVertical = NO;
    if (@available(iOS 11.0, *)) sheet.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    sheet.scrollIndicatorInsets = UIEdgeInsetsMake(YTMULyricsSheetHeaderHeight, 0.0, 6.0, 0.0);
    sheet.layer.cornerCurve = kCACornerCurveContinuous;
    if (card) {
        // On a big screen a full-width sheet is a long way from the button
        // that opened it: show a card next to that button instead. Once
        // the user has moved a card, cards open where they put it.
        CGRect area = [self ytmu_cardAreaInHost:host];
        CGFloat width = MIN(420.0, area.size.width);
        CGFloat cardHeight = MIN(height + 8.0, area.size.height);
        CGRect frame;
        if (previous) {
            frame = CGRectMake(previousFrame.origin.x, previousFrame.origin.y, width, cardHeight);
        } else if (YTMULyricsCardOriginSet && CGSizeEqualToSize(YTMULyricsCardOriginHostSize, host.bounds.size)) {
            frame = CGRectMake(YTMULyricsCardOrigin.x, YTMULyricsCardOrigin.y, width, cardHeight);
        } else {
            UIView *anchor = self.sheetAnchorView ?: self.menuButton;
            CGRect anchorRect = anchor.window ? [anchor convertRect:anchor.bounds toView:host] : CGRectMake(host.bounds.size.width - 80.0, safe.top + 15.0, 34.0, 34.0);
            CGFloat roomBelow = CGRectGetMaxY(area) - CGRectGetMaxY(anchorRect) - 8.0;
            CGFloat roomAbove = CGRectGetMinY(anchorRect) - 8.0 - CGRectGetMinY(area);
            CGFloat y;
            if (cardHeight <= roomBelow) y = CGRectGetMaxY(anchorRect) + 8.0;
            else if (cardHeight <= roomAbove) y = CGRectGetMinY(anchorRect) - 8.0 - cardHeight;
            else y = CGRectGetMidY(anchorRect) - cardHeight / 2.0;   // fits neither side whole: over the button
            frame = CGRectMake(CGRectGetMidX(anchorRect) - width / 2.0, y, width, cardHeight);
        }
        sheet.frame = YTMULyricsClampCardFrame(frame, area);
        sheet.contentSize = CGSizeMake(width, height + 8.0);
        sheet.layer.cornerRadius = 18.0;
        sheet.layer.borderWidth = 1.0 / MAX(1.0, UIScreen.mainScreen.scale);
        sheet.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.10].CGColor;
        sheet.alpha = 0.0;
        if (!previous) sheet.transform = CGAffineTransformMakeScale(0.96, 0.96);
    } else {
        sheet.contentSize = CGSizeMake(host.bounds.size.width, height);
        sheet.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
        sheet.layer.cornerRadius = 22.0;
        if (@available(iOS 11.0, *)) {
            sheet.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
        }
    }
    self.sheetAnchorView = nil;
    [host addSubview:sheet];
    self.sheetContentView = sheet;

    // The title bar: grabber (cards), back button (the menu's pages),
    // title, hairline.
    CGFloat sheetWidth = sheet.bounds.size.width;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, sheetWidth, YTMULyricsSheetHeaderHeight)];
    header.backgroundColor = [self ytmu_sheetBackgroundColor];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    if (card) {
        UIView *grabber = [[UIView alloc] initWithFrame:CGRectMake(floor((sheetWidth - 36.0) / 2.0), 5.0, 36.0, 4.0)];
        grabber.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
        grabber.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.24];
        grabber.layer.cornerRadius = 2.0;
        grabber.userInteractionEnabled = NO;
        [header addSubview:grabber];
    }
    UILabel *titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(56.0, card ? 15.0 : 12.0, MAX(0.0, sheetWidth - 112.0), 22.0)];
    titleLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    titleLabel.text = title;
    titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    titleLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.72];
    titleLabel.textAlignment = NSTextAlignmentCenter;
    titleLabel.adjustsFontSizeToFitWidth = YES;
    titleLabel.minimumScaleFactor = 0.8;
    titleLabel.accessibilityTraits = UIAccessibilityTraitHeader;
    [header addSubview:titleLabel];
    if (hasBack) {
        UIButton *back = [UIButton buttonWithType:UIButtonTypeSystem];
        back.frame = CGRectMake(6.0, card ? 4.0 : 1.0, 46.0, 42.0);
        back.tintColor = [[UIColor whiteColor] colorWithAlphaComponent:0.86];
        UIImage *chevron = nil;
        if (@available(iOS 13.0, *)) {
            chevron = [UIImage systemImageNamed:@"chevron.left"
                              withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17.0 weight:UIImageSymbolWeightSemibold]];
        }
        if (chevron) [back setImage:chevron forState:UIControlStateNormal];
        else [back setTitle:@"‹" forState:UIControlStateNormal];
        back.accessibilityLabel = YTMULyricsPageLocalized(@"LYRICS_BACK", @"Back");
        back.accessibilityIdentifier = @"lyricsSheetBack";
        [back addTarget:self action:@selector(ytmu_sheetBack) forControlEvents:UIControlEventTouchUpInside];
        YTMULyricsAddPointerHover(back);
        [header addSubview:back];
        self.sheetBackButton = back;
    } else {
        self.sheetBackButton = nil;
    }
    CGFloat hairline = 1.0 / MAX(1.0, UIScreen.mainScreen.scale);
    UIView *separator = [[UIView alloc] initWithFrame:CGRectMake(0.0, YTMULyricsSheetHeaderHeight - hairline, sheetWidth, hairline)];
    separator.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    separator.backgroundColor = [self ytmu_sheetSeparatorColor];
    [header addSubview:separator];
    [sheet addSubview:header];
    sheet.pinnedHeader = header;
    self.sheetHeaderView = header;
    if (card) {
        sheet.headerMovesSheet = YES;
        UIPanGestureRecognizer *move = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(ytmu_cardHeaderPanned:)];
        [header addGestureRecognizer:move];
    }

    if (previous) {
        if (!card) {
            sheet.frame = CGRectMake(0.0, host.bounds.size.height - sheetHeight, sheetWidth, sheetHeight);
            sheet.alpha = 0.0;
        }
        [UIView animateWithDuration:0.18 delay:0.04 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut animations:^{
            sheet.alpha = 1.0;
        } completion:^(__unused BOOL finished) {
            if (sheet.contentSize.height > sheet.bounds.size.height + 1.0) [sheet flashScrollIndicators];
        }];
        UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, titleLabel);
        return;
    }
    if (card) {
        [UIView animateWithDuration:0.22
                              delay:0.0
             usingSpringWithDamping:0.9
              initialSpringVelocity:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                         animations:^{
            backdrop.alpha = 1.0;
            sheet.alpha = 1.0;
            sheet.transform = CGAffineTransformIdentity;
        } completion:^(BOOL finished) {
            // More rows below the fold: say so.
            if (sheet.contentSize.height > sheet.bounds.size.height + 1.0) [sheet flashScrollIndicators];
        }];
        return;
    }
    sheet.frame = CGRectMake(0.0, host.bounds.size.height, sheetWidth, sheetHeight);
    CGRect finalFrame = sheet.frame;
    finalFrame.origin.y = host.bounds.size.height - sheetHeight;
    [UIView animateWithDuration:0.24
                          delay:0.0
         usingSpringWithDamping:0.92
          initialSpringVelocity:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                     animations:^{
        backdrop.alpha = 1.0;
        sheet.frame = finalFrame;
    } completion:nil];
}

#pragma mark Moving a card

- (void)ytmu_cardHeaderPanned:(UIPanGestureRecognizer *)pan {
    UIView *host = self.sheetContentView.superview;
    if (!host) return;
    CGPoint delta = [pan translationInView:host];
    [pan setTranslation:CGPointZero inView:host];
    BOOL finished = pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled;
    [self ytmu_moveCardBy:delta finished:finished];
    // Picked up while it moves, set down after.
    UIView *sheet = self.sheetContentView;
    if (pan.state == UIGestureRecognizerStateBegan || finished) {
        CGAffineTransform transform = finished ? CGAffineTransformIdentity : CGAffineTransformMakeScale(1.015, 1.015);
        [UIView animateWithDuration:0.18 delay:0.0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
            sheet.transform = transform;
            sheet.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:finished ? 0.10 : 0.22].CGColor;
        } completion:nil];
    }
}

- (void)ytmu_moveCardBy:(CGPoint)delta finished:(BOOL)finished {
    UIView *sheet = self.sheetContentView;
    UIView *host = sheet.superview;
    if (!sheet || !host || !self.sheetIsCard) return;
    CGSize size = sheet.bounds.size;
    CGRect frame = CGRectMake(sheet.center.x - size.width / 2.0 + delta.x, sheet.center.y - size.height / 2.0 + delta.y, size.width, size.height);
    frame = YTMULyricsClampCardFrame(frame, [self ytmu_cardAreaInHost:host]);
    sheet.center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    if (finished) {
        YTMULyricsCardOrigin = frame.origin;
        YTMULyricsCardOriginHostSize = host.bounds.size;
        YTMULyricsCardOriginSet = YES;
    }
}

+ (void)ytmu_forgetCardPosition {
    YTMULyricsCardOriginSet = NO;
}

#pragma mark Menu pages

- (void)ytmu_rememberMenuScroll {
    if ([self.sheetContentView isKindOfClass:[UIScrollView class]]) {
        self.menuScrollOffset = [(UIScrollView *)self.sheetContentView contentOffset].y;
    }
    self.sheetNavigating = YES;
    self.sheetOpensWithBack = YES;
}

- (void)ytmu_presentFontSheetFromMenu {
    [self ytmu_rememberMenuScroll];
    [self ytmu_presentFontSheet];
}

- (void)ytmu_presentTimingSheetFromMenu {
    [self ytmu_rememberMenuScroll];
    [self ytmu_presentTimingSheet];
}

- (void)ytmu_sheetBack {
    if (!self.sheetContentView) return;
    self.sheetNavigating = YES;
    self.restoreMenuScroll = YES;
    [self ytmu_presentLyricsMenu:nil];
}

- (UILabel *)ytmu_sheetLabelWithFrame:(CGRect)frame font:(UIFont *)font color:(UIColor *)color {
    UILabel *label = [[UILabel alloc] initWithFrame:frame];
    label.font = font;
    label.textColor = color;
    label.numberOfLines = 1;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.72;
    return label;
}

- (UIButton *)ytmu_addSheetRowAtY:(CGFloat)y
                           symbol:(NSString *)symbol
                            title:(NSString *)title
                            value:(NSString *)value
                          enabled:(BOOL)enabled
                           target:(id)target
                           action:(SEL)action {
    return [self ytmu_addSheetRowAtY:y symbol:symbol title:title value:value enabled:enabled target:target action:action
                           accessory:action ? YTMULyricsSheetAccessoryChevron : YTMULyricsSheetAccessoryNone];
}

// What sits at the right end of a row: › opens a page, ⌃⌄ steps through
// values in place, ✓ marks the choice in a list.
- (UIButton *)ytmu_addSheetRowAtY:(CGFloat)y
                           symbol:(NSString *)symbol
                            title:(NSString *)title
                            value:(NSString *)value
                          enabled:(BOOL)enabled
                           target:(id)target
                           action:(SEL)action
                        accessory:(YTMULyricsSheetAccessory)accessory {
    UIView *sheet = self.sheetContentView;
    CGFloat width = sheet.bounds.size.width;
    UIButton *row = [UIButton buttonWithType:UIButtonTypeCustom];
    row.frame = CGRectMake(0.0, y, width, 48.0);
    row.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    row.enabled = enabled;
    row.backgroundColor = [UIColor clearColor];
    if (target && action) [row addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    [sheet addSubview:row];

    UIImage *image = nil;
    if (@available(iOS 13.0, *)) image = [UIImage systemImageNamed:symbol];
    if (image) {
        UIImageView *icon = [[UIImageView alloc] initWithImage:image];
        icon.frame = CGRectMake(22.0, 14.0, 20.0, 20.0);
        icon.contentMode = UIViewContentModeScaleAspectFit;
        icon.tintColor = [[UIColor whiteColor] colorWithAlphaComponent:enabled ? 0.74 : 0.32];
        icon.userInteractionEnabled = NO;
        [row addSubview:icon];
    }

    UILabel *titleLabel = [self ytmu_sheetLabelWithFrame:CGRectMake(58.0, 0.0, width * 0.50, 48.0)
                                                    font:[UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium]
                                                   color:[[UIColor whiteColor] colorWithAlphaComponent:enabled ? 0.92 : 0.38]];
    titleLabel.text = title;
    titleLabel.userInteractionEnabled = NO;
    [row addSubview:titleLabel];

    CGFloat valueWidth = width - CGRectGetMaxX(titleLabel.frame) - 66.0;
    UILabel *valueLabel = [self ytmu_sheetLabelWithFrame:CGRectMake(width - valueWidth - 46.0, 0.0, valueWidth, 48.0)
                                                    font:[UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold]
                                                   color:[[UIColor whiteColor] colorWithAlphaComponent:enabled ? 0.50 : 0.25]];
    valueLabel.text = value;
    valueLabel.tag = YTMULyricsSheetValueLabelTag;
    valueLabel.textAlignment = NSTextAlignmentRight;
    valueLabel.userInteractionEnabled = NO;
    valueLabel.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [row addSubview:valueLabel];

    if (accessory != YTMULyricsSheetAccessoryNone) {
        NSString *name = accessory == YTMULyricsSheetAccessoryCycle ? @"chevron.up.chevron.down"
                       : accessory == YTMULyricsSheetAccessoryCheckmark ? @"checkmark" : @"chevron.right";
        CGFloat pointSize = accessory == YTMULyricsSheetAccessoryCheckmark ? 15.0 : 12.0;
        UIImage *mark = nil;
        if (@available(iOS 13.0, *)) {
            mark = [UIImage systemImageNamed:name withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:UIImageSymbolWeightSemibold]];
        }
        UIView *markView = nil;
        if (mark) {
            UIImageView *imageView = [[UIImageView alloc] initWithImage:mark];
            imageView.contentMode = UIViewContentModeCenter;
            imageView.tintColor = accessory == YTMULyricsSheetAccessoryCheckmark
                ? [UIColor colorWithRed:0.96 green:0.26 blue:0.28 alpha:1.0]
                : [[UIColor whiteColor] colorWithAlphaComponent:0.34];
            markView = imageView;
        } else {
            UILabel *label = [self ytmu_sheetLabelWithFrame:CGRectZero font:[UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold]
                                                      color:[[UIColor whiteColor] colorWithAlphaComponent:0.34]];
            label.text = accessory == YTMULyricsSheetAccessoryCheckmark ? @"✓" : (accessory == YTMULyricsSheetAccessoryCycle ? @"⇅" : @"›");
            label.textAlignment = NSTextAlignmentCenter;
            markView = label;
        }
        markView.frame = CGRectMake(width - 38.0, 0.0, 20.0, 48.0);
        markView.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
        markView.userInteractionEnabled = NO;
        [row addSubview:markView];
    }

    UIView *separator = [[UIView alloc] initWithFrame:CGRectMake(58.0, 47.5, width - 58.0, 0.5)];
    separator.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    separator.backgroundColor = [self ytmu_sheetSeparatorColor];
    separator.userInteractionEnabled = NO;
    [row addSubview:separator];
    return row;
}

- (void)ytmu_addSwitchRowAtY:(CGFloat)y
                      symbol:(NSString *)symbol
                       title:(NSString *)title
                          on:(BOOL)on
                         tag:(NSInteger)tag {
    UIButton *row = [self ytmu_addSheetRowAtY:y symbol:symbol title:title value:@"" enabled:YES target:nil action:nil];
    UISwitch *toggle = [[UISwitch alloc] initWithFrame:CGRectZero];
    toggle.on = on;
    toggle.tag = tag;
    toggle.onTintColor = [UIColor colorWithRed:0.92 green:0.16 blue:0.20 alpha:1.0];
    toggle.center = CGPointMake(row.bounds.size.width - 52.0, row.bounds.size.height * 0.5);
    toggle.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [toggle addTarget:self action:@selector(ytmu_sheetSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [row addSubview:toggle];
}

- (void)ytmu_presentLyricsMenu:(UIButton *)sender {
    // The large-layout switch shows wherever a large layout could apply, so
    // it can be turned back on; its style rows only while it is in use.
    BOOL regularCapable = self.wideLayoutAllowed && YTMULyricsPanelSizeIsRegular(self.bounds.size);
    BOOL regular = self.layoutMode != YTMULyricsPanelLayoutModeCompact;
    // The phone puts its player away by itself: no lyrics-only switch.
    BOOL lyricsOnly = regular && self.layoutMode != YTMULyricsPanelLayoutModePhone;
    NSUInteger rows = 6 + (regularCapable ? 1 : 0) + (regular ? 3 : 0) + (lyricsOnly ? 1 : 0) + (self.wideLayoutAllowed ? 1 : 0);
    [self ytmu_prepareSheetWithHeight:52.0 + 48.0 * (CGFloat)rows title:YTMULyricsPageLocalized(@"LYRICS_PANEL_TITLE", @"Lyrics")];
    CGFloat y = 46.0;
    NSString *source = YTMULyricsPageString(@"lyricsPreferredSource", @"auto");
    [self ytmu_addSheetRowAtY:y symbol:@"text.bubble" title:YTMULyricsPageLocalized(@"LYRICS_SOURCE", @"Lyrics source") value:YTMULyricsPageSourceTitle(source) enabled:YES target:self action:@selector(ytmu_presentSourceMenuFromCurrentSheet)];
    y += 48.0;
    [self ytmu_addSheetRowAtY:y symbol:@"textformat.size" title:YTMULyricsPageLocalized(@"LYRICS_TEXT_SIZE", @"Text size") value:[NSString stringWithFormat:@"%.0f", YTMULyricsPageBaseFontSize()] enabled:YES target:self action:@selector(ytmu_presentFontSheetFromMenu)];
    y += 48.0;
    [self ytmu_addSheetRowAtY:y symbol:@"arrow.up.arrow.down" title:YTMULyricsPageLocalized(@"LYRICS_TIMING_OFFSET", @"Timing offset") value:[NSString stringWithFormat:@"%+.1fs", YTMULyricsPageTimingOffsetMs() / 1000.0] enabled:YES target:self action:@selector(ytmu_presentTimingSheetFromMenu)];
    y += 48.0;
    [self ytmu_addSwitchRowAtY:y symbol:@"eye" title:YTMULyricsPageLocalized(@"LYRICS_FOCUS_BLUR", @"Focus blur") on:YTMULyricsPageBoolDefault(@"lyricsFocusBlur", YES) tag:3];
    y += 48.0;
    [self ytmu_addSwitchRowAtY:y symbol:@"textformat.abc" title:YTMULyricsPageLocalized(@"LYRICS_ROMANIZATION", @"Romanization") on:YTMULyricsPageBoolDefault(@"lyricsRomanization", YES) tag:1];
    y += 48.0;
    [self ytmu_addSwitchRowAtY:y symbol:@"clock" title:YTMULyricsPageLocalized(@"LYRICS_TIMECODES", @"Timecodes") on:YTMULyricsPageBoolDefault(@"lyricsShowTimeCodes", NO) tag:2];
    y += 48.0;
    if (regularCapable) {
        [self ytmu_addSwitchRowAtY:y symbol:@"rectangle.split.2x1" title:YTMULyricsPageLocalized(@"LYRICS_WIDE_LAYOUT", @"Large-screen layout") on:YTMULyricsPageBoolDefault(YTMULyricsWideLayoutKey, YES) tag:4];
        y += 48.0;
    }
    if (regular) {
        [self ytmu_addSheetRowAtY:y symbol:@"text.aligncenter" title:YTMULyricsPageLocalized(@"LYRICS_ALIGNMENT", @"Lyrics alignment") value:[self ytmu_alignmentTitle] enabled:YES target:self action:@selector(ytmu_cycleWideAlignment:) accessory:YTMULyricsSheetAccessoryCycle];
        y += 48.0;
        [self ytmu_addSheetRowAtY:y symbol:@"photo" title:YTMULyricsPageLocalized(@"LYRICS_BACKGROUND", @"Background") value:[self ytmu_backgroundTitle] enabled:YES target:self action:@selector(ytmu_cycleWideBackground:) accessory:YTMULyricsSheetAccessoryCycle];
        y += 48.0;
        [self ytmu_addSwitchRowAtY:y symbol:@"playpause" title:YTMULyricsPageLocalized(@"LYRICS_PLAYER_CONTROLS", @"Player controls") on:YTMULyricsPageBoolDefault(YTMULyricsWideControlsKey, YES) tag:5];
        y += 48.0;
    }
    if (lyricsOnly) {
        [self ytmu_addSwitchRowAtY:y symbol:@"arrow.up.left.and.arrow.down.right" title:YTMULyricsPageLocalized(@"LYRICS_IMMERSIVE", @"Lyrics only") on:YTMULyricsPageBoolDefault(YTMULyricsWideImmersiveKey, NO) tag:6];
        y += 48.0;
    }
    if (self.wideLayoutAllowed) {
        [self ytmu_addSwitchRowAtY:y symbol:@"sun.max" title:YTMULyricsPageLocalized(@"LYRICS_KEEP_SCREEN_ON", @"Keep screen on") on:YTMULyricsPageBoolDefault(YTMULyricsKeepScreenOnKey, NO) tag:7];
    }
    // Back from one of its pages: where the menu was left.
    if (self.restoreMenuScroll && [self.sheetContentView isKindOfClass:[UIScrollView class]]) {
        UIScrollView *menu = (UIScrollView *)self.sheetContentView;
        CGFloat maxY = MAX(0.0, menu.contentSize.height - menu.bounds.size.height);
        menu.contentOffset = CGPointMake(0.0, MIN(MAX(0.0, self.menuScrollOffset), maxY));
    }
    self.restoreMenuScroll = NO;
}

- (void)ytmu_presentSourceMenuFromCurrentSheet {
    [self ytmu_rememberMenuScroll];
    [self ytmu_presentSourceMenuFromView:self.menuButton];
}

- (void)ytmu_presentSourceMenuFromView:(UIView *)sourceView {
    self.sheetAnchorView = sourceView;
    NSArray *options = YTMULyricsPageSourceOptions();
    // Height must reflect the actual number of rows we draw. A
    // previous MIN(..., 6.0) cap silently truncated when a new
    // provider (Description) was added — the 7th row got painted
    // into the sheet but the container only sized for 6 rows, so
    // the new row sat on top of (or under) the home indicator.
    CGFloat height = 54.0 + (CGFloat)options.count * 48.0;
    [self ytmu_prepareSheetWithHeight:height title:YTMULyricsPageLocalized(@"LYRICS_SOURCE", @"Lyrics source")];
    NSString *selected = YTMULyricsPageString(@"lyricsPreferredSource", @"auto");
    NSDictionary *availability = [YTMULyricsManager sharedManager].sourceAvailability ?: @{};
    CGFloat y = 46.0;
    for (NSUInteger idx = 0; idx < options.count; idx++) {
        NSDictionary *option = options[idx];
        NSString *key = option[@"key"];
        NSString *status = [key isEqualToString:@"auto"] ? @"" : availability[key];
        BOOL selectedSource = [key isEqualToString:selected];
        BOOL missed = [status isEqualToString:@"miss"];
        BOOL enabled = !missed;
        // The choice is ticked; the value says what each source found.
        NSString *value = @"";
        if ([status isEqualToString:@"hit"]) value = YTMULyricsPageLocalized(@"LYRICS_MATCHED", @"Matched");
        if ([status isEqualToString:@"checking"]) value = YTMULyricsPageLocalized(@"LYRICS_CHECKING", @"Checking");
        if (missed) value = YTMULyricsPageLocalized(@"LYRICS_NO_MATCH", @"No match");
        UIButton *row = [self ytmu_addSheetRowAtY:y
                                           symbol:@"music.note.list"
                                            title:option[@"title"]
                                            value:value
                                          enabled:enabled
                                           target:enabled ? self : nil
                                           action:enabled ? @selector(ytmu_sheetSourceSelected:) : nil
                                        accessory:selectedSource ? YTMULyricsSheetAccessoryCheckmark : YTMULyricsSheetAccessoryNone];
        row.tag = idx;
        row.accessibilityLabel = option[@"title"];
        row.accessibilityValue = selectedSource ? YTMULyricsPageLocalized(@"LYRICS_SELECTED", @"Selected") : value;
        if (selectedSource) row.accessibilityTraits |= UIAccessibilityTraitSelected;
        y += 48.0;
    }
}

- (void)ytmu_presentFontSheet {
    [self ytmu_prepareSheetWithHeight:214.0 title:YTMULyricsPageLocalized(@"LYRICS_TEXT_SIZE", @"Text size")];
    UIView *sheet = self.sheetContentView;
    CGFloat width = sheet.bounds.size.width;

    UILabel *value = [self ytmu_sheetLabelWithFrame:CGRectMake(22.0, 58.0, width - 44.0, 32.0)
                                               font:[UIFont systemFontOfSize:24.0 weight:UIFontWeightSemibold]
                                              color:[UIColor whiteColor]];
    value.textAlignment = NSTextAlignmentCenter;
    value.text = [NSString stringWithFormat:@"%.0f", YTMULyricsPageBaseFontSize()];
    value.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [sheet addSubview:value];
    self.sheetValueLabel = value;

    UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(34.0, 108.0, width - 68.0, 34.0)];
    slider.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    slider.minimumValue = 12.0;
    slider.maximumValue = 38.0;
    slider.value = YTMULyricsPageBaseFontSize();
    slider.minimumTrackTintColor = [UIColor colorWithRed:0.92 green:0.16 blue:0.20 alpha:1.0];
    slider.maximumTrackTintColor = [[UIColor whiteColor] colorWithAlphaComponent:0.22];
    [slider addTarget:self action:@selector(ytmu_fontSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [slider addTarget:self action:@selector(ytmu_fontSliderTouchEnded:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [sheet addSubview:slider];

    UILabel *small = [self ytmu_sheetLabelWithFrame:CGRectMake(34.0, 140.0, 90.0, 22.0)
                                               font:[UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold]
                                              color:[[UIColor whiteColor] colorWithAlphaComponent:0.52]];
    small.text = @"12";
    [sheet addSubview:small];
    UILabel *large = [self ytmu_sheetLabelWithFrame:CGRectMake(width - 124.0, 140.0, 90.0, 22.0)
                                               font:[UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold]
                                              color:[[UIColor whiteColor] colorWithAlphaComponent:0.52]];
    large.textAlignment = NSTextAlignmentRight;
    large.text = @"38";
    large.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [sheet addSubview:large];

    UIButton *done = [self ytmu_sheetDoneButtonAtY:166.0 title:YTMULyricsPageLocalized(@"DONE", @"Done")];
    [sheet addSubview:done];
}

- (void)ytmu_presentTimingSheet {
    [self ytmu_prepareSheetWithHeight:226.0 title:YTMULyricsPageLocalized(@"LYRICS_TIMING_OFFSET", @"Timing offset")];
    UIView *sheet = self.sheetContentView;
    CGFloat width = sheet.bounds.size.width;

    UILabel *value = [self ytmu_sheetLabelWithFrame:CGRectMake(22.0, 58.0, width - 44.0, 32.0)
                                               font:[UIFont systemFontOfSize:24.0 weight:UIFontWeightSemibold]
                                              color:[UIColor whiteColor]];
    value.textAlignment = NSTextAlignmentCenter;
    value.text = [NSString stringWithFormat:@"%+.1fs", YTMULyricsPageTimingOffsetMs() / 1000.0];
    value.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [sheet addSubview:value];
    self.sheetValueLabel = value;

    NSArray<NSString *> *titles = @[@"-0.1s", YTMULyricsPageLocalized(@"LYRICS_RESET", @"Reset"), @"+0.1s"];
    NSArray<NSNumber *> *tags = @[@(-100), @(0), @(100)];
    CGFloat gap = 10.0;
    CGFloat buttonWidth = (width - 44.0 - gap * 2.0) / 3.0;
    for (NSUInteger idx = 0; idx < titles.count; idx++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.frame = CGRectMake(22.0 + (buttonWidth + gap) * idx, 112.0, buttonWidth, 42.0);
        button.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        button.tag = tags[idx].integerValue;
        [button setTitle:titles[idx] forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        button.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.12];
        button.layer.cornerRadius = 14.0;
        button.clipsToBounds = YES;
        [button addTarget:self action:@selector(ytmu_timingButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
        [sheet addSubview:button];
    }

    UIButton *done = [self ytmu_sheetDoneButtonAtY:174.0 title:YTMULyricsPageLocalized(@"DONE", @"Done")];
    [sheet addSubview:done];
}

- (UIButton *)ytmu_sheetDoneButtonAtY:(CGFloat)y title:(NSString *)title {
    UIView *sheet = self.sheetContentView;
    UIButton *done = [UIButton buttonWithType:UIButtonTypeSystem];
    done.frame = CGRectMake(22.0, y, sheet.bounds.size.width - 44.0, 42.0);
    done.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [done setTitle:title forState:UIControlStateNormal];
    done.titleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
    [done setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    done.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.13];
    done.layer.cornerRadius = 14.0;
    done.clipsToBounds = YES;
    [done addTarget:self action:@selector(ytmu_dismissSheet) forControlEvents:UIControlEventTouchUpInside];
    return done;
}

- (void)ytmu_sheetSwitchChanged:(UISwitch *)sender {
    if (sender.tag == 1) {
        YTMULyricsPageSetSetting(@"lyricsRomanization", @(sender.on));
    } else if (sender.tag == 2) {
        YTMULyricsPageSetSetting(@"lyricsShowTimeCodes", @(sender.on));
    } else if (sender.tag == 3) {
        YTMULyricsPageSetSetting(@"lyricsFocusBlur", @(sender.on));
    } else if (sender.tag == 4) {
        YTMULyricsPageSetSetting(YTMULyricsWideLayoutKey, @(sender.on));
    } else if (sender.tag == 5) {
        YTMULyricsPageSetSetting(YTMULyricsWideControlsKey, @(sender.on));
    } else if (sender.tag == 6) {
        YTMULyricsPageSetSetting(YTMULyricsWideImmersiveKey, @(sender.on));
    } else if (sender.tag == 7) {
        YTMULyricsPageSetSetting(YTMULyricsKeepScreenOnKey, @(sender.on));
    }
}

- (void)ytmu_sheetSourceSelected:(UIButton *)sender {
    NSArray *options = YTMULyricsPageSourceOptions();
    if (sender.tag >= (NSInteger)options.count) return;
    NSString *key = options[(NSUInteger)sender.tag][@"key"];
    YTMULyricsPageSetSetting(@"lyricsPreferredSource", key);
    [self ytmu_updateSourceButtons];
    // Opened from the menu: back to it, showing the new source.
    if (self.sheetBackButton) [self ytmu_sheetBack];
    else [self ytmu_dismissSheet];
}

- (void)ytmu_fontSliderChanged:(UISlider *)sender {
    CGFloat next = round(sender.value);
    self.sheetValueLabel.text = [NSString stringWithFormat:@"%.0f", next];
    if (fabs(next - YTMULyricsPageBaseFontSize()) < 0.5) return;
    self.pendingFontSlider = sender;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - self.lastFontCommitTime >= 0.13) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(ytmu_commitFontSlider) object:nil];
        [self ytmu_commitFontSlider];
    } else {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(ytmu_commitFontSlider) object:nil];
        [self performSelector:@selector(ytmu_commitFontSlider) withObject:nil afterDelay:0.13];
    }
}

- (void)ytmu_fontSliderTouchEnded:(UISlider *)sender {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(ytmu_commitFontSlider) object:nil];
    self.pendingFontSlider = sender;
    [self ytmu_commitFontSlider];
}

- (void)ytmu_commitFontSlider {
    UISlider *slider = self.pendingFontSlider;
    if (!slider) return;
    CGFloat next = round(slider.value);
    if (fabs(next - YTMULyricsPageBaseFontSize()) < 0.5) return;
    YTMULyricsPageSetBaseFontSize(next);
    self.lastFontCommitTime = [NSDate timeIntervalSinceReferenceDate];
}

- (void)ytmu_timingButtonTapped:(UIButton *)sender {
    NSInteger next = sender.tag == 0 ? 0 : YTMULyricsPageTimingOffsetMs() + sender.tag;
    YTMULyricsPageSetTimingOffsetMs(next);
    [self ytmu_applyTimingOffsetChange];
    self.sheetValueLabel.text = [NSString stringWithFormat:@"%+.1fs", YTMULyricsPageTimingOffsetMs() / 1000.0];
}

- (void)ytmu_dismissSheet {
    UIView *backdrop = self.sheetBackdropView;
    UIView *sheet = self.sheetContentView;
    BOOL card = self.sheetIsCard;
    self.sheetBackdropView = nil;
    self.sheetContentView = nil;
    self.sheetValueLabel = nil;
    self.sheetHeaderView = nil;
    self.sheetBackButton = nil;
    self.sheetIsCard = NO;
    self.sheetNavigating = NO;
    self.sheetOpensWithBack = NO;
    self.restoreMenuScroll = NO;
    if (!backdrop && !sheet) return;
    if (card) {
        [UIView animateWithDuration:0.16
                              delay:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseIn
                         animations:^{
            backdrop.alpha = 0.0;
            sheet.alpha = 0.0;
            sheet.transform = CGAffineTransformMakeScale(0.97, 0.97);
        } completion:^(__unused BOOL finished) {
            [backdrop removeFromSuperview];
            [sheet removeFromSuperview];
        }];
        return;
    }
    CGRect finalFrame = sheet.frame;
    finalFrame.origin.y = sheet.superview.bounds.size.height;
    [UIView animateWithDuration:0.18
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseIn
                     animations:^{
        backdrop.alpha = 0.0;
        sheet.frame = finalFrame;
    } completion:^(__unused BOOL finished) {
        [backdrop removeFromSuperview];
        [sheet removeFromSuperview];
    }];
}

- (void)ytmu_handleLyricsSettingsDidChange:(NSNotification *)notification {
    NSString *key = notification.userInfo[YTMULyricsSettingChangedKey];
    if ([key isEqualToString:@"lyricsTimingOffsetMs"]) {
        [self ytmu_applyTimingOffsetChange];
        return;
    }
    if ([key isEqualToString:YTMULyricsKeepScreenOnKey]) return;   // the panel controller's
    if ([key isEqualToString:@"lyricsTranslationEnabled"]) [self ytmu_updateToolButtonStates];
    if ([@[YTMULyricsWideLayoutKey, YTMULyricsWideAlignmentKey, YTMULyricsWideBackgroundKey,
           YTMULyricsWideControlsKey, YTMULyricsWideImmersiveKey] containsObject:key ?: @""]) {
        [self ytmu_wideSettingDidChange:key];
        return;
    }
    [self ytmu_renderTabOverlay];
}

- (void)ytmu_applyTimingOffsetChange {
    if (!self.syncedLyricsView.hidden) {
        [self.syncedLyricsView updatePlaybackTimeMs:[[YTMULyricsPlaybackState sharedState] currentPlaybackTimeMs]];
    }
}

- (void)ytmu_layoutSourceButtons {
    CGFloat x = 0.0;
    for (UIButton *button in self.sourceButtons) {
        [button sizeToFit];
        CGFloat width = MAX(64.0, button.bounds.size.width + 22.0);
        button.frame = CGRectMake(x, 2.0, width, 30.0);
        x += width + 8.0;
    }
    self.sourceScrollView.contentSize = CGSizeMake(MAX(x, self.sourceScrollView.bounds.size.width + 1.0), self.sourceScrollView.bounds.size.height);
}

- (void)ytmu_updateSourceButtons {
    NSString *selected = YTMULyricsPageString(@"lyricsPreferredSource", @"auto");
    NSArray *options = YTMULyricsPageSourceOptions();
    for (UIButton *button in self.sourceButtons) {
        NSString *key = button.tag < options.count ? options[button.tag][@"key"] : @"";
        BOOL active = [key isEqualToString:selected];
        UIColor *titleColor = active ? [UIColor whiteColor] : [[UIColor whiteColor] colorWithAlphaComponent:0.66];
        UIColor *background = active ? [[UIColor whiteColor] colorWithAlphaComponent:0.22] : [[UIColor whiteColor] colorWithAlphaComponent:0.10];
        [button setTitleColor:titleColor forState:UIControlStateNormal];
        button.backgroundColor = background;
    }
}

- (void)ytmu_scrollSourceButtonIntoView:(UIButton *)button animated:(BOOL)animated {
    if (!button || !self.sourceScrollView) return;
    [self.sourceScrollView scrollRectToVisible:CGRectInset(button.frame, -18.0, 0.0) animated:animated];
}

- (void)ytmu_selectLyricsSource:(UIButton *)sender {
    NSArray *options = YTMULyricsPageSourceOptions();
    if (sender.tag >= options.count) return;
    NSString *key = options[sender.tag][@"key"];
    YTMULyricsPageSetSetting(@"lyricsPreferredSource", key);
    [self ytmu_updateSourceButtons];
    [self ytmu_scrollSourceButtonIntoView:sender animated:YES];
    YTMULyricsLog(@"lyrics tab source selected=%@", YTMULyricsPageSourceTitle(key));
}

- (void)ytmu_cycleLyricsSource:(UISwipeGestureRecognizer *)gesture {
    NSArray *options = YTMULyricsPageSourceOptions();
    if (!options.count) return;
    NSString *selected = YTMULyricsPageString(@"lyricsPreferredSource", @"auto");
    NSInteger index = (NSInteger)YTMULyricsPageSourceIndex(selected);
    if (gesture.direction == UISwipeGestureRecognizerDirectionLeft) {
        index = (index + 1) % (NSInteger)options.count;
    } else if (gesture.direction == UISwipeGestureRecognizerDirectionRight) {
        index = (index - 1 + (NSInteger)options.count) % (NSInteger)options.count;
    }
    NSString *key = options[(NSUInteger)index][@"key"];
    YTMULyricsPageSetSetting(@"lyricsPreferredSource", key);
    [self ytmu_updateSourceButtons];
    [self ytmu_layoutSourceButtons];
    if ((NSUInteger)index < self.sourceButtons.count) {
        [self ytmu_scrollSourceButtonIntoView:self.sourceButtons[(NSUInteger)index] animated:YES];
    }
    YTMULyricsLog(@"lyrics tab source swiped=%@", YTMULyricsPageSourceTitle(key));
}

#pragma mark - Large-screen layout

- (YTMULyricsPanelLayoutMode)ytmu_resolvedLayoutMode {
    if (!self.wideLayoutAllowed) return YTMULyricsPanelLayoutModeCompact;
    return YTMULyricsPanelLayoutModeForSize(self.bounds.size, YTMULyricsPageBoolDefault(YTMULyricsWideLayoutKey, YES));
}

// The lyrics-only setting. The phone in portrait has none: it puts its
// player away by itself (playerHidden).
- (BOOL)ytmu_isImmersive {
    return self.layoutMode != YTMULyricsPanelLayoutModeCompact && self.layoutMode != YTMULyricsPanelLayoutModePhone &&
           YTMULyricsPageBoolDefault(YTMULyricsWideImmersiveKey, NO);
}

- (BOOL)ytmu_showsControls {
    return self.layoutMode != YTMULyricsPanelLayoutModeCompact && ![self ytmu_isImmersive] && YTMULyricsPageBoolDefault(YTMULyricsWideControlsKey, YES);
}

- (NSString *)ytmu_backgroundStyle {
    NSString *style = YTMULyricsPageString(YTMULyricsWideBackgroundKey, @"artwork");
    if ([style isEqualToString:@"animated"] || [style isEqualToString:@"solid"]) return style;
    return @"artwork";
}

- (NSTextAlignment)ytmu_lyricsAlignmentSetting {
    return [YTMULyricsPageString(YTMULyricsWideAlignmentKey, @"left") isEqualToString:@"center"] ? NSTextAlignmentCenter : NSTextAlignmentLeft;
}

- (NSTextAlignment)ytmu_lyricsAlignment {
    if (self.layoutMode == YTMULyricsPanelLayoutModeCompact) return NSTextAlignmentNatural;
    return [YTMULyricsPageString(YTMULyricsWideAlignmentKey, @"left") isEqualToString:@"center"] ? NSTextAlignmentCenter : NSTextAlignmentLeft;
}

- (YTPlayerViewController *)ytmu_player {
    return self.syncedLyricsView.playerViewController ?: self.playerViewController ?: [YTMULyricsPlaybackState sharedState].playerViewController;
}

- (void)setNowPlayingViewController:(id)nowPlayingViewController {
    _nowPlayingViewController = nowPlayingViewController;
    self.controlsView.transportTarget = nowPlayingViewController;
    self.queueView.nowPlayingViewController = nowPlayingViewController;
}

// Visibility and styling that depend on the layout mode and the wide
// settings; frames are set by -ytmu_layoutRegular / -ytmu_layoutCompact.
- (void)ytmu_applyLayoutStyle {
    BOOL regular = self.layoutMode != YTMULyricsPanelLayoutModeCompact;
    BOOL phone = self.layoutMode == YTMULyricsPanelLayoutModePhone;
    BOOL anyPhone = YTMULyricsPanelLayoutModeIsPhone(self.layoutMode);
    BOOL immersive = [self ytmu_isImmersive];
    NSString *backgroundStyle = [self ytmu_backgroundStyle];
    BOOL backdrop = regular && ![backgroundStyle isEqualToString:@"solid"];
    BOOL blobs = regular && [backgroundStyle isEqualToString:@"animated"];
    NSTextAlignment alignment = [self ytmu_lyricsAlignment];

    self.backgroundImageView.hidden = !backdrop;
    for (UIImageView *blob in self.backdropBlobViews) blob.superview.hidden = !blobs;
    // Plain keeps the dim's gentle darkening toward the bottom.
    self.backgroundDimView.hidden = !regular;
    self.artworkShadowView.hidden = !regular || immersive || phone;
    self.headerSeparatorView.hidden = regular;
    // A phone has volume buttons, and its AirPlay sits among the tools.
    self.controlsView.showsVolume = !anyPhone;
    self.controlsView.showsRoute = !anyPhone;
    self.controlsView.hidden = ![self ytmu_showsControls];
    for (UIButton *button in @[self.sourceChipButton, self.textSizeChipButton, self.translateButton]) {
        button.hidden = !regular;
    }
    self.immersiveButton.hidden = !regular || phone;
    self.routeButtonView.hidden = !anyPhone;
    // The phone's bottom row has bigger buttons.
    CGFloat symbolSize = phone ? 16.0 : 14.0;
    for (UIButton *button in @[self.sourceChipButton, self.textSizeChipButton, self.translateButton, self.queueButton]) {
        button.layer.cornerRadius = phone ? 10.0 : 8.0;
        if (@available(iOS 13.0, *)) {
            [button setPreferredSymbolConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:symbolSize weight:UIImageSymbolWeightSemibold]
                                    forImageInState:UIControlStateNormal];
        }
    }
    self.routeButtonView.layer.cornerRadius = phone ? 10.0 : 8.0;
    if (!phone) {
        [self.playerHideTimer invalidate];
        self.playerHideTimer = nil;
        self.playerHidden = NO;
    }
    self.queueView.hidden = !regular || !self.showingQueue;
    self.grabberButton.hidden = !regular;
    self.dismissPan.enabled = regular;
    self.queueView.nowPlayingViewController = self.nowPlayingViewController;
    self.queueView.playerViewController = [self ytmu_player];
    if (!regular && self.showingQueue) [self ytmu_setShowingQueue:NO animated:NO];
    [self ytmu_updateQueueAvailability];
    self.controlsView.transportTarget = self.nowPlayingViewController;
    self.controlsView.playerViewController = [self ytmu_player];
    [self ytmu_applyBackdropColor];
    [self ytmu_applyBackdropDim];

    // The cover toggles lyrics-only; the phone's small one brings its
    // player back, which VoiceOver never puts away.
    BOOL coverIsButton = regular && !phone;
    self.artworkImageView.isAccessibilityElement = coverIsButton;
    self.artworkImageView.accessibilityTraits = coverIsButton ? UIAccessibilityTraitButton | UIAccessibilityTraitImage : UIAccessibilityTraitNone;
    self.artworkImageView.accessibilityLabel = coverIsButton ? YTMULyricsPageLocalized(@"LYRICS_IMMERSIVE", @"Lyrics only") : nil;

    self.syncedLyricsView.fontScale = YTMULyricsPanelFontScale(self.layoutMode, immersive);
    self.syncedLyricsView.lineAlignment = alignment;
    self.syncedLyricsView.followAnchor = YTMULyricsPanelFollowAnchor(self.layoutMode, immersive);
    self.syncedLyricsView.fadesEdges = regular;
    // Apple Music sets every line bold and lets brightness and blur mark
    // the current one.
    self.syncedLyricsView.boldLines = regular;
    self.attributionLabel.textAlignment = alignment == NSTextAlignmentCenter ? NSTextAlignmentCenter : NSTextAlignmentNatural;

    if (regular) {
        // The ⋯ button joins the title row as a small round button.
        UIImage *menuImage = nil;
        if (@available(iOS 13.0, *)) menuImage = [UIImage systemImageNamed:@"ellipsis" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13.0 weight:UIImageSymbolWeightBold]];
        if (menuImage) [self.menuButton setImage:menuImage forState:UIControlStateNormal];
        self.menuButton.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.16];
        self.menuButton.layer.cornerRadius = 15.0;
        self.nowPlayingTitleLabel.adjustsFontSizeToFitWidth = NO;
        self.nowPlayingArtistLabel.adjustsFontSizeToFitWidth = NO;
        self.nowPlayingTitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        self.nowPlayingArtistLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        self.nowPlayingArtistLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.6];
        self.attributionLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.42];
    } else {
        // Back to the phone look.
        UIImage *menuImage = nil;
        if (@available(iOS 13.0, *)) menuImage = [UIImage systemImageNamed:@"ellipsis"];
        if (menuImage) [self.menuButton setImage:menuImage forState:UIControlStateNormal];
        self.menuButton.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.12];
        self.menuButton.layer.cornerRadius = 17.0;
        self.artworkImageView.layer.cornerRadius = 8.0;
        self.nowPlayingTitleLabel.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightBold];
        self.nowPlayingArtistLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        self.nowPlayingTitleLabel.textAlignment = NSTextAlignmentNatural;
        self.nowPlayingArtistLabel.textAlignment = NSTextAlignmentNatural;
        self.nowPlayingTitleLabel.adjustsFontSizeToFitWidth = YES;
        self.nowPlayingArtistLabel.adjustsFontSizeToFitWidth = YES;
        self.nowPlayingArtistLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.66];
        self.attributionLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.58];
        self.backgroundImageView.image = nil;
        for (UIImageView *blob in self.backdropBlobViews) blob.image = nil;
        self.highResArtwork = nil;
        self.highResArtworkURL = nil;
    }
    [self ytmu_updateBackdropAnimation];
    [self ytmu_updateNowPlayingTimer];
    [self ytmu_updateNowPlayingHeader];
    [self ytmu_updateChipTitles];
    [self ytmu_updateToolButtonStates];
    if (phone) [self ytmu_schedulePlayerHide];
}

- (void)ytmu_layoutRegular {
    UIEdgeInsets safe = UIEdgeInsetsZero;
    if (@available(iOS 11.0, *)) safe = self.safeAreaInsets;
    BOOL immersive = [self ytmu_isImmersive];
    BOOL phone = self.layoutMode == YTMULyricsPanelLayoutModePhone;
    YTMULyricsWideLayoutSpec *spec = [YTMULyricsWideLayoutSpec specForBounds:self.bounds.size
                                                                  safeInsets:safe
                                                                        mode:self.layoutMode
                                                                   immersive:phone ? self.playerHidden : immersive
                                                               showsControls:[self ytmu_showsControls]
                                                             controlsHeight:self.controlsView.preferredHeight
                                                              centeredLyrics:[self ytmu_lyricsAlignment] == NSTextAlignmentCenter];
    self.currentSpec = spec;

    // Oversized so the slow drift of the animated backdrop never shows an edge.
    self.backgroundImageView.frame = CGRectInset(self.bounds, -48.0, -48.0);
    self.backgroundDimView.frame = self.bounds;
    // Patches about as big as the screen, around three points of it; the
    // animation moves them relative to these spots.
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    CGFloat blobSide = MAX(W, H) * 0.95;
    const CGPoint blobCenters[] = {{0.22, 0.28}, {0.80, 0.70}, {0.55, 0.05}};
    for (NSUInteger idx = 0; idx < self.backdropBlobViews.count; idx++) {
        UIImageView *blob = self.backdropBlobViews[idx];
        UIView *holder = blob.superview;
        CGPoint unit = blobCenters[idx % 3];
        holder.bounds = CGRectMake(0.0, 0.0, blobSide, blobSide);
        holder.center = CGPointMake(W * unit.x, H * unit.y);
        blob.bounds = holder.bounds;
        blob.center = CGPointMake(blobSide / 2.0, blobSide / 2.0);
    }

    CGFloat side = spec.artworkFrame.size.width;
    CGFloat radius = (immersive || side < 80.0) ? 7.0 : MAX(10.0, round(side * 0.028));
    self.artworkImageView.frame = spec.artworkFrame;
    self.artworkImageView.layer.cornerRadius = radius;
    self.artworkShadowView.frame = spec.artworkFrame;
    self.artworkShadowView.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0.0, 0.0, side, spec.artworkFrame.size.height) cornerRadius:radius].CGPath;

    UIFont *titleFont = [UIFont systemFontOfSize:spec.titleFontSize weight:UIFontWeightSemibold];
    UIFont *artistFont = [UIFont systemFontOfSize:spec.artistFontSize weight:UIFontWeightRegular];
    if (![self.nowPlayingTitleLabel.font isEqual:titleFont]) self.nowPlayingTitleLabel.font = titleFont;
    if (![self.nowPlayingArtistLabel.font isEqual:artistFont]) self.nowPlayingArtistLabel.font = artistFont;
    self.nowPlayingTitleLabel.textAlignment = spec.titleAlignment;
    self.nowPlayingArtistLabel.textAlignment = spec.titleAlignment;
    self.nowPlayingTitleLabel.frame = spec.titleFrame;
    self.nowPlayingArtistLabel.frame = spec.artistFrame;

    self.menuButton.frame = spec.menuButtonFrame;
    if (immersive) {
        // The spec gives the widest the header may be; with nothing else on
        // the row the ⋯ sits right after the text instead of floating.
        CGRect titleFrame = spec.titleFrame;
        CGFloat textW = MAX([self.nowPlayingTitleLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, titleFrame.size.height)].width,
                            [self.nowPlayingArtistLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, spec.artistFrame.size.height)].width);
        textW = MIN(ceil(textW), titleFrame.size.width);
        CGRect menu = spec.menuButtonFrame;
        menu.origin.x = MIN(menu.origin.x, CGRectGetMinX(titleFrame) + textW + 10.0);
        self.menuButton.frame = menu;
    }
    self.headerSeparatorView.frame = CGRectZero;
    self.sourceScrollView.frame = CGRectZero;
    self.controlsView.frame = spec.controlsFrame;
    NSArray<UIButton *> *tools = @[self.sourceChipButton, self.textSizeChipButton, self.translateButton, self.queueButton];
    for (NSUInteger idx = 0; idx < tools.count && idx < spec.toolButtonFrames.count; idx++) {
        tools[idx].frame = spec.toolButtonFrames[idx].CGRectValue;
    }
    self.routeButtonView.frame = spec.routeButtonFrame;
    if (!CGRectIsEmpty(spec.toolRowFrame)) {
        // The phone's row: the buttons it shows, spread edge to edge.
        NSMutableArray<UIView *> *shown = [NSMutableArray arrayWithObjects:self.sourceChipButton, self.textSizeChipButton, self.translateButton, nil];
        if (self.routeButtonView) [shown addObject:self.routeButtonView];
        if (!self.queueButton.hidden) [shown addObject:self.queueButton];
        NSArray<NSValue *> *frames = YTMULyricsSpreadFrames(spec.toolRowFrame, shown.count, spec.toolButtonSide);
        for (NSUInteger idx = 0; idx < shown.count; idx++) shown[idx].frame = frames[idx].CGRectValue;
    }
    [self ytmu_applyPlayerVisibility];
    // The queue takes the lyrics' place, no wider than a comfortable list.
    CGRect queueFrame = spec.lyricsFrame;
    CGFloat queueW = MIN(queueFrame.size.width, 620.0);
    if ([self ytmu_lyricsAlignment] == NSTextAlignmentCenter) queueFrame.origin.x += floor((queueFrame.size.width - queueW) / 2.0);
    queueFrame.size.width = queueW;
    queueFrame.origin.y += 6.0;
    queueFrame.size.height = MAX(0.0, CGRectGetMaxY(spec.attributionFrame) - queueFrame.origin.y);
    self.queueView.frame = queueFrame;
    self.queueView.headerAlignment = NSTextAlignmentNatural;
    self.immersiveButton.frame = spec.immersiveButtonFrame;
    self.grabberButton.frame = spec.grabberFrame;
    UIView *pill = [self.grabberButton viewWithTag:902];
    pill.center = CGPointMake(spec.grabberFrame.size.width / 2.0, 8.0);
    self.lyricsTextView.frame = spec.lyricsFrame;
    self.syncedLyricsView.frame = spec.lyricsFrame;
    self.attributionLabel.frame = spec.attributionFrame;
}

// Square, Apple Music-style buttons for the lyrics tools.
- (UIButton *)ytmu_toolButtonWithSymbol:(NSString *)symbol action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImage *image = nil;
    if (@available(iOS 13.0, *)) {
        image = [UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14.0 weight:UIImageSymbolWeightSemibold]];
    }
    if (image) [button setImage:image forState:UIControlStateNormal];
    button.tintColor = [UIColor whiteColor];
    button.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.14];
    button.layer.cornerRadius = 8.0;
    if (@available(iOS 13.0, *)) button.layer.cornerCurve = kCACornerCurveContinuous;
    button.clipsToBounds = YES;
    button.hidden = YES;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    YTMULyricsEnablePointerEffect(button);
    [self addSubview:button];
    return button;
}

- (void)ytmu_setToolButton:(UIButton *)button active:(BOOL)active {
    button.selected = NO;
    button.backgroundColor = active ? [[UIColor whiteColor] colorWithAlphaComponent:0.9] : [[UIColor whiteColor] colorWithAlphaComponent:0.14];
    button.tintColor = active ? [UIColor colorWithWhite:0.08 alpha:0.92] : [UIColor whiteColor];
    if (active) {
        button.accessibilityTraits |= UIAccessibilityTraitSelected;
    } else {
        button.accessibilityTraits &= ~UIAccessibilityTraitSelected;
    }
}

- (void)ytmu_updateToolButtonStates {
    [self ytmu_setToolButton:self.translateButton active:YTMULyricsPageBoolDefault(@"lyricsTranslationEnabled", NO)];
    [self ytmu_setToolButton:self.queueButton active:self.showingQueue];
    BOOL immersive = YTMULyricsPageBoolDefault(YTMULyricsWideImmersiveKey, NO);
    [self ytmu_setToolButton:self.immersiveButton active:immersive];
    UIImage *image = nil;
    if (@available(iOS 13.0, *)) {
        image = [UIImage systemImageNamed:immersive ? @"arrow.down.right.and.arrow.up.left" : @"arrow.up.left.and.arrow.down.right"
                        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14.0 weight:UIImageSymbolWeightSemibold]];
    }
    if (image) [self.immersiveButton setImage:image forState:UIControlStateNormal];
}

- (void)ytmu_updateChipTitles {
    NSString *source = YTMULyricsPageSourceTitle(YTMULyricsPageString(@"lyricsPreferredSource", @"auto"));
    NSString *size = [NSString stringWithFormat:@"%.0f", YTMULyricsPageBaseFontSize()];
    self.sourceChipButton.accessibilityLabel = YTMULyricsPageLocalized(@"LYRICS_SOURCE", @"Lyrics source");
    self.sourceChipButton.accessibilityValue = source;
    self.textSizeChipButton.accessibilityLabel = YTMULyricsPageLocalized(@"LYRICS_TEXT_SIZE", @"Text size");
    self.textSizeChipButton.accessibilityValue = size;
}

- (void)ytmu_sourceChipTapped:(UIButton *)chip {
    [self ytmu_presentSourceMenuFromView:chip];
}

- (void)ytmu_textSizeChipTapped:(UIButton *)chip {
    self.sheetAnchorView = chip;
    [self ytmu_presentFontSheet];
}

- (void)ytmu_toggleTranslation {
    YTMULyricsPageSetSetting(@"lyricsTranslationEnabled", @(!YTMULyricsPageBoolDefault(@"lyricsTranslationEnabled", NO)));
    [self ytmu_updateToolButtonStates];
}

#pragma mark - Up next

// The queue button only shows when there is a queue to show.
- (void)ytmu_updateQueueAvailability {
    BOOL regular = self.layoutMode != YTMULyricsPanelLayoutModeCompact;
    BOOL available = regular && [self.queueView updateAvailability];
    // The phone's row spreads the buttons it shows.
    if (self.queueButton.hidden == available && self.layoutMode == YTMULyricsPanelLayoutModePhone) [self setNeedsLayout];
    self.queueButton.hidden = !available;
    if (!available && self.showingQueue) [self ytmu_setShowingQueue:NO animated:self.window != nil];
}

- (void)ytmu_toggleQueue {
    if (self.layoutMode == YTMULyricsPanelLayoutModeCompact) return;
    if (!self.showingQueue && ![self.queueView updateAvailability]) {
        self.queueButton.hidden = YES;
        return;
    }
    [self ytmu_setShowingQueue:!self.showingQueue animated:self.window != nil];
}

- (void)ytmu_setShowingQueue:(BOOL)showing animated:(BOOL)animated {
    if (showing == self.showingQueue) return;
    self.showingQueue = showing;
    if (showing) {
        if (self.sheetContentView) [self ytmu_dismissSheet];
        self.queueView.hidden = NO;
        [self.queueView layoutIfNeeded];
        [self.queueView refresh];
        [self.queueView scrollToNowPlayingAnimated:NO];
    }
    NSArray<UIView *> *lyricsViews = @[self.syncedLyricsView, self.lyricsTextView, self.attributionLabel];
    for (UIView *view in lyricsViews) view.userInteractionEnabled = !showing;
    self.queueView.userInteractionEnabled = showing;
    void (^changes)(void) = ^{
        for (UIView *view in lyricsViews) view.alpha = showing ? 0.0 : 1.0;
        self.queueView.alpha = showing ? 1.0 : 0.0;
    };
    void (^done)(BOOL) = ^(__unused BOOL finished) {
        if (!self.showingQueue) self.queueView.hidden = YES;
    };
    if (animated) {
        [UIView animateWithDuration:0.28 delay:0.0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:changes completion:done];
    } else {
        changes();
        done(YES);
    }
    [self ytmu_updateToolButtonStates];
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, showing ? (id)self.queueView : (id)self.syncedLyricsView);
    YTMULyricsLog(@"panel queue %@", showing ? @"shown" : @"hidden");
}

#pragma mark - Closing

- (void)ytmu_closePanel {
    if (self.sheetContentView) [self ytmu_dismissSheet];
    if (self.closeHandler) self.closeHandler();
}

- (void)ytmu_grabberTapped {
    if (self.grabberTapHandler) self.grabberTapHandler();
}

// Where a pull-down may start: not on what scrolls (lyrics, queue, menus)
// or drags (the bars), nor on a button other than the grabber.
- (BOOL)ytmu_dismissPanMayStartOnView:(UIView *)view {
    if (!view) return NO;
    NSMutableArray<UIView *> *excluded = [NSMutableArray arrayWithObjects:self.syncedLyricsView, self.lyricsTextView, self.controlsView, self.queueView, nil];
    if (self.routeButtonView) [excluded addObject:self.routeButtonView];
    if (self.sheetContentView) [excluded addObject:self.sheetContentView];
    if (self.sheetBackdropView) [excluded addObject:self.sheetBackdropView];
    for (UIView *other in excluded) {
        if ([view isDescendantOfView:other]) return NO;
    }
    if ([view isKindOfClass:[UIControl class]]) return view == self.grabberButton;
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer == self.touchWatcher) return self.layoutMode == YTMULyricsPanelLayoutModePhone;
    if (gestureRecognizer == self.playerTap) return self.layoutMode == YTMULyricsPanelLayoutModePhone && self.playerHidden;
    if (gestureRecognizer != self.dismissPan) return YES;
    return [self ytmu_dismissPanMayStartOnView:touch.view];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    // Watching for touches and the tap that brings the player back never
    // take a touch from anything else (a tap on a line still seeks to it).
    return gestureRecognizer == self.touchWatcher || gestureRecognizer == self.playerTap;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer != self.dismissPan) return YES;
    if (self.layoutMode == YTMULyricsPanelLayoutModeCompact || self.sheetContentView) return NO;
    // Downward and more down than sideways.
    CGPoint velocity = [self.dismissPan velocityInView:self];
    return velocity.y > 0.0 && fabs(velocity.y) > fabs(velocity.x);
}

#pragma mark - Backdrop

// A pale cover gives a pale backdrop that white lyrics cannot be read on:
// dim more the brighter it is. Plain is already dark; it only deepens a
// little toward the bottom.
- (void)ytmu_applyBackdropDim {
    CAGradientLayer *gradient = (CAGradientLayer *)self.backgroundDimView.layer;
    if (![gradient isKindOfClass:[CAGradientLayer class]]) return;
    if ([[self ytmu_backgroundStyle] isEqualToString:@"solid"]) {
        gradient.colors = @[(id)[[UIColor blackColor] colorWithAlphaComponent:0.0].CGColor,
                            (id)[[UIColor blackColor] colorWithAlphaComponent:0.10].CGColor,
                            (id)[[UIColor blackColor] colorWithAlphaComponent:0.34].CGColor];
        return;
    }
    CGFloat extra = MAX(0.0, self.backdropLuminance - 0.25) * 0.55;
    gradient.colors = @[(id)[[UIColor blackColor] colorWithAlphaComponent:MIN(0.80, 0.28 + extra)].CGColor,
                        (id)[[UIColor blackColor] colorWithAlphaComponent:MIN(0.84, 0.38 + extra)].CGColor,
                        (id)[[UIColor blackColor] colorWithAlphaComponent:MIN(0.88, 0.52 + extra)].CGColor];
}

// Behind everything: the Plain colour, a dark blue-black under a cover
// backdrop (seen only at its edges), the phone panel's own colour.
- (void)ytmu_applyBackdropColor {
    if (self.layoutMode == YTMULyricsPanelLayoutModeCompact) {
        self.backgroundColor = [UIColor colorWithRed:0.035 green:0.095 blue:0.135 alpha:0.99];
    } else if ([[self ytmu_backgroundStyle] isEqualToString:@"solid"] && self.plainBackdropColor) {
        self.backgroundColor = self.plainBackdropColor;
    } else {
        self.backgroundColor = [UIColor colorWithRed:0.030 green:0.040 blue:0.060 alpha:1.0];
    }
}

- (void)ytmu_artworkTapped:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    if (self.layoutMode == YTMULyricsPanelLayoutModePhone) {
        [self ytmu_setPlayerHidden:!self.playerHidden animated:YES];
        return;
    }
    [self ytmu_toggleImmersive];
}

- (void)ytmu_toggleImmersive {
    if (self.layoutMode == YTMULyricsPanelLayoutModeCompact || self.layoutMode == YTMULyricsPanelLayoutModePhone) return;
    YTMULyricsPageSetSetting(YTMULyricsWideImmersiveKey, @(!YTMULyricsPageBoolDefault(YTMULyricsWideImmersiveKey, NO)));
}

- (void)ytmu_wideSettingDidChange:(NSString *)key {
    if ([key isEqualToString:YTMULyricsWideLayoutKey]) {
        [self setNeedsLayout];
        [self layoutIfNeeded];
        return;
    }
    if (self.layoutMode == YTMULyricsPanelLayoutModeCompact) return;
    BOOL animate = self.window != nil && ([key isEqualToString:YTMULyricsWideImmersiveKey] || [key isEqualToString:YTMULyricsWideControlsKey]);
    if (animate) {
        NSArray<UIView *> *animated = @[self.controlsView, self.artworkShadowView];
        NSMutableArray<UIView *> *appearing = [NSMutableArray array];
        NSMutableArray<NSNumber *> *wasHidden = [NSMutableArray array];
        for (UIView *view in animated) [wasHidden addObject:@(view.hidden)];
        [self ytmu_applyLayoutStyle];
        for (NSUInteger idx = 0; idx < animated.count; idx++) {
            if (wasHidden[idx].boolValue && !animated[idx].hidden) {
                animated[idx].alpha = 0.0;
                [appearing addObject:animated[idx]];
            }
        }
        [UIView animateWithDuration:0.45
                              delay:0.0
             usingSpringWithDamping:0.9
              initialSpringVelocity:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            // Before the layout, which puts a phone's away player back out
            // of sight.
            for (UIView *view in appearing) view.alpha = 1.0;
            [self ytmu_layoutRegular];
            [self.syncedLyricsView layoutIfNeeded];
        } completion:nil];
    } else {
        [self ytmu_applyLayoutStyle];
        [self setNeedsLayout];
        [self layoutIfNeeded];
    }
    self.lastRenderSignature = nil;
    [self ytmu_renderTabOverlay];
}

- (NSString *)ytmu_alignmentTitle {
    return [self ytmu_lyricsAlignmentSetting] == NSTextAlignmentCenter
        ? YTMULyricsPageLocalized(@"LYRICS_ALIGN_CENTER", @"Centered")
        : YTMULyricsPageLocalized(@"LYRICS_ALIGN_LEFT", @"Left");
}

- (NSString *)ytmu_backgroundTitle {
    NSString *style = [self ytmu_backgroundStyle];
    if ([style isEqualToString:@"animated"]) return YTMULyricsPageLocalized(@"LYRICS_BG_ANIMATED", @"Animated");
    if ([style isEqualToString:@"solid"]) return YTMULyricsPageLocalized(@"LYRICS_BG_SOLID", @"Plain");
    return YTMULyricsPageLocalized(@"LYRICS_BG_ARTWORK", @"Album art");
}

- (void)ytmu_setSheetRow:(UIView *)row value:(NSString *)value {
    UILabel *label = (UILabel *)[row viewWithTag:YTMULyricsSheetValueLabelTag];
    if ([label isKindOfClass:[UILabel class]]) label.text = value;
}

- (void)ytmu_cycleWideAlignment:(UIButton *)row {
    BOOL centered = [self ytmu_lyricsAlignmentSetting] == NSTextAlignmentCenter;
    YTMULyricsPageSetSetting(YTMULyricsWideAlignmentKey, centered ? @"left" : @"center");
    [self ytmu_setSheetRow:row value:[self ytmu_alignmentTitle]];
}

- (void)ytmu_cycleWideBackground:(UIButton *)row {
    NSString *style = [self ytmu_backgroundStyle];
    NSString *next = [style isEqualToString:@"artwork"] ? @"animated" : ([style isEqualToString:@"animated"] ? @"solid" : @"artwork");
    YTMULyricsPageSetSetting(YTMULyricsWideBackgroundKey, next);
    [self ytmu_setSheetRow:row value:[self ytmu_backgroundTitle]];
}

static NSString *const YTMULyricsBlobSpinKey = @"ytmu.blobSpin";
static NSString *const YTMULyricsBlobOrbitKey = @"ytmu.blobOrbit";
static NSString *const YTMULyricsBlobBreathKey = @"ytmu.blobBreath";

- (void)ytmu_updateBackdropAnimation {
    CALayer *layer = self.backgroundImageView.layer;
    BOOL wanted = self.window != nil && !self.backgroundImageView.hidden &&
                  [[self ytmu_backgroundStyle] isEqualToString:@"animated"] &&
                  !UIAccessibilityIsReduceMotionEnabled();
    if (!wanted) {
        [layer removeAnimationForKey:YTMULyricsBackdropDriftKey];
        [self ytmu_stopBlobAnimations];
        return;
    }
    if (![layer animationForKey:YTMULyricsBackdropDriftKey]) {
        CABasicAnimation *scale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        scale.fromValue = @1.06;
        scale.toValue = @1.30;
        CABasicAnimation *rotation = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
        rotation.fromValue = @(-0.09);
        rotation.toValue = @0.09;
        CAAnimationGroup *group = [CAAnimationGroup animation];
        group.animations = @[scale, rotation];
        group.duration = 16.0;
        group.autoreverses = YES;
        group.repeatCount = HUGE_VALF;
        group.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        group.removedOnCompletion = NO;
        group.fillMode = kCAFillModeBoth;
        [layer addAnimation:group forKey:YTMULyricsBackdropDriftKey];
    }
    // Each patch turns, circles its spot and breathes, each at its own
    // pace and the middle one the other way round, so the colours keep
    // flowing into each other and never line up the same way twice.
    CGSize size = self.bounds.size;
    for (NSUInteger idx = 0; idx < self.backdropBlobViews.count; idx++) {
        CALayer *blob = self.backdropBlobViews[idx].layer;
        CALayer *holder = self.backdropBlobViews[idx].superview.layer;
        if ([blob animationForKey:YTMULyricsBlobSpinKey]) continue;
        double direction = (idx % 2 == 0) ? 1.0 : -1.0;
        CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
        spin.fromValue = @0.0;
        spin.toValue = @(direction * 2.0 * M_PI);
        spin.duration = 26.0 + 9.0 * idx;
        spin.repeatCount = HUGE_VALF;
        spin.removedOnCompletion = NO;
        [blob addAnimation:spin forKey:YTMULyricsBlobSpinKey];

        CAKeyframeAnimation *orbit = [CAKeyframeAnimation animationWithKeyPath:@"position"];
        CGFloat rx = MAX(80.0, size.width * 0.20), ry = MAX(60.0, size.height * 0.16);
        UIBezierPath *path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(-rx, -ry, 2.0 * rx, 2.0 * ry)];
        if (direction < 0) path = [path bezierPathByReversingPath];
        orbit.path = path.CGPath;
        orbit.additive = YES;   // around wherever layout put the patch
        orbit.calculationMode = kCAAnimationPaced;
        orbit.duration = 19.0 + 7.0 * idx;
        orbit.repeatCount = HUGE_VALF;
        orbit.removedOnCompletion = NO;
        [holder addAnimation:orbit forKey:YTMULyricsBlobOrbitKey];

        CABasicAnimation *breath = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        breath.fromValue = @0.85;
        breath.toValue = @1.18;
        breath.duration = 7.0 + 2.5 * idx;
        breath.autoreverses = YES;
        breath.repeatCount = HUGE_VALF;
        breath.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        breath.removedOnCompletion = NO;
        [holder addAnimation:breath forKey:YTMULyricsBlobBreathKey];
    }
}

- (void)ytmu_stopBlobAnimations {
    for (UIImageView *blob in self.backdropBlobViews) {
        [blob.layer removeAnimationForKey:YTMULyricsBlobSpinKey];
        [blob.superview.layer removeAnimationForKey:YTMULyricsBlobOrbitKey];
        [blob.superview.layer removeAnimationForKey:YTMULyricsBlobBreathKey];
    }
}

// In the large layout the title and cover are prominent, and YouTube Music
// updates the lock-screen info a moment after a song change: poll it once
// a second while on screen instead of trusting one notification.
- (void)ytmu_updateNowPlayingTimer {
    BOOL wanted = self.window != nil && self.layoutMode != YTMULyricsPanelLayoutModeCompact;
    if (wanted && !self.nowPlayingTimer) {
        self.nowPlayingTimer = [NSTimer timerWithTimeInterval:1.0
                                                       target:[YTMUWeakProxy proxyWithTarget:self]
                                                     selector:@selector(ytmu_nowPlayingTick:)
                                                     userInfo:nil
                                                      repeats:YES];
        self.nowPlayingTimer.tolerance = 0.25;
        [[NSRunLoop mainRunLoop] addTimer:self.nowPlayingTimer forMode:NSRunLoopCommonModes];
    } else if (!wanted && self.nowPlayingTimer) {
        [self.nowPlayingTimer invalidate];
        self.nowPlayingTimer = nil;
    }
}

- (void)ytmu_nowPlayingTick:(NSTimer *)timer {
    if (!self.window || self.layoutMode == YTMULyricsPanelLayoutModeCompact) {
        [self ytmu_updateNowPlayingTimer];
        return;
    }
    [self ytmu_updateNowPlayingHeader];
    [self ytmu_updateQueueAvailability];
    if (self.showingQueue) [self.queueView refresh];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self ytmu_updateNowPlayingTimer];
    [self ytmu_updateBackdropAnimation];
    [self ytmu_schedulePlayerHide];
}

#pragma mark - The phone's player

- (NSArray<UIView *> *)ytmu_playerViews {
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObjects:self.controlsView, self.sourceChipButton, self.textSizeChipButton,
                                                                      self.translateButton, self.queueButton, nil];
    if (self.routeButtonView) [views addObject:self.routeButtonView];
    return views;
}

// Called by every layout pass, so the player follows playerHidden inside
// an animation block too.
- (void)ytmu_applyPlayerVisibility {
    BOOL away = self.layoutMode == YTMULyricsPanelLayoutModePhone && self.playerHidden;
    for (UIView *view in [self ytmu_playerViews]) {
        view.alpha = away ? 0.0 : 1.0;
        view.userInteractionEnabled = !away;
    }
}

- (BOOL)ytmu_autoHidesPlayer {
    return self.layoutMode == YTMULyricsPanelLayoutModePhone && self.window != nil && !UIAccessibilityIsVoiceOverRunning();
}

- (void)ytmu_schedulePlayerHide {
    [self.playerHideTimer invalidate];
    self.playerHideTimer = nil;
    if (![self ytmu_autoHidesPlayer] || self.playerHidden) return;
    self.playerHideTimer = [NSTimer timerWithTimeInterval:MAX(0.05, self.playerIdleSeconds)
                                                   target:[YTMUWeakProxy proxyWithTarget:self]
                                                 selector:@selector(ytmu_playerIdleTimerFired:)
                                                 userInfo:nil
                                                  repeats:NO];
    self.playerHideTimer.tolerance = 0.2;
    [[NSRunLoop mainRunLoop] addTimer:self.playerHideTimer forMode:NSRunLoopCommonModes];
}

- (void)ytmu_playerIdleTimerFired:(NSTimer *)timer {
    self.playerHideTimer = nil;
    if (![self ytmu_autoHidesPlayer] || self.playerHidden) return;
    if (self.touchWatcher.touching || self.controlsView.progressSlider.isTracking || self.sheetContentView || self.showingQueue) {
        [self ytmu_schedulePlayerHide];
        return;
    }
    // Paused: the player stays; playing again (the app's report) starts
    // the wait anew.
    [self ytmu_prepareTransport];
    [self.controlsView refresh];
    if (!self.controlsView.displayedPlaying) return;
    [self ytmu_setPlayerHidden:YES animated:YES];
}

- (void)ytmu_setPlayerHidden:(BOOL)hidden animated:(BOOL)animated {
    if (hidden && self.layoutMode != YTMULyricsPanelLayoutModePhone) return;
    [self.playerHideTimer invalidate];
    self.playerHideTimer = nil;
    if (hidden != self.playerHidden) {
        self.playerHidden = hidden;
        void (^changes)(void) = ^{
            [self ytmu_layoutRegular];
            [self.syncedLyricsView layoutIfNeeded];
        };
        if (animated && self.window) {
            [UIView animateWithDuration:0.5
                                  delay:0.0
                 usingSpringWithDamping:0.92
                  initialSpringVelocity:0.0
                                options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                             animations:changes
                             completion:nil];
        } else {
            changes();
        }
        UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
        YTMULyricsLog(@"panel player %@", hidden ? @"put away" : @"shown");
    }
    if (!hidden) [self ytmu_schedulePlayerHide];
}

// VoiceOver reads what is on screen: the player comes back for it.
- (void)ytmu_voiceOverDidChange:(NSNotification *)notification {
    if (UIAccessibilityIsVoiceOverRunning() && self.playerHidden) [self ytmu_setPlayerHidden:NO animated:NO];
}

- (void)ytmu_playerTapped:(UITapGestureRecognizer *)tap {
    if (tap.state != UIGestureRecognizerStateEnded || !self.playerHidden) return;
    [self ytmu_setPlayerHidden:NO animated:YES];
}

// Paused, by whatever means: the player comes back and stays. Playing
// again: it goes once left alone.
- (void)ytmu_appPlayingDidChange:(NSNotification *)notification {
    if (self.layoutMode != YTMULyricsPanelLayoutModePhone) return;
    BOOL playing = [notification.userInfo[YTMULyricsAppPlayingKey] boolValue];
    if (!playing) {
        [self.playerHideTimer invalidate];
        self.playerHideTimer = nil;
        if (self.playerHidden) [self ytmu_setPlayerHidden:NO animated:self.window != nil];
        [self.playerHideTimer invalidate];
        self.playerHideTimer = nil;
    } else if (!self.touchWatcher.touching) {
        [self ytmu_schedulePlayerHide];
    }
}

#pragma mark - Transport (buttons and keyboard)

- (void)ytmu_prepareTransport {
    self.controlsView.transportTarget = self.nowPlayingViewController;
    self.controlsView.playerViewController = [self ytmu_player];
}

- (void)ytmu_togglePlayPause {
    [self ytmu_prepareTransport];
    [self.controlsView togglePlayPause];
}

- (void)ytmu_skipToNext {
    [self ytmu_prepareTransport];
    [self.controlsView skipToNext];
}

- (void)ytmu_skipToPrevious {
    [self ytmu_prepareTransport];
    [self.controlsView skipToPrevious];
}

- (void)ytmu_seekBySeconds:(NSTimeInterval)delta {
    [self ytmu_prepareTransport];
    [self.controlsView seekBySeconds:delta];
}

- (void)ytmu_adjustFontSizeBy:(CGFloat)delta {
    YTMULyricsPageSetBaseFontSize(YTMULyricsPageBaseFontSize() + delta);
}

@end
