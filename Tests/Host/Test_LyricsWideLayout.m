// The large-screen (iPad) lyrics panel: which layout a size gets, the
// geometry of each layout, the high-resolution cover pipeline, the player
// controls, and the panel's keyboard / keep-screen-on behaviour.
#import <UIKit/UIKit.h>
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestHTTPServer.h"
#import "YTMUTestFakeLyricsProvider.h"
#import "YTMUTestFakeLLM.h"
#import "Translation/YTMUTranslator.h"
#import "Lyrics/YTMULyricsWideLayout.h"
#import "Lyrics/YTMULyricsArtwork.h"
#import "Lyrics/YTMULyricsNowPlayingControlsView.h"
#import "Lyrics/YTMULyricsTabOverlayView.h"
#import "Lyrics/YTMULyricsPanelViewController.h"
#import "Lyrics/YTMULyricsPanelSupport.h"
#import "Lyrics/YTMUSyncedLyricsView.h"
#import "Lyrics/YTMULyricsManager.h"
#import "Lyrics/YTMULyricsTypes.h"
#import "Lyrics/YTMULyricsQueue.h"
#import "Lyrics/YTMULyricsPlaybackState.h"
#import "Utils/YTMUKVC.h"
#import "Utils/YTMUSettings.h"

#pragma mark - Fakes

static UIImage *WideSolidImageForFake(CGSize size, UIColor *color) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [color setFill];
        UIRectFill(CGRectMake(0, 0, size.width, size.height));
    }];
}

@interface YTMUWideFakeNowPlaying : NSObject
@property (nonatomic) BOOL playingState;
@property (nonatomic) BOOL nextInactive;
@property (nonatomic) NSUInteger playTaps;
@property (nonatomic) NSUInteger nextTaps;
@property (nonatomic) NSUInteger prevTaps;
@end

@implementation YTMUWideFakeNowPlaying
- (void)didTapPlayButton { self.playTaps++; self.playingState = !self.playingState; }
- (void)didTapNextButton { self.nextTaps++; }
- (void)didTapPrevButton { self.prevTaps++; }
- (BOOL)isPlaying { return self.playingState; }
- (BOOL)isNextButtonInactive { return self.nextInactive; }
@end

// An app build where `isPlaying` stopped returning a BOOL: must be ignored,
// not called through a BOOL-returning function pointer.
@interface YTMUWideOddNowPlaying : NSObject
@end

@implementation YTMUWideOddNowPlaying
- (id)isPlaying { return @"yes"; }
@end

@interface YTMUWideFakePlayer : NSObject
@property (nonatomic) CGFloat mediaTime;
@property (nonatomic) CGFloat totalTime;
@property (nonatomic) CGFloat lastSeek;
@property (nonatomic) NSUInteger seekCount;
@property (nonatomic, strong) id playerResponse;
@end

@implementation YTMUWideFakePlayer
- (CGFloat)currentVideoMediaTime { return self.mediaTime; }
- (CGFloat)currentVideoTotalMediaTime { return self.totalTime; }
- (void)seekToTime:(CGFloat)time { self.lastSeek = time; self.seekCount++; self.mediaTime = time; }
@end

// YouTube Music's now-playing screen as the panel sees it: a controller
// whose view has a playerControlsView with shuffle / loop buttons, and
// like / dislike buttons on the view itself.
@interface YTMUWideFakeControlsView : UIView
@property (nonatomic, strong) UIButton *shuffleButton;
@property (nonatomic, strong) UIButton *loopButton;
// YTMPlayerControlsView's own idea of the state (the app draws a dot).
@property (nonatomic) BOOL shuffleEnabled;
@property (nonatomic) BOOL loopEnabled;
@end

@implementation YTMUWideFakeControlsView
@end

@interface YTMUWideFakeNowPlayingView : UIView
@property (nonatomic, strong) YTMUWideFakeControlsView *playerControlsView;
@property (nonatomic, strong) UIButton *likeButton;
@property (nonatomic, strong) UIButton *dislikeButton;
@property (nonatomic) BOOL likeDislikeEnabled;
@end

@implementation YTMUWideFakeNowPlayingView
@end

@interface YTMUWideFakeNowPlayingController : UIViewController
@property (nonatomic) BOOL shuffleOn;
@property (nonatomic) NSInteger loopMode;
@property (nonatomic) BOOL liked;
@property (nonatomic) BOOL shuffleHidden;
@property (nonatomic) NSUInteger shuffleTaps;
@property (nonatomic) NSUInteger loopTaps;
@property (nonatomic) NSUInteger likeTaps;
@property (nonatomic) NSUInteger dislikeTaps;
@property (nonatomic, strong) UIImage *shuffleOffImage, *shuffleOnImage, *loopOffImage, *loopAllImage, *loopOneImage, *likeImage, *likedImage, *dislikeImage;
@end

@implementation YTMUWideFakeNowPlayingController
- (UIImage *)ytmu_image:(UIColor *)color {
    return [WideSolidImageForFake(CGSizeMake(20, 20), color) imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}
- (void)loadView {
    self.shuffleOffImage = [self ytmu_image:UIColor.redColor];
    self.shuffleOnImage = [self ytmu_image:UIColor.greenColor];
    self.loopOffImage = [self ytmu_image:UIColor.blueColor];
    self.loopAllImage = [self ytmu_image:UIColor.yellowColor];
    self.loopOneImage = [self ytmu_image:UIColor.cyanColor];
    self.likeImage = [self ytmu_image:UIColor.grayColor];
    self.likedImage = [self ytmu_image:UIColor.whiteColor];
    self.dislikeImage = [self ytmu_image:UIColor.brownColor];
    YTMUWideFakeNowPlayingView *view = [[YTMUWideFakeNowPlayingView alloc] initWithFrame:CGRectMake(0, 0, 400, 800)];
    view.playerControlsView = [[YTMUWideFakeControlsView alloc] initWithFrame:CGRectZero];
    // Shuffle and like are wired with target-action; loop and dislike are
    // not, so the panel has to fall back to the controller's selectors.
    view.playerControlsView.shuffleButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [view.playerControlsView.shuffleButton addTarget:self action:@selector(didTapShuffleButton:) forControlEvents:UIControlEventTouchUpInside];
    view.playerControlsView.loopButton = [UIButton buttonWithType:UIButtonTypeCustom];
    view.likeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [view.likeButton addTarget:self action:@selector(didTapLikeButton) forControlEvents:UIControlEventTouchUpInside];
    view.dislikeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    view.likeDislikeEnabled = YES;
    view.playerControlsView.shuffleButton.accessibilityLabel = @"App shuffle";
    self.view = view;
    [self ytmu_sync];
}
- (YTMUWideFakeNowPlayingView *)npView { return (YTMUWideFakeNowPlayingView *)self.view; }
- (void)ytmu_sync {
    [self.npView.playerControlsView.shuffleButton setImage:self.shuffleOn ? self.shuffleOnImage : self.shuffleOffImage forState:UIControlStateNormal];
    NSArray *loops = @[self.loopOffImage, self.loopAllImage, self.loopOneImage];
    [self.npView.playerControlsView.loopButton setImage:loops[(NSUInteger)self.loopMode % 3] forState:UIControlStateNormal];
    [self.npView.likeButton setImage:self.liked ? self.likedImage : self.likeImage forState:UIControlStateNormal];
    [self.npView.dislikeButton setImage:self.dislikeImage forState:UIControlStateNormal];
    self.npView.playerControlsView.shuffleEnabled = self.shuffleOn;
    self.npView.playerControlsView.loopEnabled = self.loopMode != 0;
}
- (void)didTapShuffleButton:(id)sender { self.shuffleTaps++; self.shuffleOn = !self.shuffleOn; [self ytmu_sync]; }
- (void)didTapMDCLoopButton:(id)sender { self.loopTaps++; self.loopMode = (self.loopMode + 1) % 3; [self ytmu_sync]; }
- (void)didTapLikeButton { self.likeTaps++; self.liked = !self.liked; [self ytmu_sync]; }
- (void)didTapDislikeButton { self.dislikeTaps++; }
- (void)didTapPlayButton {}
- (BOOL)isShuffleButtonHidden { return self.shuffleHidden; }
@end

#pragma mark - Helpers

static void WideSpin(NSTimeInterval s) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:s];
    while ([until timeIntervalSinceNow] > 0) [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
}

static void WideInstall(YTMULyricsResult *result) {
    YTMULyricsManager *m = [YTMULyricsManager sharedManager];
    [m setValue:result forKey:@"currentResult"];
    [m setValue:@(YTMULyricsFetchStateDone) forKey:@"state"];
    [m setValue:@"wide-video" forKey:@"activeVideoId"];
}

static NSDictionary *WideBaseSettings(void) {
    return @{@"YTMUltimateIsEnabled": @YES, @"syncedLyricsEnabled": @YES,
             @"lyricsTranslationEnabled": @NO, @"lyricsRomanization": @NO};
}

static void WideSettings(NSDictionary *extra) {
    NSMutableDictionary *settings = [WideBaseSettings() mutableCopy];
    [settings addEntriesFromDictionary:extra ?: @{}];
    YTMUTestSetSettings(settings);
}

static BOOL WideInside(CGRect r, CGSize bounds) {
    if (CGRectIsEmpty(r)) return YES;
    return r.origin.x >= -0.5 && r.origin.y >= -0.5 && CGRectGetMaxX(r) <= bounds.width + 0.5 && CGRectGetMaxY(r) <= bounds.height + 0.5;
}

static BOOL WideDisjoint(CGRect a, CGRect b) {
    if (CGRectIsEmpty(a) || CGRectIsEmpty(b)) return YES;
    return !CGRectIntersectsRect(CGRectInset(a, 0.5, 0.5), CGRectInset(b, 0.5, 0.5));
}

static UIImage *WideSolidImage(CGSize size, UIColor *color) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [color setFill];
        UIRectFill(CGRectMake(0, 0, size.width, size.height));
    }];
}

static NSArray *WideCollect(UIView *root, Class cls) {
    NSMutableArray *found = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([view isKindOfClass:cls]) [found addObject:view];
        [queue addObjectsFromArray:view.subviews];
    }
    return found;
}

// A panel controller hosted as the root of a window of the given size.
static YTMULyricsPanelViewController *WideMakePanel(CGSize size, UIWindow **outWindow, id nowPlaying, id player) {
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, size.width, size.height)];
    YTMULyricsPanelViewController *vc = [[YTMULyricsPanelViewController alloc] init];
    vc.nowPlayingViewController = nowPlaying;
    vc.playerViewController = player;
    window.rootViewController = vc;
    window.hidden = NO;
    vc.view.frame = CGRectMake(0, 0, size.width, size.height);
    [vc.view setNeedsLayout];
    [vc.view layoutIfNeeded];
    WideSpin(0.25);
    *outWindow = window;
    return vc;
}

static void WideTearDown(UIWindow *window) {
    window.rootViewController = nil;
    window.hidden = YES;
}

static void WideSetPanelSize(UIWindow *window, UIViewController *vc, CGSize size) {
    window.frame = CGRectMake(0, 0, size.width, size.height);
    vc.view.frame = window.bounds;
    [vc.view setNeedsLayout];
    [vc.view layoutIfNeeded];
}

#pragma mark - Which layout

YTMU_TEST(LyricsWide_layoutModeFollowsPanelSize_notDevice) {
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(390, 844), YES), YTMULyricsPanelLayoutModePhone);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(375, 667), YES), YTMULyricsPanelLayoutModePhone);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(844, 390), YES), YTMULyricsPanelLayoutModePhoneWide);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(932, 430), YES), YTMULyricsPanelLayoutModePhoneWide);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(390, 844), NO), YTMULyricsPanelLayoutModeCompact);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(844, 390), NO), YTMULyricsPanelLayoutModeCompact);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(1194, 834), YES), YTMULyricsPanelLayoutModeWide);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(1133, 744), YES), YTMULyricsPanelLayoutModeWide);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(1366, 1024), YES), YTMULyricsPanelLayoutModeWide);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(1024, 768), YES), YTMULyricsPanelLayoutModeWide);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(834, 1194), YES), YTMULyricsPanelLayoutModeTall);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(744, 1133), YES), YTMULyricsPanelLayoutModeTall);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(1024, 1366), YES), YTMULyricsPanelLayoutModeTall);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(1194, 834), NO), YTMULyricsPanelLayoutModeCompact);
    // An iPad's narrow split view is a phone-sized panel.
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(699, 900), YES), YTMULyricsPanelLayoutModePhone);
    YTMU_ASSERT_EQ_INT(YTMULyricsPanelLayoutModeForSize(CGSizeMake(1000, 599), YES), YTMULyricsPanelLayoutModePhoneWide);
    YTMU_ASSERT(YTMULyricsPanelLayoutModeIsLarge(YTMULyricsPanelLayoutModeWide) && YTMULyricsPanelLayoutModeIsLarge(YTMULyricsPanelLayoutModeTall) &&
                !YTMULyricsPanelLayoutModeIsLarge(YTMULyricsPanelLayoutModePhone) && !YTMULyricsPanelLayoutModeIsLarge(YTMULyricsPanelLayoutModeCompact),
                "only the iPad layouts are large");
    YTMU_ASSERT(YTMULyricsPanelLayoutModeIsPhone(YTMULyricsPanelLayoutModePhone) && YTMULyricsPanelLayoutModeIsPhone(YTMULyricsPanelLayoutModePhoneWide) &&
                !YTMULyricsPanelLayoutModeIsPhone(YTMULyricsPanelLayoutModeCompact), "and two are the phone's");
    YTMU_ASSERT(YTMULyricsPanelFontScale(YTMULyricsPanelLayoutModePhone, YES) == YTMULyricsPanelFontScale(YTMULyricsPanelLayoutModePhone, NO),
                "putting the phone's player away does not re-size the lyrics");
    YTMU_ASSERT(YTMULyricsPanelFontScale(YTMULyricsPanelLayoutModeCompact, YES) == 1.0, "compact never scales the lyrics");
    YTMU_ASSERT(YTMULyricsPanelFontScale(YTMULyricsPanelLayoutModeWide, YES) > YTMULyricsPanelFontScale(YTMULyricsPanelLayoutModeWide, NO),
                "lyrics-only mode gets bigger lyrics");
}

#pragma mark - Geometry

static CGFloat WideControlsHeight(void) {
    return [YTMULyricsNowPlayingControlsView preferredHeightShowingVolume:YES showingRoute:YES];
}

static YTMULyricsWideLayoutSpec *WideSpec(CGSize size, UIEdgeInsets safe, YTMULyricsPanelLayoutMode mode, BOOL immersive, BOOL controls, BOOL centered) {
    return [YTMULyricsWideLayoutSpec specForBounds:size safeInsets:safe mode:mode immersive:immersive showsControls:controls
                                    controlsHeight:WideControlsHeight() centeredLyrics:centered];
}

// Tool buttons, lyrics-only toggle and grabber: inside the panel, clear of
// the lyrics and of each other.
static void WideCheckChrome(YTMULyricsWideLayoutSpec *spec, CGSize size, UIEdgeInsets safe, NSString *label) {
    YTMU_ASSERT_EQ_INT(spec.toolButtonFrames.count, YTMULyricsWideToolButtonCount);
    NSMutableArray<NSValue *> *chrome = [spec.toolButtonFrames mutableCopy];
    [chrome addObject:@(spec.immersiveButtonFrame)];
    [chrome addObject:@(spec.grabberFrame)];
    for (NSUInteger i = 0; i < chrome.count; i++) {
        CGRect frame = chrome[i].CGRectValue;
        YTMU_ASSERT(!CGRectIsEmpty(frame) && WideInside(frame, size), "%@: chrome %lu outside the panel", label, (unsigned long)i);
        YTMU_ASSERT(CGRectGetMinY(frame) >= safe.top && CGRectGetMaxY(frame) <= size.height - safe.bottom, "%@: chrome %lu outside the safe area", label, (unsigned long)i);
        if (i < chrome.count - 1) {
            YTMU_ASSERT(CGRectGetMinX(frame) >= CGRectGetMaxX(spec.lyricsFrame), "%@: button %lu over the lyrics", label, (unsigned long)i);
            YTMU_ASSERT(WideDisjoint(frame, spec.attributionFrame), "%@: button %lu over the attribution", label, (unsigned long)i);
        }
        for (NSUInteger j = i + 1; j < chrome.count; j++) {
            YTMU_ASSERT(WideDisjoint(frame, chrome[j].CGRectValue), "%@: chrome %lu and %lu overlap", label, (unsigned long)i, (unsigned long)j);
        }
    }
    YTMU_ASSERT(fabs(CGRectGetMidX(spec.grabberFrame) - size.width / 2.0) <= 1.0, "%@: grabber centred", label);
    YTMU_ASSERT(CGRectGetMaxY(spec.lyricsFrame) <= CGRectGetMinY(spec.attributionFrame), "%@: attribution under the lyrics", label);
    YTMU_ASSERT(WideInside(spec.lyricsFrame, size) && WideInside(spec.attributionFrame, size), "%@: lyrics inside the panel", label);
}

YTMU_TEST(LyricsWide_wideSpec_coverColumnLeft_lyricsRight_nothingOverlaps) {
    NSArray<NSValue *> *sizes = @[[NSValue valueWithCGSize:CGSizeMake(1194, 834)], [NSValue valueWithCGSize:CGSizeMake(1133, 744)],
                                  [NSValue valueWithCGSize:CGSizeMake(1366, 1024)], [NSValue valueWithCGSize:CGSizeMake(1024, 768)]];
    UIEdgeInsets safe = UIEdgeInsetsMake(24, 0, 20, 0);
    for (NSValue *value in sizes) {
        CGSize size = value.CGSizeValue;
        for (NSNumber *controls in @[@YES, @NO]) {
            {
                YTMULyricsWideLayoutSpec *spec = WideSpec(size, safe, YTMULyricsPanelLayoutModeWide, NO, controls.boolValue, NO);
                NSString *label = [NSString stringWithFormat:@"%@ controls=%@", NSStringFromCGSize(size), controls];
                NSArray<NSValue *> *column = @[@(spec.artworkFrame), @(spec.titleFrame), @(spec.artistFrame),
                                               @(spec.menuButtonFrame), @(spec.controlsFrame)];
                for (NSValue *frame in column) YTMU_ASSERT(WideInside(frame.CGRectValue, size), "%@: %@ outside the panel", label, NSStringFromCGRect(frame.CGRectValue));
                YTMU_ASSERT(spec.artworkFrame.size.width == spec.artworkFrame.size.height, "%@: cover must be square", label);
                YTMU_ASSERT(spec.artworkFrame.size.width >= 280, "%@: cover too small (%.0f)", label, spec.artworkFrame.size.width);
                for (NSUInteger i = 0; i < column.count; i++) {
                    YTMU_ASSERT(CGRectIsEmpty(column[i].CGRectValue) || CGRectGetMaxX(column[i].CGRectValue) < CGRectGetMinX(spec.lyricsFrame),
                                "%@: left column item %lu reaches into the lyrics", label, (unsigned long)i);
                    for (NSUInteger j = i + 1; j < column.count; j++) {
                        YTMU_ASSERT(WideDisjoint(column[i].CGRectValue, column[j].CGRectValue), "%@: column items %lu and %lu overlap", label, (unsigned long)i, (unsigned long)j);
                    }
                }
                // Apple Music's column: title row under the cover, left
                // aligned with it, its buttons at the cover's right edge.
                YTMU_ASSERT(CGRectGetMinY(spec.titleFrame) >= CGRectGetMaxY(spec.artworkFrame), "%@: title must sit under the cover", label);
                YTMU_ASSERT(fabs(CGRectGetMinX(spec.titleFrame) - CGRectGetMinX(spec.artworkFrame)) <= 0.5, "%@: title starts at the cover's edge", label);
                YTMU_ASSERT(fabs(CGRectGetMaxX(spec.menuButtonFrame) - CGRectGetMaxX(spec.artworkFrame)) <= 0.5, "%@: menu ends at the cover's edge", label);
                YTMU_ASSERT(CGRectGetMidY(spec.menuButtonFrame) > CGRectGetMinY(spec.titleFrame) && CGRectGetMidY(spec.menuButtonFrame) < CGRectGetMaxY(spec.artistFrame),
                            "%@: menu in the title row", label);
                YTMU_ASSERT(CGRectGetMaxX(spec.titleFrame) <= CGRectGetMinX(spec.menuButtonFrame), "%@: title stops before the menu", label);
                YTMU_ASSERT(controls.boolValue == !CGRectIsEmpty(spec.controlsFrame), "%@: controls frame follows the switch", label);
                if (controls.boolValue) {
                    YTMU_ASSERT(CGRectGetMinY(spec.controlsFrame) >= CGRectGetMaxY(spec.artistFrame), "%@: controls under the title row", label);
                    YTMU_ASSERT(fabs(spec.controlsFrame.size.width - spec.artworkFrame.size.width) <= 0.5, "%@: controls as wide as the cover", label);
                }
                // The column is centred in the height.
                CGFloat columnTop = CGRectGetMinY(spec.artworkFrame);
                CGFloat columnBottom = controls.boolValue ? CGRectGetMaxY(spec.controlsFrame) : MAX(CGRectGetMaxY(spec.artistFrame), CGRectGetMaxY(spec.menuButtonFrame));
                CGFloat above = columnTop - (safe.top + 34.0);
                CGFloat below = (size.height - safe.bottom - 20.0) - columnBottom;
                YTMU_ASSERT(above >= -0.5 && below >= -0.5 && fabs(above - below) <= 2.0, "%@: column not centred (%.0f above, %.0f below)", label, above, below);
                YTMU_ASSERT(CGRectGetMinX(spec.lyricsFrame) >= size.width * 0.42, "%@: lyrics take the right half", label);
                YTMU_ASSERT(spec.lyricsFrame.size.width <= 720.5, "%@: lyrics column too wide to read", label);
                WideCheckChrome(spec, size, safe, label);
            }
        }
    }
}

YTMU_TEST(LyricsWide_tallSpec_coverBandOnTop_lyricsBelow) {
    UIEdgeInsets safe = UIEdgeInsetsMake(24, 0, 20, 0);
    for (NSValue *value in @[[NSValue valueWithCGSize:CGSizeMake(834, 1194)], [NSValue valueWithCGSize:CGSizeMake(744, 1133)], [NSValue valueWithCGSize:CGSizeMake(1024, 1366)]]) {
        CGSize size = value.CGSizeValue;
        YTMULyricsWideLayoutSpec *spec = WideSpec(size, safe, YTMULyricsPanelLayoutModeTall, NO, YES, NO);
        NSString *label = NSStringFromCGSize(size);
        for (NSValue *frame in @[@(spec.artworkFrame), @(spec.titleFrame), @(spec.artistFrame), @(spec.menuButtonFrame), @(spec.controlsFrame)]) {
            YTMU_ASSERT(WideInside(frame.CGRectValue, size), "%@: %@ outside the panel", label, NSStringFromCGRect(frame.CGRectValue));
        }
        YTMU_ASSERT(CGRectGetMaxX(spec.artworkFrame) <= CGRectGetMinX(spec.titleFrame), "%@: title beside the cover", label);
        YTMU_ASSERT(CGRectGetMaxX(spec.artworkFrame) <= CGRectGetMinX(spec.controlsFrame), "%@: controls beside the cover", label);
        YTMU_ASSERT(CGRectGetMinY(spec.controlsFrame) >= CGRectGetMaxY(spec.artistFrame), "%@: controls under the title row", label);
        YTMU_ASSERT(spec.controlsFrame.size.width <= 480.5, "%@: controls capped", label);
        CGFloat bandBottom = MAX(CGRectGetMaxY(spec.artworkFrame), CGRectGetMaxY(spec.controlsFrame));
        YTMU_ASSERT(CGRectGetMinY(spec.lyricsFrame) >= bandBottom, "%@: lyrics start under the band", label);
        YTMU_ASSERT(spec.lyricsFrame.size.height >= 400, "%@: lyrics get most of the height (%.0f)", label, spec.lyricsFrame.size.height);
        YTMU_ASSERT(spec.lyricsFrame.size.width <= 720.5, "%@: lyrics width capped", label);
        YTMU_ASSERT(CGRectGetMinY(spec.toolButtonFrames.firstObject.CGRectValue) >= CGRectGetMinY(spec.lyricsFrame), "%@: tools beside the lyrics, not the band", label);
        YTMU_ASSERT_EQ_INT(spec.titleAlignment, NSTextAlignmentLeft);
        WideCheckChrome(spec, size, safe, label);
    }
}

YTMU_TEST(LyricsWide_immersiveSpec_smallHeader_bigLyrics_noControls) {
    UIEdgeInsets safe = UIEdgeInsetsMake(24, 0, 20, 0);
    for (NSNumber *mode in @[@(YTMULyricsPanelLayoutModeWide), @(YTMULyricsPanelLayoutModeTall)]) {
        CGSize size = mode.integerValue == YTMULyricsPanelLayoutModeWide ? CGSizeMake(1194, 834) : CGSizeMake(834, 1194);
        YTMULyricsWideLayoutSpec *spec = WideSpec(size, safe, (YTMULyricsPanelLayoutMode)mode.integerValue, YES, YES, NO);
        NSString *label = NSStringFromCGSize(size);
        YTMU_ASSERT(spec.immersive, "spec remembers immersive");
        YTMU_ASSERT(spec.artworkFrame.size.width == 46 && spec.artworkFrame.size.height == 46, "cover shrinks to a thumbnail");
        YTMU_ASSERT(CGRectIsEmpty(spec.controlsFrame), "no controls in lyrics-only mode");
        YTMU_ASSERT(CGRectGetMinY(spec.lyricsFrame) > CGRectGetMaxY(spec.artworkFrame), "lyrics under the header row");
        YTMU_ASSERT(spec.lyricsFrame.size.width <= 820.5, "lyrics stay readable");
        YTMU_ASSERT(CGRectGetMaxX(spec.titleFrame) <= CGRectGetMinX(spec.menuButtonFrame), "title stops before the menu button");
        YTMU_ASSERT(WideDisjoint(spec.menuButtonFrame, spec.grabberFrame), "menu clear of the grabber");
        WideCheckChrome(spec, size, safe, label);
        YTMULyricsWideLayoutSpec *centered = WideSpec(size, safe, (YTMULyricsPanelLayoutMode)mode.integerValue, YES, YES, YES);
        YTMU_ASSERT(CGRectGetMinX(spec.lyricsFrame) <= CGRectGetMinX(centered.lyricsFrame), "left-aligned lyrics never start right of centred ones");
    }
    YTMULyricsWideLayoutSpec *compact = WideSpec(CGSizeMake(390, 844), safe, YTMULyricsPanelLayoutModeCompact, NO, YES, NO);
    YTMU_ASSERT(CGRectIsEmpty(compact.lyricsFrame) && CGRectIsEmpty(compact.artworkFrame) && compact.toolButtonFrames.count == 0, "compact layout has no spec frames");
}

YTMU_TEST(LyricsWide_scaledAttributedText_scalesFonts_andAligns) {
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.paragraphSpacing = 10;
    NSAttributedString *text = [[NSAttributedString alloc] initWithString:@"line one\nline two" attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:20],
        NSParagraphStyleAttributeName: style,
    }];
    YTMU_ASSERT(YTMULyricsScaledAttributedText(text, 1.0, NSTextAlignmentNatural) == text, "identity when nothing changes");
    NSAttributedString *scaled = YTMULyricsScaledAttributedText(text, 1.3, NSTextAlignmentCenter);
    UIFont *font = [scaled attribute:NSFontAttributeName atIndex:10 effectiveRange:NULL];
    NSParagraphStyle *paragraph = [scaled attribute:NSParagraphStyleAttributeName atIndex:10 effectiveRange:NULL];
    YTMU_ASSERT(fabs(font.pointSize - 26.0) < 0.01, "20 pt × 1.3 = 26 pt, got %.2f", font.pointSize);
    YTMU_ASSERT_EQ_INT(paragraph.alignment, NSTextAlignmentCenter);
    YTMU_ASSERT(fabs(paragraph.paragraphSpacing - 13.0) < 0.01, "spacing scales with the text");
    YTMU_ASSERT_EQ_STR(scaled.string, text.string);
}

#pragma mark - Artwork

YTMU_TEST(LyricsWide_artworkURL_rewritesOnlyTheSizeToken) {
    YTMU_ASSERT_EQ_STR(YTMULyricsArtworkResizedURL(@"https://lh3.googleusercontent.com/abc=w544-h544-l90-rj", 1200).absoluteString,
                       @"https://lh3.googleusercontent.com/abc=w1200-h1200-l90-rj");
    YTMU_ASSERT_EQ_STR(YTMULyricsArtworkResizedURL(@"https://lh3.googleusercontent.com/abc=s120", 1200).absoluteString,
                       @"https://lh3.googleusercontent.com/abc=s1200");
    YTMU_ASSERT_EQ_STR(YTMULyricsArtworkResizedURL(@"https://yt3.ggpht.com/xyz=s88-c-k-c0x00ffffff-no-rj", 600).absoluteString,
                       @"https://yt3.ggpht.com/xyz=s600-c-k-c0x00ffffff-no-rj");
    YTMU_ASSERT_EQ_STR(YTMULyricsArtworkResizedURL(@"https://lh3.googleusercontent.com/abc", 1200).absoluteString,
                       @"https://lh3.googleusercontent.com/abc=w1200-h1200");
    YTMU_ASSERT_EQ_STR(YTMULyricsArtworkResizedURL(@"https://lh3.googleusercontent.com/abc=l90-rj", 1200).absoluteString,
                       @"https://lh3.googleusercontent.com/abc=w1200-h1200-l90-rj");
    YTMU_ASSERT_EQ_STR(YTMULyricsArtworkResizedURL(@"https://i.ytimg.com/vi/xyz/hqdefault.jpg", 1200).absoluteString,
                       @"https://i.ytimg.com/vi/xyz/hqdefault.jpg");
    YTMU_ASSERT_EQ_STR(YTMULyricsArtworkResizedURL(@"https://i.ytimg.com/vi/xyz/hqdefault.jpg?sqp=abc=def", 1200).absoluteString,
                       @"https://i.ytimg.com/vi/xyz/hqdefault.jpg?sqp=abc=def");
    YTMU_ASSERT(YTMULyricsArtworkResizedURL(@"ftp://lh3.googleusercontent.com/a=s1", 1200) == nil, "non-http is refused");
    YTMU_ASSERT(YTMULyricsArtworkResizedURL(@"not a url", 1200) == nil, "garbage is refused");
    YTMU_ASSERT(YTMULyricsArtworkResizedURL(nil, 1200) == nil, "nil is refused");
    YTMU_ASSERT(YTMULyricsArtworkResizedURL(@"https://lh3.googleusercontent.com/abc=s120", 0) == nil, "zero size is refused");
}

YTMU_TEST(LyricsWide_artworkThumbnail_picksTheLargestFromThePlayerResponse) {
    YTMUWideFakePlayer *player = [[YTMUWideFakePlayer alloc] init];
    YTMU_ASSERT(YTMULyricsArtworkThumbnailURLForPlayer(player) == nil, "no response, no URL");
    YTMU_ASSERT(YTMULyricsArtworkThumbnailURLForPlayer(nil) == nil, "no player, no URL");
    player.playerResponse = @{@"playerData": @{@"videoDetails": @{@"thumbnail": @{@"thumbnailsArray": @[
        @{@"URL": @"https://lh3.googleusercontent.com/a=w60-h60", @"width": @60},
        @{@"URL": @"https://lh3.googleusercontent.com/a=w544-h544", @"width": @544},
        @{@"URL": @"https://lh3.googleusercontent.com/a=w226-h226", @"width": @226},
        @{@"width": @900},
    ]}}}};
    YTMU_ASSERT_EQ_STR(YTMULyricsArtworkThumbnailURLForPlayer(player), @"https://lh3.googleusercontent.com/a=w544-h544");
    player.playerResponse = @{@"playerData": @{@"videoDetails": @"unexpected"}};
    YTMU_ASSERT(YTMULyricsArtworkThumbnailURLForPlayer(player) == nil, "a changed response shape reads as no URL");
}

YTMU_TEST(LyricsWide_blurredBackdrop_isSmallAndSoft) {
    YTMU_ASSERT(YTMULyricsBlurredBackdropImage(nil) == nil, "nil in, nil out");
    UIImage *backdrop = YTMULyricsBlurredBackdropImage(WideSolidImage(CGSizeMake(300, 200), [UIColor redColor]));
    YTMU_ASSERT(backdrop != nil, "a backdrop for a real image");
    YTMU_ASSERT(backdrop.size.width <= 256 && backdrop.size.height <= 256, "backdrop stays small: %@", NSStringFromCGSize(backdrop.size));

    // A hard black/white edge comes out as a gradient, not a step.
    UIImage *split = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(200, 200)] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [[UIColor blackColor] setFill];
        UIRectFill(CGRectMake(0, 0, 100, 200));
        [[UIColor whiteColor] setFill];
        UIRectFill(CGRectMake(100, 0, 100, 200));
    }];
    CGImageRef cg = YTMULyricsBlurredBackdropImage(split).CGImage;
    size_t width = CGImageGetWidth(cg), height = CGImageGetHeight(cg);
    uint8_t *pixels = calloc(width * height * 4, 1);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, width, height, 8, width * 4, space, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), cg);
    size_t row = height / 2;
    int distinct = 0, last = -1;
    for (size_t x = 0; x < width; x++) {
        int red = pixels[(row * width + x) * 4];
        if (red != last) distinct++;
        last = red;
    }
    int middle = pixels[(row * width + width / 2) * 4];
    CGContextRelease(context);
    CGColorSpaceRelease(space);
    free(pixels);
    YTMU_ASSERT(distinct >= 8, "the edge is spread over many shades (%d)", distinct);
    YTMU_ASSERT(middle > 40 && middle < 215, "the middle of the edge is grey (%d)", middle);
}

YTMU_TEST(LyricsWide_artworkLoader_downloadsOnce_cachesAndCoalesces) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responseBody = UIImagePNGRepresentation(WideSolidImage(CGSizeMake(64, 64), [UIColor blueColor]));
    server.responseHeaders = @{@"Content-Type": @"image/png"};
    YTMULyricsArtworkLoader *loader = [YTMULyricsArtworkLoader sharedLoader];
    NSString *key = [NSString stringWithFormat:@"wide-test-%@", NSUUID.UUID.UUIDString];
    NSURL *url = [NSURL URLWithString:[server.baseURL stringByAppendingString:@"/art.png"]];
    NSUInteger before = loader.requestCount;

    __block UIImage *first = nil, *second = nil;
    __block NSUInteger callbacks = 0;
    server.responseDelay = 0.2;
    [loader loadImageForKey:key url:url completion:^(UIImage *image) { first = image; callbacks++; }];
    [loader loadImageForKey:key url:url completion:^(UIImage *image) { second = image; callbacks++; }];
    YTMU_ASSERT(YTMUTestWaitUntil(5.0, ^BOOL{ return callbacks == 2; }), "both callers are answered");
    YTMU_ASSERT(first != nil && first == second, "both callers get the same decoded image");
    YTMU_ASSERT_EQ_INT(loader.requestCount - before, 1);
    YTMU_ASSERT_EQ_INT(server.requests.count, 1);
    YTMU_ASSERT(first.size.width == 64, "decoded at its own size");

    __block UIImage *cached = nil;
    [loader loadImageForKey:key url:url completion:^(UIImage *image) { cached = image; }];
    YTMU_ASSERT(YTMUTestWaitUntil(2.0, ^BOOL{ return cached != nil; }), "cached image comes back");
    YTMU_ASSERT_EQ_INT(loader.requestCount - before, 1);
    YTMU_ASSERT([loader cachedImageForKey:key] == first, "cache is readable synchronously");

    server.responseStatus = 404;
    server.responseDelay = 0;
    __block BOOL failedCalled = NO;
    __block UIImage *failed = (UIImage *)[NSNull null];
    [loader loadImageForKey:[key stringByAppendingString:@"-404"] url:url completion:^(UIImage *image) { failed = image; failedCalled = YES; }];
    YTMU_ASSERT(YTMUTestWaitUntil(5.0, ^BOOL{ return failedCalled; }), "failure is reported");
    YTMU_ASSERT(failed == nil, "a 404 gives no image");
    [server stop];
}

#pragma mark - Player controls

YTMU_TEST(LyricsWide_controls_timeFormattingAndUnits) {
    YTMU_ASSERT_EQ_STR(YTMULyricsFormatPlaybackTime(0), @"0:00");
    YTMU_ASSERT_EQ_STR(YTMULyricsFormatPlaybackTime(65.9), @"1:05");
    YTMU_ASSERT_EQ_STR(YTMULyricsFormatPlaybackTime(3723), @"1:02:03");
    YTMU_ASSERT_EQ_STR(YTMULyricsFormatPlaybackTime(-3), @"0:00");
    YTMU_ASSERT_EQ_STR(YTMULyricsFormatPlaybackTime(NAN), @"0:00");
    NSTimeInterval t = 0, d = 0;
    YTMULyricsNormalizePlaybackSeconds(30, 200, &t, &d);
    YTMU_ASSERT(t == 30 && d == 200, "seconds stay seconds");
    YTMULyricsNormalizePlaybackSeconds(30000, 200000, &t, &d);
    YTMU_ASSERT(t == 30 && d == 200, "milliseconds become seconds (%f / %f)", t, d);
    YTMULyricsNormalizePlaybackSeconds(30000, 200, &t, &d);
    YTMU_ASSERT(t == 30 && d == 200, "a millisecond time against a second duration");
    YTMULyricsNormalizePlaybackSeconds(250, 200, &t, &d);
    YTMU_ASSERT(t == 200, "time never passes the duration");
}

YTMU_TEST(LyricsWide_controls_drivePlayerAndNowPlayingController) {
    YTMUWideFakeNowPlaying *nowPlaying = [[YTMUWideFakeNowPlaying alloc] init];
    YTMUWideFakePlayer *player = [[YTMUWideFakePlayer alloc] init];
    player.mediaTime = 30;
    player.totalTime = 200;
    YTMULyricsNowPlayingControlsView *controls = [[YTMULyricsNowPlayingControlsView alloc] initWithFrame:CGRectMake(0, 0, 400, 150)];
    controls.transportTarget = nowPlaying;
    controls.playerViewController = (id)player;
    [controls refresh];
    [controls layoutIfNeeded];
    YTMU_ASSERT_EQ_STR(controls.elapsedLabel.text, @"0:30");
    YTMU_ASSERT_EQ_STR(controls.remainingLabel.text, @"-2:50");
    YTMU_ASSERT(fabs(controls.progressSlider.value - 30) < 0.01 && fabs(controls.progressSlider.maximumValue - 200) < 0.01, "slider tracks the song");
    YTMU_ASSERT(controls.playButton.enabled && controls.nextButton.enabled && controls.previousButton.enabled, "all transport enabled");
    YTMU_ASSERT(!controls.displayedPlaying, "paused at start");

    [controls togglePlayPause];
    YTMU_ASSERT_EQ_INT(nowPlaying.playTaps, 1);
    YTMU_ASSERT(controls.displayedPlaying, "icon flips right away");
    [controls skipToNext];
    [controls skipToPrevious];
    YTMU_ASSERT(nowPlaying.nextTaps == 1 && nowPlaying.prevTaps == 1, "skip buttons reach the app");

    [controls seekBySeconds:5];
    YTMU_ASSERT(player.seekCount == 1 && fabs(player.lastSeek - 35) < 0.01, "seek +5 s from 30 s, got %.2f", player.lastSeek);
    [controls seekBySeconds:-100];
    YTMU_ASSERT(fabs(player.lastSeek) < 0.01, "seek clamps at the start");
    [controls seekToSeconds:500];
    YTMU_ASSERT(fabs(player.lastSeek - 199) < 0.01, "seek clamps before the end");

    nowPlaying.nextInactive = YES;
    [controls refresh];
    YTMU_ASSERT(!controls.nextButton.enabled, "an inactive next button in the app disables ours");
    [controls skipToNext];
    YTMU_ASSERT_EQ_INT(nowPlaying.nextTaps, 1);

    YTMU_ASSERT([YTMULyricsNowPlayingControlsView preferredHeightShowingVolume:YES showingRoute:NO] > [YTMULyricsNowPlayingControlsView preferredHeightShowingVolume:NO showingRoute:NO], "volume adds height");
    YTMU_ASSERT([YTMULyricsNowPlayingControlsView preferredHeightShowingVolume:YES showingRoute:YES] > [YTMULyricsNowPlayingControlsView preferredHeightShowingVolume:YES showingRoute:NO], "AirPlay row adds height");
    YTMU_ASSERT(controls.shuffleButton.hidden && controls.repeatButton.hidden, "no app buttons to mirror: shuffle and repeat stay hidden");
}

// The app's -isPlaying follows the player, which takes a moment to report
// a pause or resume. Quick presses (the space bar, a second apart) must
// still alternate, and the button follow the app once it settles.
@interface YTMUWideLaggingNowPlaying : YTMUWideFakeNowPlaying
@end

@implementation YTMUWideLaggingNowPlaying
- (void)didTapPlayButton { self.playTaps++; }   // the state arrives later
@end

YTMU_TEST(LyricsWide_controls_quickPlayPausePressesAlternate) {
    YTMUWideLaggingNowPlaying *nowPlaying = [[YTMUWideLaggingNowPlaying alloc] init];
    nowPlaying.playingState = YES;
    YTMULyricsNowPlayingControlsView *controls = [[YTMULyricsNowPlayingControlsView alloc] initWithFrame:CGRectMake(0, 0, 400, 150)];
    controls.transportTarget = nowPlaying;
    [controls refresh];
    YTMU_ASSERT(controls.displayedPlaying, "playing at start");
    NSMutableString *shown = [NSMutableString string];
    for (int press = 0; press < 4; press++) {
        [controls togglePlayPause];
        [controls refresh];   // the once-a-second refresh may land between presses
        [shown appendString:controls.displayedPlaying ? @"P" : @"-"];
    }
    YTMU_ASSERT_EQ_STR(shown, @"-P-P");   // the old code showed "----": every press asked for a pause
    YTMU_ASSERT_EQ_INT(nowPlaying.playTaps, 4);

    // Once the presses stop, the button shows what the app reports.
    nowPlaying.playingState = YES;   // say the player ended up playing
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ [controls refresh]; return controls.displayedPlaying; }), "follows the app after the presses");
    [controls togglePlayPause];
    YTMU_ASSERT(!controls.displayedPlaying, "and the next press pauses from there");
}

// A keyboard's media key, Control Center or headphones start and stop the
// music without the panel: the app's -setPlaying: report moves the button
// at once, not at the next once-a-second refresh.
YTMU_TEST(LyricsWide_controls_followTheAppsPlayingReportsAtOnce) {
    YTMUWideLaggingNowPlaying *nowPlaying = [[YTMUWideLaggingNowPlaying alloc] init];
    nowPlaying.playingState = YES;
    YTMULyricsNowPlayingControlsView *controls = [[YTMULyricsNowPlayingControlsView alloc] initWithFrame:CGRectMake(0, 0, 400, 150)];
    controls.transportTarget = nowPlaying;
    [controls refresh];
    YTMU_ASSERT(controls.displayedPlaying, "playing at start");

    nowPlaying.playingState = NO;
    YTMULyricsNoteAppPlaying(nowPlaying, NO);
    YTMU_ASSERT(!controls.displayedPlaying, "a pause from elsewhere shows at once");
    nowPlaying.playingState = YES;
    YTMULyricsNoteAppPlaying(nowPlaying, YES);
    YTMU_ASSERT(controls.displayedPlaying, "and so does a resume");
    YTMULyricsNoteAppPlaying([[YTMUWideFakeNowPlaying alloc] init], NO);
    YTMU_ASSERT(controls.displayedPlaying, "another controller's report is not ours");

    // A press here shows at once; a report that disagrees is an earlier
    // state still settling, the matching one ends the wait, and after that
    // a media key shows at once again.
    [controls togglePlayPause];
    YTMU_ASSERT(!controls.displayedPlaying, "the press shows the pause");
    YTMULyricsNoteAppPlaying(nowPlaying, YES);
    YTMU_ASSERT(!controls.displayedPlaying, "a report from before the press does not flip it back");
    YTMULyricsNoteAppPlaying(nowPlaying, NO);
    nowPlaying.playingState = NO;
    nowPlaying.playingState = YES;
    YTMULyricsNoteAppPlaying(nowPlaying, YES);
    YTMU_ASSERT(controls.displayedPlaying, "once the app caught up, the next report shows at once");
}

// The app's own play button, wired the way the app does it when a press
// reaches its remote-command path in the same call.
@interface YTMUWideCommandEchoNowPlaying : YTMUWideLaggingNowPlaying
@end

@implementation YTMUWideCommandEchoNowPlaying
- (void)didTapPlayButton {
    [super didTapPlayButton];
    YTMULyricsNotePlayCommand(YTMULyricsPlayCommandToggle);
}
@end

// A keyboard's play / pause key, Control Center and headphones reach the
// app as a remote command (YTMWatchViewController -handleRemoteControlEvent:)
// well before the player reports the new state: the button shows the command
// at once, and quick presses alternate the way they do on the panel's button.
YTMU_TEST(LyricsWide_controls_mediaKeyCommandsShowAtOnce) {
    YTMUWideLaggingNowPlaying *nowPlaying = [[YTMUWideLaggingNowPlaying alloc] init];
    nowPlaying.playingState = YES;
    YTMULyricsNowPlayingControlsView *controls = [[YTMULyricsNowPlayingControlsView alloc] initWithFrame:CGRectMake(0, 0, 400, 150)];
    controls.transportTarget = nowPlaying;
    [controls refresh];
    YTMU_ASSERT(controls.displayedPlaying, "playing at start");

    NSMutableString *shown = [NSMutableString string];
    for (int press = 0; press < 4; press++) {
        YTMULyricsNotePlayCommand(YTMULyricsPlayCommandToggle);
        [controls refresh];   // -isPlaying still says playing: must not win
        [shown appendString:controls.displayedPlaying ? @"P" : @"-"];
    }
    YTMU_ASSERT_EQ_STR(shown, @"-P-P");
    YTMU_ASSERT_EQ_INT(nowPlaying.playTaps, 0);   // shown, not sent: the app acts on it itself

    YTMULyricsNotePlayCommand(YTMULyricsPlayCommandPause);
    YTMU_ASSERT(!controls.displayedPlaying, "pause");
    YTMULyricsNotePlayCommand(YTMULyricsPlayCommandPause);
    YTMU_ASSERT(!controls.displayedPlaying, "a second pause stays paused");
    YTMULyricsNoteAppPlaying(nowPlaying, YES);
    YTMU_ASSERT(!controls.displayedPlaying, "a report from before the command does not flip it back");
    YTMULyricsNotePlayCommand(YTMULyricsPlayCommandPlay);
    YTMU_ASSERT(controls.displayedPlaying, "play");

    // The panel's own press, echoed back as a command in the same call,
    // flips the button once, not twice.
    YTMUWideCommandEchoNowPlaying *echo = [[YTMUWideCommandEchoNowPlaying alloc] init];
    echo.playingState = YES;
    YTMULyricsNowPlayingControlsView *echoed = [[YTMULyricsNowPlayingControlsView alloc] initWithFrame:CGRectMake(0, 0, 400, 150)];
    echoed.transportTarget = echo;
    [echoed refresh];
    [echoed togglePlayPause];
    YTMU_ASSERT(!echoed.displayedPlaying, "one press, one pause");
    YTMU_ASSERT_EQ_INT(echo.playTaps, 1);

    // Nothing to drive: a command is ignored.
    YTMULyricsNowPlayingControlsView *idle = [[YTMULyricsNowPlayingControlsView alloc] initWithFrame:CGRectMake(0, 0, 400, 150)];
    YTMU_ASSERT_NO_THROW(YTMULyricsNotePlayCommand(YTMULyricsPlayCommandToggle));
    YTMU_ASSERT(!idle.displayedPlaying, "no target: nothing shown");
}

// The system's volume notification, read the way the panel reads it.
YTMU_TEST(LyricsWide_controls_systemVolumeNotificationIsRead) {
    YTMU_ASSERT(fabsf(YTMULyricsMediaVolumeFromSystemNotification((@{@"Volume": @0.8f, @"AudioCategory": @"Audio/Video"})) - 0.8f) < 0.001f, "iOS 15+ keys");
    YTMU_ASSERT(fabsf(YTMULyricsMediaVolumeFromSystemNotification((@{@"AVSystemController_AudioVolumeNotificationParameter": @0.25f,
                                                                      @"AVSystemController_AudioCategoryNotificationParameter": @"Audio/Video"})) - 0.25f) < 0.001f, "older keys");
    YTMU_ASSERT(fabsf(YTMULyricsMediaVolumeFromSystemNotification(@{@"Volume": @0.5f}) - 0.5f) < 0.001f, "no category given: taken");
    YTMU_ASSERT(YTMULyricsMediaVolumeFromSystemNotification((@{@"Volume": @0.5f, @"AudioCategory": @"Ringtone"})) < 0.0f, "the ringer volume is not the music's");
    YTMU_ASSERT(YTMULyricsMediaVolumeFromSystemNotification(@{@"Volume": @1.5f}) < 0.0f, "out of range");
    YTMU_ASSERT(YTMULyricsMediaVolumeFromSystemNotification(@{@"Volume": @"loud"}) < 0.0f, "not a number");
    YTMU_ASSERT(YTMULyricsMediaVolumeFromSystemNotification(nil) < 0.0f, "nothing");
}

// Paused, AVAudioSession's outputVolume stops following the hardware;
// MPVolumeView's slider does not. A change made in Control Center must show.
YTMU_TEST(LyricsWide_controls_volumeFollowsTheSystemWhilePaused) {
    if (!NSClassFromString(@"MPVolumeView")) return;
    YTMULyricsNowPlayingControlsView *controls = [[YTMULyricsNowPlayingControlsView alloc] initWithFrame:CGRectMake(0, 0, 400, 150)];
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 500, 300)];
    window.hidden = NO;
    [window addSubview:controls];
    YTMU_ASSERT(controls.volumeView != nil, "volume view while on screen");
    // Stand in for MPVolumeView's own slider (the system's volume).
    UISlider *system = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 200, 24)];
    [controls.volumeView addSubview:system];
    YTMUSafeSetValueForKey(controls, @"systemVolumeSlider", system);
    system.value = 0.30f;
    [controls refresh];
    YTMU_ASSERT(fabsf(controls.volumeSlider.value - 0.30f) < 0.001f, "opens at the system volume");
    system.value = 0.80f;   // Control Center, paused: outputVolume stays put
    [controls refresh];
    YTMU_ASSERT(fabsf(controls.volumeSlider.value - 0.80f) < 0.001f, "the bar follows");
    controls.volumeSlider.value = 0.45f;
    [controls.volumeSlider sendActionsForControlEvents:UIControlEventValueChanged];
    YTMU_ASSERT(fabsf(system.value - 0.45f) < 0.001f, "the bar sets the system volume");
    [controls refresh];
    YTMU_ASSERT(fabsf(controls.volumeSlider.value - 0.45f) < 0.001f, "and stays where it was put");
    system.value = 0.10f;
    [controls refresh];
    YTMU_ASSERT(fabsf(controls.volumeSlider.value - 0.10f) < 0.001f, "and still follows afterwards");

    // The volume keys: the system's notification moves the bar at once,
    // and the slower readings catching up do not drag it back meanwhile.
    [[NSNotificationCenter defaultCenter] postNotificationName:@"SystemVolumeDidChange" object:nil
                                                      userInfo:@{@"Volume": @0.70f, @"AudioCategory": @"Audio/Video"}];
    YTMU_ASSERT(YTMUTestWaitUntil(1.0, ^BOOL{ return fabsf(controls.volumeSlider.value - 0.70f) < 0.001f; }), "the key press shows at once");
    system.value = 0.40f;   // a reading from before the press, arriving late
    [controls refresh];
    YTMU_ASSERT(fabsf(controls.volumeSlider.value - 0.70f) < 0.001f, "a late reading does not pull the bar back");
    [[NSNotificationCenter defaultCenter] postNotificationName:@"SystemVolumeDidChange" object:nil
                                                      userInfo:@{@"Volume": @0.05f, @"AudioCategory": @"Ringtone"}];
    YTMUTestWaitUntil(0.2, ^BOOL{ return NO; });
    YTMU_ASSERT(fabsf(controls.volumeSlider.value - 0.70f) < 0.001f, "the ringer's volume is not shown");
    [[NSNotificationCenter defaultCenter] postNotificationName:@"AVSystemController_SystemVolumeDidChangeNotification" object:nil
                                                      userInfo:@{@"AVSystemController_AudioVolumeNotificationParameter": @0.60f,
                                                                 @"AVSystemController_AudioCategoryNotificationParameter": @"Audio/Video"}];
    YTMU_ASSERT(YTMUTestWaitUntil(1.0, ^BOOL{ return fabsf(controls.volumeSlider.value - 0.60f) < 0.001f; }), "older systems' notification too");
    // Once the hold is over, the readings lead again.
    system.value = 0.20f;
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ [controls refresh]; return fabsf(controls.volumeSlider.value - 0.20f) < 0.001f; }), "readings lead after the hold");
    // Dragging the bar is not held back by a recent key press.
    [[NSNotificationCenter defaultCenter] postNotificationName:@"SystemVolumeDidChange" object:nil
                                                      userInfo:@{@"Volume": @0.90f, @"AudioCategory": @"Audio/Video"}];
    YTMU_ASSERT(YTMUTestWaitUntil(1.0, ^BOOL{ return fabsf(controls.volumeSlider.value - 0.90f) < 0.001f; }), "key press");
    controls.volumeSlider.value = 0.35f;
    [controls.volumeSlider sendActionsForControlEvents:UIControlEventValueChanged];
    YTMU_ASSERT(fabsf(system.value - 0.35f) < 0.001f, "the bar sets the system volume right after a key press");
    system.value = 0.15f;
    [controls refresh];
    YTMU_ASSERT(fabsf(controls.volumeSlider.value - 0.15f) < 0.001f, "and the hold ended with the drag");

    [controls removeFromSuperview];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"SystemVolumeDidChange" object:nil
                                                      userInfo:@{@"Volume": @0.99f, @"AudioCategory": @"Audio/Video"}];
    YTMUTestWaitUntil(0.2, ^BOOL{ return NO; });
    YTMU_ASSERT(fabsf(controls.volumeSlider.value - 0.15f) < 0.001f, "off screen: no longer listening");
    window.hidden = YES;
}

YTMU_TEST(LyricsWide_controls_volumeSliderOnlyExistsWhileShown) {
    YTMULyricsNowPlayingControlsView *controls = [[YTMULyricsNowPlayingControlsView alloc] initWithFrame:CGRectMake(0, 0, 400, 150)];
    YTMU_ASSERT(controls.volumeView == nil, "no system volume view off screen");
    if (!NSClassFromString(@"MPVolumeView")) return;
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 500, 300)];
    window.hidden = NO;
    [window addSubview:controls];
    YTMU_ASSERT(controls.volumeView != nil && controls.volumeView.superview == controls, "volume view while on screen");
    controls.hidden = YES;
    YTMU_ASSERT(controls.volumeView == nil, "hidden controls drop the volume view");
    controls.hidden = NO;
    controls.showsVolume = NO;
    YTMU_ASSERT(controls.volumeView == nil, "volume switched off");
    controls.showsVolume = YES;
    YTMU_ASSERT(controls.volumeView != nil, "and back");
    [controls removeFromSuperview];
    YTMU_ASSERT(controls.volumeView == nil, "off window drops it");
    window.hidden = YES;
}

YTMU_TEST(LyricsWide_controls_withoutATarget_orWithAChangedOne_doNothingSafely) {
    YTMULyricsNowPlayingControlsView *controls = [[YTMULyricsNowPlayingControlsView alloc] initWithFrame:CGRectMake(0, 0, 400, 150)];
    YTMU_ASSERT_NO_THROW([controls refresh]);
    YTMU_ASSERT(!controls.playButton.enabled && !controls.nextButton.enabled, "nothing to drive: disabled");
    YTMU_ASSERT_NO_THROW([controls togglePlayPause]);
    YTMU_ASSERT_NO_THROW([controls seekBySeconds:5]);

    YTMUWideOddNowPlaying *odd = [[YTMUWideOddNowPlaying alloc] init];
    controls.transportTarget = odd;
    YTMU_ASSERT_NO_THROW([controls refresh]);
    YTMU_ASSERT(!controls.playButton.enabled, "no didTapPlayButton: play disabled");
}

YTMU_TEST(LyricsWide_controls_mirrorYouTubeMusicsShuffleRepeatButtons) {
    YTMUWideFakeNowPlayingController *app = [[YTMUWideFakeNowPlayingController alloc] init];
    YTMULyricsNowPlayingControlsView *controls = [[YTMULyricsNowPlayingControlsView alloc] initWithFrame:CGRectMake(0, 0, 400, 190)];
    controls.transportTarget = app;
    [controls refresh];
    YTMU_ASSERT(controls.shuffleButton.hidden, "an unloaded now-playing screen is not loaded just to look");
    [app loadViewIfNeeded];
    [controls refresh];
    [controls layoutIfNeeded];
    YTMU_ASSERT(!controls.shuffleButton.hidden && !controls.repeatButton.hidden, "shuffle and repeat appear");
    YTMU_ASSERT([controls.shuffleButton imageForState:UIControlStateNormal] == app.shuffleOffImage, "shuffle shows the app's own image");
    YTMU_ASSERT_EQ_STR(controls.shuffleButton.accessibilityLabel, @"App shuffle");
    YTMU_ASSERT(CGRectGetMinX(controls.shuffleButton.frame) < CGRectGetMinX(controls.previousButton.frame) &&
                CGRectGetMaxX(controls.repeatButton.frame) > CGRectGetMaxX(controls.nextButton.frame), "shuffle and repeat at the row's ends");
    YTMU_ASSERT(controls.shuffleIndicator.hidden && controls.repeatIndicator.hidden, "both off: no dots");

    [controls.shuffleButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    YTMU_ASSERT_EQ_INT(app.shuffleTaps, 1);
    YTMU_ASSERT([controls.shuffleButton imageForState:UIControlStateNormal] == app.shuffleOnImage, "the new state shows at once");
    // YouTube Music marks "on" with a dot under the icon, not a new image.
    YTMU_ASSERT(!controls.shuffleIndicator.hidden && controls.shuffleIndicator.alpha > 0.5, "shuffle on: a dot under it");
    YTMU_ASSERT(controls.shuffleIndicator.superview == controls &&
                fabs(controls.shuffleIndicator.center.x - CGRectGetMidX(controls.shuffleButton.frame)) < 0.5 &&
                controls.shuffleIndicator.center.y > CGRectGetMidY(controls.shuffleButton.frame) &&
                controls.shuffleIndicator.bounds.size.width <= 6.0, "a small dot centred under the icon");
    YTMU_ASSERT(controls.repeatIndicator.hidden, "repeat still off");

    // The loop button has no target-action: the controller's own selector.
    [controls cycleRepeat];
    [controls cycleRepeat];
    YTMU_ASSERT_EQ_INT(app.loopTaps, 2);
    YTMU_ASSERT([controls.repeatButton imageForState:UIControlStateNormal] == app.loopOneImage, "repeat-one shows the app's repeat-one image");
    YTMU_ASSERT(!controls.repeatIndicator.hidden, "repeat on: its dot too");
    [controls cycleRepeat];
    YTMU_ASSERT(controls.repeatIndicator.hidden, "repeat off again: the dot goes");
    [controls toggleShuffle];
    YTMU_ASSERT(controls.shuffleIndicator.hidden, "shuffle off: the dot goes");

    app.npView.playerControlsView.loopButton.hidden = YES;
    app.shuffleHidden = YES;
    [controls refresh];
    YTMU_ASSERT(controls.repeatButton.hidden && controls.shuffleButton.hidden, "hidden in the app, hidden here");
}

YTMU_TEST(LyricsWide_scrubber_dragsRelatively_andCommitsOnce) {
    YTMULyricsScrubber *bar = [[YTMULyricsScrubber alloc] initWithFrame:CGRectMake(0, 0, 200, 22)];
    bar.maximumValue = 100;
    bar.value = 25;
    YTMU_ASSERT(fabs(CGRectGetWidth(bar.fillFrame) - 50) < 0.6, "fill follows the value (%.1f)", CGRectGetWidth(bar.fillFrame));
    YTMU_ASSERT(bar.fillFrame.size.height <= 6.5, "thin when idle");
    bar.value = 500;
    YTMU_ASSERT(bar.value == 100, "clamped to the maximum");
    bar.value = -3;
    YTMU_ASSERT(bar.value == 0, "clamped to the minimum");
    YTMU_ASSERT(bar.accessibilityTraits & UIAccessibilityTraitAdjustable, "VoiceOver can adjust it");
    __block NSUInteger commits = 0;
    __block NSUInteger changes = 0;
    UIAction *commit = [UIAction actionWithHandler:^(__kindof UIAction *action) { commits++; }];
    UIAction *change = [UIAction actionWithHandler:^(__kindof UIAction *action) { changes++; }];
    [bar addAction:commit forControlEvents:UIControlEventPrimaryActionTriggered];
    [bar addAction:change forControlEvents:UIControlEventValueChanged];
    [bar accessibilityIncrement];
    YTMU_ASSERT(fabs(bar.value - 5) < 0.01 && commits == 1 && changes == 1, "a VoiceOver step moves 5%% and commits once");
    [bar accessibilityDecrement];
    YTMU_ASSERT(bar.value == 0, "and back");
}

YTMU_TEST(LyricsWide_controls_progressBarSeeksOnRelease) {
    YTMUWideFakePlayer *player = [[YTMUWideFakePlayer alloc] init];
    player.mediaTime = 10;
    player.totalTime = 100;
    YTMULyricsNowPlayingControlsView *controls = [[YTMULyricsNowPlayingControlsView alloc] initWithFrame:CGRectMake(0, 0, 400, 190)];
    controls.playerViewController = (id)player;
    [controls refresh];
    YTMU_ASSERT([controls.progressSlider isKindOfClass:[YTMULyricsScrubber class]], "Apple-style bar, not a UISlider");
    controls.progressSlider.value = 40;
    [controls.progressSlider sendActionsForControlEvents:UIControlEventValueChanged];
    YTMU_ASSERT_EQ_STR(controls.elapsedLabel.text, @"0:40");
    YTMU_ASSERT_EQ_INT(player.seekCount, 0);
    [controls.progressSlider sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
    YTMU_ASSERT(player.seekCount == 1 && fabs(player.lastSeek - 40) < 0.01, "one seek on release");
}

#pragma mark - Synced view styling

YTMU_TEST(LyricsWide_syncedView_scalesAlignsAndFadesForLargeLayouts) {
    WideSettings(nil);
    WideInstall(YTMUTestSyncedResult(@"S", @"Wide Song", @"Artist", 12));
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 800, 900)];
    window.hidden = NO;
    YTMUSyncedLyricsView *view = [[YTMUSyncedLyricsView alloc] initWithFrame:CGRectMake(0, 0, 600, 700)];
    [window addSubview:view];
    view.hidden = NO;
    view.fontScale = 1.3;
    view.lineAlignment = NSTextAlignmentCenter;
    view.followAnchor = 0.42;
    view.fadesEdges = YES;
    [view reloadFromManager];
    [view layoutIfNeeded];
    WideSpin(0.2);

    YTMU_ASSERT(fabs(view.effectiveFontSize - 28.5) < 0.01, "22 pt × 1.3 rounds to 28.5, got %.2f", view.effectiveFontSize);
    NSArray *lines = [view valueForKey:@"lineViews"];
    YTMU_ASSERT_EQ_INT(lines.count, 12);
    UILabel *main = [lines[3] valueForKey:@"mainLabel"];
    YTMU_ASSERT(fabs(main.font.pointSize - 28.5) < 0.01, "lines use the scaled size, got %.2f", main.font.pointSize);
    NSParagraphStyle *paragraph = [main.attributedText attribute:NSParagraphStyleAttributeName atIndex:0 effectiveRange:NULL];
    YTMU_ASSERT_EQ_INT(paragraph.alignment, NSTextAlignmentCenter);
    UIScrollView *scroll = [view valueForKey:@"scrollView"];
    YTMU_ASSERT(view.layer.mask != nil, "edges fade");
    YTMU_ASSERT(scroll.contentInset.top > 100 && scroll.contentInset.bottom > 100, "first and last lines can reach the anchor");

    view.fadesEdges = NO;
    view.fontScale = 1.0;
    view.lineAlignment = NSTextAlignmentNatural;
    [view reloadFromManager];
    [view layoutIfNeeded];
    YTMU_ASSERT(view.layer.mask == nil, "no fade on the phone");
    YTMU_ASSERT(UIEdgeInsetsEqualToEdgeInsets(scroll.contentInset, UIEdgeInsetsZero), "no extra insets on the phone");
    main = [[view valueForKey:@"lineViews"][3] valueForKey:@"mainLabel"];
    YTMU_ASSERT(fabs(main.font.pointSize - 22) < 0.01, "back to the user's size");
    YTMU_ASSERT(!(main.font.fontDescriptor.symbolicTraits & UIFontDescriptorTraitBold), "phone: other lines regular");
    view.boldLines = YES;
    [view reloadFromManager];
    main = [[view valueForKey:@"lineViews"][7] valueForKey:@"mainLabel"];
    YTMU_ASSERT(main.font.fontDescriptor.symbolicTraits & UIFontDescriptorTraitBold, "large layouts: every line bold");
    [view removeFromSuperview];
    window.hidden = YES;
}

#pragma mark - The panel

YTMU_TEST(LyricsWide_panel_landscapeIPad_usesWideLayout) {
    WideSettings(nil);
    WideInstall(YTMUTestSyncedResult(@"S", @"Wide Song", @"Artist", 10));
    UIWindow *window = nil;
    YTMULyricsPanelViewController *vc = WideMakePanel(CGSizeMake(1194, 834), &window, nil, nil);
    YTMULyricsTabOverlayView *overlay = vc.lyricsOverlayView;
    YTMU_ASSERT(CGSizeEqualToSize(overlay.bounds.size, CGSizeMake(1194, 834)), "overlay fills the panel: %@", NSStringFromCGSize(overlay.bounds.size));
    YTMU_ASSERT_EQ_INT(overlay.layoutMode, YTMULyricsPanelLayoutModeWide);
    YTMULyricsWideLayoutSpec *spec = overlay.currentSpec;
    YTMU_ASSERT(spec != nil, "a spec for the wide layout");
    YTMU_ASSERT(CGRectEqualToRect(overlay.artworkImageView.frame, spec.artworkFrame), "cover where the spec says: %@ vs %@", NSStringFromCGRect(overlay.artworkImageView.frame), NSStringFromCGRect(spec.artworkFrame));
    YTMU_ASSERT(CGRectEqualToRect(CGRectIntegral(spec.artworkFrame), spec.artworkFrame), "cover on whole points: %@", NSStringFromCGRect(spec.artworkFrame));
    YTMU_ASSERT(CGRectEqualToRect(overlay.syncedLyricsView.frame, spec.lyricsFrame), "lyrics where the spec says");
    YTMU_ASSERT(CGRectGetMaxX(overlay.artworkImageView.frame) < CGRectGetMinX(overlay.syncedLyricsView.frame), "cover left, lyrics right");
    YTMU_ASSERT(!overlay.controlsView.hidden, "player controls on by default");
    YTMU_ASSERT(!overlay.sourceChipButton.hidden && !overlay.textSizeChipButton.hidden && !overlay.translateButton.hidden, "tool buttons shown");
    YTMU_ASSERT(!overlay.immersiveButton.hidden && !overlay.grabberButton.hidden, "lyrics-only toggle and grabber shown");
    YTMU_ASSERT(vc.closeButton.hidden, "no X in the large layout: the grabber closes");
    YTMU_ASSERT(CGRectEqualToRect(overlay.translateButton.frame, spec.toolButtonFrames[2].CGRectValue), "tools where the spec says");
    YTMU_ASSERT(CGRectEqualToRect(overlay.menuButton.frame, spec.menuButtonFrame), "⋯ in the title row");
    YTMU_ASSERT_EQ_INT(overlay.nowPlayingTitleLabel.textAlignment, NSTextAlignmentLeft);
    YTMU_ASSERT(overlay.queueButton.hidden, "no queue to show: no queue button");
    YTMU_ASSERT(overlay.syncedLyricsView.boldLines, "Apple-style bold lines");
    YTMU_ASSERT(fabs(overlay.syncedLyricsView.followAnchor - 0.34) < 0.001, "current line reads a third of the way down");
    YTMU_ASSERT(overlay.headerSeparatorView.hidden, "no phone header rule");
    YTMU_ASSERT(!overlay.backgroundImageView.hidden, "album-art background by default");
    YTMU_ASSERT(fabs(overlay.syncedLyricsView.fontScale - 1.5) < 0.01, "wide lyrics are bigger");
    YTMU_ASSERT_EQ_INT(overlay.syncedLyricsView.lineAlignment, NSTextAlignmentLeft);
    YTMU_ASSERT(overlay.syncedLyricsView.fadesEdges, "edges fade on the iPad");
    YTMU_ASSERT(vc.prefersHomeIndicatorAutoHidden, "home indicator hides in the large layout");
    YTMU_ASSERT(!overlay.syncedLyricsView.hidden, "synced lyrics visible");
    YTMU_ASSERT_EQ_INT([[overlay.syncedLyricsView valueForKey:@"lineViews"] count], 10);
    WideTearDown(window);
}

YTMU_TEST(LyricsWide_panel_portraitIPad_usesTallLayout_phoneUsesThePhoneLayout) {
    WideSettings(nil);
    WideInstall(YTMUTestSyncedResult(@"S", @"Tall Song", @"Artist", 6));
    UIWindow *window = nil;
    YTMULyricsPanelViewController *vc = WideMakePanel(CGSizeMake(834, 1194), &window, nil, nil);
    YTMU_ASSERT_EQ_INT(vc.lyricsOverlayView.layoutMode, YTMULyricsPanelLayoutModeTall);
    YTMU_ASSERT(CGRectGetMinY(vc.lyricsOverlayView.syncedLyricsView.frame) > CGRectGetMaxY(vc.lyricsOverlayView.artworkImageView.frame), "lyrics under the cover");
    WideTearDown(window);

    vc = WideMakePanel(CGSizeMake(390, 844), &window, nil, nil);
    YTMULyricsTabOverlayView *overlay = vc.lyricsOverlayView;
    YTMU_ASSERT_EQ_INT(overlay.layoutMode, YTMULyricsPanelLayoutModePhone);
    YTMULyricsWideLayoutSpec *spec = overlay.currentSpec;
    YTMU_ASSERT(spec != nil, "a spec on the phone");
    YTMU_ASSERT(!overlay.controlsView.hidden && !overlay.sourceChipButton.hidden && !overlay.textSizeChipButton.hidden && !overlay.translateButton.hidden &&
                !overlay.grabberButton.hidden, "player, tools and grabber on the phone");
    YTMU_ASSERT(overlay.immersiveButton.hidden, "no lyrics-only toggle: the player puts itself away");
    YTMU_ASSERT(vc.closeButton.hidden, "no X: the grabber closes, as on the iPad");
    YTMU_ASSERT(overlay.syncedLyricsView.boldLines && overlay.syncedLyricsView.fadesEdges, "Apple-style lines");
    YTMU_ASSERT(fabs(overlay.syncedLyricsView.fontScale - 1.18) < 0.01, "a little bigger than before");
    YTMU_ASSERT(overlay.headerSeparatorView.hidden, "no header rule");
    YTMU_ASSERT(!overlay.controlsView.showsVolume && overlay.controlsView.volumeView == nil, "no volume bar: a phone has buttons for that");
    YTMU_ASSERT(!overlay.controlsView.showsRoute, "AirPlay sits among the tools, not under the player");
    YTMU_ASSERT(fabs(overlay.controlsView.preferredHeight - [YTMULyricsNowPlayingControlsView preferredHeightShowingVolume:NO showingRoute:NO]) < 0.5,
                "the player is the bar and the transport row");
    YTMU_ASSERT(!overlay.backgroundImageView.hidden, "the cover's backdrop, as on the iPad");
    YTMU_ASSERT(CGRectEqualToRect(overlay.artworkImageView.frame, spec.artworkFrame) && overlay.artworkImageView.frame.size.width == 52, "a 52 pt cover in the header");
    YTMU_ASSERT(overlay.artworkShadowView.hidden, "no shadow under the small cover");
    YTMU_ASSERT(CGRectEqualToRect(overlay.syncedLyricsView.frame, spec.lyricsFrame) && CGRectEqualToRect(overlay.controlsView.frame, spec.controlsFrame), "where the spec says");
    YTMU_ASSERT(CGRectGetMaxY(overlay.syncedLyricsView.frame) < CGRectGetMinY(overlay.controlsView.frame), "lyrics above the player");
    CGFloat rowY = CGRectGetMidY(spec.toolRowFrame);
    for (UIButton *tool in @[overlay.sourceChipButton, overlay.textSizeChipButton, overlay.translateButton]) {
        YTMU_ASSERT(fabs(CGRectGetMidY(tool.frame) - rowY) < 0.5 && CGRectGetMinY(tool.frame) > CGRectGetMaxY(overlay.controlsView.frame), "tools in the row under the player: %@", NSStringFromCGRect(tool.frame));
    }
    YTMU_ASSERT(CGRectGetMinX(overlay.sourceChipButton.frame) == CGRectGetMinX(spec.toolRowFrame), "the row starts at the margin");
    YTMU_ASSERT(overlay.queueButton.hidden, "no queue: no queue button");
    UIView *lastTool = overlay.routeButtonView ?: overlay.translateButton;
    YTMU_ASSERT(fabs(CGRectGetMaxX(lastTool.frame) - CGRectGetMaxX(spec.toolRowFrame)) < 0.5, "the buttons shown are spread edge to edge: %@ in %@",
                NSStringFromCGRect(lastTool.frame), NSStringFromCGRect(spec.toolRowFrame));
    YTMU_ASSERT(!vc.prefersHomeIndicatorAutoHidden, "home indicator stays on an upright phone");
    YTMU_ASSERT(!overlay.playerHidden, "the player shows first");

    // On its side: the small wide layout.
    WideSetPanelSize(window, vc, CGSizeMake(844, 390));
    WideSpin(0.2);
    YTMU_ASSERT_EQ_INT(overlay.layoutMode, YTMULyricsPanelLayoutModePhoneWide);
    spec = overlay.currentSpec;
    YTMU_ASSERT(CGRectGetMaxX(overlay.artworkImageView.frame) < CGRectGetMinX(overlay.syncedLyricsView.frame), "cover left, lyrics right");
    YTMU_ASSERT(!overlay.controlsView.hidden && CGRectEqualToRect(overlay.controlsView.frame, spec.controlsFrame), "the player under the cover");
    YTMU_ASSERT(!overlay.immersiveButton.hidden, "lyrics-only toggle, as on the iPad");
    YTMU_ASSERT(CGRectEqualToRect(overlay.translateButton.frame, spec.toolButtonFrames[2].CGRectValue), "tools stacked on the right");
    YTMU_ASSERT(overlay.artworkImageView.frame.size.width >= 120, "a real cover: %.0f", overlay.artworkImageView.frame.size.width);
    YTMU_ASSERT(vc.prefersHomeIndicatorAutoHidden, "home indicator hides on a phone on its side");
    WideTearDown(window);
}

YTMU_TEST(LyricsWide_tabOverlay_neverGoesWide) {
    WideSettings(nil);
    WideInstall(YTMUTestPlainResult(@"P", @"Plain Song", @"Artist", 6));
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 1194, 834)];
    window.hidden = NO;
    YTMULyricsTabOverlayView *overlay = [[YTMULyricsTabOverlayView alloc] initWithFrame:CGRectMake(0, 0, 1194, 834)];
    [window addSubview:overlay];
    [overlay layoutIfNeeded];
    [overlay ytmu_renderTabOverlay];
    WideSpin(0.1);
    YTMU_ASSERT_EQ_INT(overlay.layoutMode, YTMULyricsPanelLayoutModeCompact);
    YTMU_ASSERT(overlay.controlsView.hidden, "player tab overlay keeps the phone layout");
    [overlay removeFromSuperview];
    window.hidden = YES;
}

YTMU_TEST(LyricsWide_panel_settingsSwitchLayoutsLive) {
    WideSettings(nil);
    WideInstall(YTMUTestPlainResult(@"P", @"Plain Song", @"Artist", 8));
    UIWindow *window = nil;
    YTMULyricsPanelViewController *vc = WideMakePanel(CGSizeMake(1194, 834), &window, nil, nil);
    YTMULyricsTabOverlayView *overlay = vc.lyricsOverlayView;
    YTMU_ASSERT_EQ_INT(overlay.layoutMode, YTMULyricsPanelLayoutModeWide);
    NSParagraphStyle *paragraph = [overlay.lyricsTextView.attributedText attribute:NSParagraphStyleAttributeName atIndex:0 effectiveRange:NULL];
    YTMU_ASSERT_EQ_INT(paragraph.alignment, NSTextAlignmentLeft);

    YTMULyricsPageSetSetting(YTMULyricsWideAlignmentKey, @"center");
    WideSpin(0.1);
    paragraph = [overlay.lyricsTextView.attributedText attribute:NSParagraphStyleAttributeName atIndex:0 effectiveRange:NULL];
    YTMU_ASSERT_EQ_INT(paragraph.alignment, NSTextAlignmentCenter);
    YTMULyricsPageSetSetting(YTMULyricsWideAlignmentKey, @"left");
    WideSpin(0.1);

    YTMULyricsPageSetSetting(YTMULyricsWideControlsKey, @NO);
    WideSpin(0.6);
    YTMU_ASSERT(overlay.controlsView.hidden, "controls switch hides the player");
    YTMU_ASSERT(CGRectIsEmpty(overlay.currentSpec.controlsFrame), "and frees its space");

    [overlay ytmu_toggleImmersive];
    WideSpin(0.6);
    YTMU_ASSERT(overlay.currentSpec.immersive, "tapping the cover goes lyrics-only");
    YTMU_ASSERT(!overlay.sourceChipButton.hidden && !overlay.immersiveButton.hidden, "tools stay in lyrics-only mode");
    YTMU_ASSERT(overlay.artworkImageView.frame.size.width == 46, "cover shrinks to the header");
    CGFloat titleText = MAX([overlay.nowPlayingTitleLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 40)].width,
                            [overlay.nowPlayingArtistLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 40)].width);
    YTMU_ASSERT(CGRectGetMinX(overlay.menuButton.frame) <= CGRectGetMinX(overlay.nowPlayingTitleLabel.frame) + ceil(titleText) + 10.0 + 0.5 &&
                CGRectGetMinX(overlay.menuButton.frame) <= CGRectGetMinX(overlay.currentSpec.menuButtonFrame),
                "the ⋯ sits right after the title, not across the header: %@ title %@",
                NSStringFromCGRect(overlay.menuButton.frame), NSStringFromCGRect(overlay.nowPlayingTitleLabel.frame));
    [overlay ytmu_toggleImmersive];
    WideSpin(0.6);
    YTMU_ASSERT(!overlay.currentSpec.immersive && overlay.artworkImageView.frame.size.width > 200, "and back");

    YTMULyricsPageSetSetting(YTMULyricsWideBackgroundKey, @"solid");
    WideSpin(0.1);
    YTMU_ASSERT(overlay.backgroundImageView.hidden, "plain background hides the artwork backdrop");
    YTMULyricsPageSetSetting(YTMULyricsWideBackgroundKey, @"animated");
    WideSpin(0.1);
    YTMU_ASSERT(!overlay.backgroundImageView.hidden, "animated background shows the backdrop");
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        YTMU_ASSERT([overlay.backgroundImageView.layer animationForKey:@"ytmu.backdropDrift"] != nil, "and drifts");
    }
    YTMULyricsPageSetSetting(YTMULyricsWideBackgroundKey, @"artwork");
    WideSpin(0.1);
    YTMU_ASSERT([overlay.backgroundImageView.layer animationForKey:@"ytmu.backdropDrift"] == nil, "still artwork does not move");

    YTMULyricsPageSetSetting(YTMULyricsWideLayoutKey, @NO);
    WideSpin(0.1);
    YTMU_ASSERT_EQ_INT(overlay.layoutMode, YTMULyricsPanelLayoutModeCompact);
    YTMU_ASSERT(overlay.controlsView.hidden && !overlay.headerSeparatorView.hidden, "turning the large layout off gives the phone layout");
    YTMULyricsPageSetSetting(YTMULyricsWideLayoutKey, @YES);
    WideSpin(0.1);
    YTMU_ASSERT_EQ_INT(overlay.layoutMode, YTMULyricsPanelLayoutModeWide);
    WideTearDown(window);
}

YTMU_TEST(LyricsWide_panel_toolsWork_grabberIsDraggedNotTapped) {
    WideSettings(nil);
    WideInstall(YTMUTestSyncedResult(@"S", @"Tool Song", @"Artist", 6));
    YTMULyricsManager *manager = [YTMULyricsManager sharedManager];
    // Nothing below may reach a real lyrics source.
    [manager setValue:@[] forKey:@"providers"];
    [manager setValue:nil forKey:@"lastSearchInfo"];
    YTMUWideFakeNowPlayingController *app = [[YTMUWideFakeNowPlayingController alloc] init];
    [app loadViewIfNeeded];
    UIWindow *window = nil;
    YTMULyricsPanelViewController *vc = WideMakePanel(CGSizeMake(1194, 834), &window, app, nil);
    YTMULyricsTabOverlayView *overlay = vc.lyricsOverlayView;
    [overlay setNeedsLayout];
    [overlay layoutIfNeeded];
    // Like / dislike are left to YouTube Music's own screen: the title row
    // is the title, the artist and ⋯.
    YTMULyricsWideLayoutSpec *spec = overlay.currentSpec;
    YTMU_ASSERT(CGRectGetMaxX(spec.titleFrame) <= CGRectGetMinX(spec.menuButtonFrame), "title runs up to ⋯");
    for (UIButton *button in WideCollect(overlay, [UIButton class])) {
        if (button.hidden || button.alpha < 0.01) continue;
        YTMU_ASSERT(![button.accessibilityLabel isEqualToString:YTMULyricsPageLocalized(@"LYRICS_LIKE", @"Like")], "no like button any more");
    }

    BOOL translating = YTMULyricsPageBoolDefault(@"lyricsTranslationEnabled", NO);
    [overlay.translateButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    YTMU_ASSERT(YTMULyricsPageBoolDefault(@"lyricsTranslationEnabled", NO) == !translating, "the translate button switches bilingual lyrics");
    YTMU_ASSERT(((overlay.translateButton.accessibilityTraits & UIAccessibilityTraitSelected) != 0) == !translating, "and shows its state");
    [overlay.translateButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    YTMU_ASSERT(YTMULyricsPageBoolDefault(@"lyricsTranslationEnabled", NO) == translating, "and back");

    [overlay.immersiveButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.6);
    YTMU_ASSERT(overlay.currentSpec.immersive, "the bottom-right button goes lyrics-only");
    [overlay.immersiveButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.6);
    YTMU_ASSERT(!overlay.currentSpec.immersive, "and back");

    // The grabber is pulled, not pressed: a tap only nudges the panel.
    YTMU_ASSERT(overlay.closeHandler != nil && overlay.grabberTapHandler != nil, "the panel listens to the grabber");
    YTMU_ASSERT(overlay.dismissPan.enabled, "the large layout can be dragged closed");
    void (^nudge)(void) = overlay.grabberTapHandler;
    __block NSUInteger closes = 0, nudges = 0;
    overlay.closeHandler = ^{ closes++; };
    overlay.grabberTapHandler = ^{ nudges++; };
    [overlay.grabberButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    YTMU_ASSERT(closes == 0 && nudges == 1, "a tap does not close (closes=%lu nudges=%lu)", (unsigned long)closes, (unsigned long)nudges);
    YTMU_ASSERT([overlay.grabberButton accessibilityActivate], "VoiceOver, which cannot drag, can activate it");
    YTMU_ASSERT_EQ_INT(closes, 1);
    YTMU_ASSERT_NO_THROW(nudge());
    WideSpin(0.7);
    YTMU_ASSERT(CGAffineTransformIsIdentity(vc.view.transform), "the nudge settles back");
    WideTearDown(window);
}

@interface YTMULyricsTabOverlayView (YTMUWideTesting)
- (BOOL)ytmu_dismissPanMayStartOnView:(UIView *)view;
@end

// Pulling down from the grabber, the cover or the empty space slides the
// panel down with the finger; let go early and it springs back, far
// enough and it closes.
YTMU_TEST(LyricsWide_panel_dragToClose_followsTheFinger_springsBackOrCloses) {
    WideSettings(nil);
    WideInstall(YTMUTestSyncedResult(@"S", @"Drag Song", @"Artist", 6));
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 1194, 834)];
    UIViewController *root = [[UIViewController alloc] init];
    root.view.backgroundColor = UIColor.blackColor;
    window.rootViewController = root;
    window.hidden = NO;
    YTMULyricsPanelViewController *vc = [[YTMULyricsPanelViewController alloc] init];
    vc.modalPresentationStyle = UIModalPresentationFullScreen;
    [root presentViewController:vc animated:NO completion:nil];
    WideSpin(0.3);
    YTMULyricsTabOverlayView *overlay = vc.lyricsOverlayView;
    YTMU_ASSERT(root.presentedViewController == vc && overlay.layoutMode == YTMULyricsPanelLayoutModeWide, "setup: panel presented wide");

    // Where a drag may start.
    YTMU_ASSERT([overlay ytmu_dismissPanMayStartOnView:overlay], "empty space: yes");
    YTMU_ASSERT([overlay ytmu_dismissPanMayStartOnView:overlay.grabberButton], "the grabber: yes");
    YTMU_ASSERT([overlay ytmu_dismissPanMayStartOnView:overlay.artworkImageView], "the cover: yes");
    YTMU_ASSERT(![overlay ytmu_dismissPanMayStartOnView:overlay.syncedLyricsView], "the lyrics scroll: no");
    YTMU_ASSERT(![overlay ytmu_dismissPanMayStartOnView:overlay.controlsView.progressSlider], "the progress bar drags: no");
    YTMU_ASSERT(![overlay ytmu_dismissPanMayStartOnView:overlay.queueView], "the queue scrolls: no");
    YTMU_ASSERT(![overlay ytmu_dismissPanMayStartOnView:overlay.translateButton], "a button: no");

    [vc ytmu_beginInteractiveDismiss];
    YTMU_ASSERT(vc.interactivelyDismissing, "a drag starts an interactive close");
    // Moved at once, before UIKit has even started the transition.
    [vc ytmu_updateInteractiveDismiss:0.25];
    WideSpin(0.15);
    CALayer *shown = vc.view.layer.presentationLayer ?: vc.view.layer;
    YTMU_ASSERT(shown.frame.origin.y > 100 && shown.frame.origin.y < 320, "the panel follows the finger a quarter down (y=%.0f)", shown.frame.origin.y);
    [vc ytmu_endInteractiveDismissClosing:NO];
    WideSpin(0.9);
    YTMU_ASSERT(root.presentedViewController == vc && !vc.interactivelyDismissing, "let go early: it stays");
    YTMU_ASSERT(fabs(vc.view.frame.origin.y) < 0.5 && vc.view.window == window, "and springs back into place (y=%.1f)", vc.view.frame.origin.y);
    YTMU_ASSERT(vc.view.layer.cornerRadius < 0.5, "with square corners again");

    // A flick: begun, moved and let go before the transition starts.
    [vc ytmu_beginInteractiveDismiss];
    [vc ytmu_updateInteractiveDismiss:0.5];
    [vc ytmu_endInteractiveDismissClosing:YES];
    YTMU_ASSERT(YTMUTestWaitUntil(2.0, ^BOOL{ return root.presentedViewController == nil; }), "pulled far enough: it closes");
    YTMU_ASSERT(root.view.window == window, "YouTube Music's screen is back underneath");
    window.rootViewController = nil;
    window.hidden = YES;
}

YTMU_TEST(LyricsWide_panelSettings_doNotMakeTheManagerFetchAgain) {
    YTMUTestFakeLyricsProvider *provider = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"P1"];
    provider.result = YTMUTestSyncedResult(@"P1", @"Layout Song", @"Artist", 8);
    WideSettings(@{@"lyricsPreferredSource": @"auto", @"lyricsShowInexact": @YES, @"translationProvider": @"google-translate"});
    YTMULyricsManager *manager = [YTMULyricsManager sharedManager];
    [manager clearCurrent];
    [manager setValue:@[provider] forKey:@"providers"];
    YTMULyricsSearchInfo *info = [[YTMULyricsSearchInfo alloc] init];
    info.videoId = [@"layout-" stringByAppendingString:NSUUID.UUID.UUIDString];
    info.title = @"Layout Song";
    info.artist = @"Artist";
    [manager refreshWithInfo:info];
    YTMU_ASSERT(YTMUTestWaitUntil(5.0, ^BOOL{ return manager.state == YTMULyricsFetchStateDone; }), "first fetch");
    WideSpin(0.3);
    NSUInteger searches = provider.searchCount;
    YTMULyricsResult *shown = manager.currentResult;
    for (NSString *key in @[YTMULyricsWideAlignmentKey, YTMULyricsWideBackgroundKey, YTMULyricsWideControlsKey,
                            YTMULyricsWideImmersiveKey, YTMULyricsWideLayoutKey, YTMULyricsKeepScreenOnKey]) {
        YTMULyricsPageSetSetting(key, [key isEqualToString:YTMULyricsWideAlignmentKey] ? @"center" : ([key isEqualToString:YTMULyricsWideBackgroundKey] ? @"solid" : @NO));
    }
    WideSpin(0.5);
    YTMU_ASSERT_EQ_INT(provider.searchCount, searches);
    YTMU_ASSERT(manager.currentResult == shown && manager.state == YTMULyricsFetchStateDone, "lyrics untouched by layout settings");
    [manager setValue:@[] forKey:@"providers"];
    [manager clearCurrent];
}

// The translate button used to make the manager search every provider
// again before translating, which is the second or two the user waited.
// Showing / hiding the translation or the romanization re-dresses the
// lyrics already on screen.
YTMU_TEST(LyricsWide_translationToggle_reusesTheLyricsOnScreen) {
    YTMUTestFakeLyricsProvider *provider = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"P1"];
    NSString *token = [NSUUID.UUID.UUIDString substringToIndex:8];
    provider.result = YTMUTestSyncedResult(@"P1", [@"Toggle Song " stringByAppendingString:token], @"Artist", 8);
    YTMUTestFakeLLM *llm = [[YTMUTestFakeLLM alloc] init];
    llm.translationHandler = ^NSArray<NSString *> *(YTMUTranslationRequest *request, NSError **error) {
        NSMutableArray *out = [NSMutableArray array];
        for (NSString *line in request.lines) [out addObject:[@"T: " stringByAppendingString:line]];
        return out;
    };
    id savedProviders = [[YTMUTranslator sharedTranslator] valueForKey:@"providers"];
    [[YTMUTranslator sharedTranslator] setValue:@{@"fake": llm} forKey:@"providers"];
    WideSettings(@{@"lyricsPreferredSource": @"auto", @"lyricsShowInexact": @YES, @"translationProvider": @"fake",
                   @"translationTargetLang": @"zh-Hans"});
    YTMULyricsManager *manager = [YTMULyricsManager sharedManager];
    [manager clearCurrent];
    [manager setValue:@[provider] forKey:@"providers"];
    [manager refreshWithInfo:YTMUTestInfo([@"toggle-" stringByAppendingString:token], provider.result.title, @"Artist")];
    YTMU_ASSERT(YTMUTestWaitUntil(5.0, ^BOOL{ return manager.state == YTMULyricsFetchStateDone; }), "first fetch");
    WideSpin(0.3);
    NSUInteger searches = provider.searchCount;
    YTMULyricsResult *shown = manager.currentResult;
    YTMU_ASSERT_EQ_INT(manager.translatedLines.count, 0);

    // Switched on with nothing to reuse: translated, not searched again.
    YTMULyricsPageSetSetting(@"lyricsTranslationEnabled", @YES);
    YTMU_ASSERT(YTMUTestWaitUntil(5.0, ^BOOL{ return manager.translatedLines.count == 8; }), "translation arrives");
    YTMU_ASSERT_EQ_STR(manager.translatedLines.firstObject, [@"T: " stringByAppendingString:shown.lineTexts.firstObject]);
    NSUInteger translations = llm.translateCount;

    // Off and on again: both take effect at once, from memory.
    YTMULyricsPageSetSetting(@"lyricsTranslationEnabled", @NO);
    YTMU_ASSERT_EQ_INT(manager.translatedLines.count, 0);
    YTMULyricsPageSetSetting(@"lyricsTranslationEnabled", @YES);
    YTMU_ASSERT_EQ_INT(manager.translatedLines.count, 8);

    YTMULyricsPageSetSetting(@"lyricsRomanization", @YES);
    YTMULyricsPageSetSetting(@"lyricsRomanization", @NO);
    WideSpin(0.5);
    YTMU_ASSERT_EQ_INT(provider.searchCount, searches);
    YTMU_ASSERT_EQ_INT(llm.translateCount, translations);
    YTMU_ASSERT(manager.currentResult.lineTexts.count == 8 && manager.state == YTMULyricsFetchStateDone, "same lyrics still on screen");
    [manager setValue:@[] forKey:@"providers"];
    [manager clearCurrent];
    [[YTMUTranslator sharedTranslator] setValue:savedProviders forKey:@"providers"];
}

YTMU_TEST(LyricsWide_panel_menuIsACardOnIPad_andASheetOnThePhone) {
    WideSettings(nil);
    WideInstall(YTMUTestPlainResult(@"P", @"Plain Song", @"Artist", 4));
    UIWindow *window = nil;
    YTMULyricsPanelViewController *vc = WideMakePanel(CGSizeMake(1194, 834), &window, nil, nil);
    YTMULyricsTabOverlayView *overlay = vc.lyricsOverlayView;
    [overlay ytmu_presentLyricsMenu:overlay.menuButton];
    WideSpin(0.3);
    YTMU_ASSERT(overlay.sheetIsCard, "a card on the iPad");
    UIView *sheet = overlay.sheetContentView;
    YTMU_ASSERT(sheet.bounds.size.width <= 420.5, "card width capped, got %.0f", sheet.bounds.size.width);
    YTMU_ASSERT(WideInside(sheet.frame, vc.view.bounds.size), "card inside the panel: %@", NSStringFromCGRect(sheet.frame));
    NSMutableSet *tags = [NSMutableSet set];
    UISwitch *immersiveSwitch = nil;
    for (UISwitch *toggle in WideCollect(sheet, [UISwitch class])) {
        [tags addObject:@(toggle.tag)];
        if (toggle.tag == 6) immersiveSwitch = toggle;
    }
    for (NSNumber *tag in @[@1, @2, @3, @4, @5, @6, @7]) YTMU_ASSERT([tags containsObject:tag], "menu has switch %@", tag);
    UIScrollView *scroll = (UIScrollView *)sheet;
    YTMU_ASSERT([scroll isKindOfClass:[UIScrollView class]] && scroll.contentSize.height >= 52 + 48 * 12, "every row is reachable");
    // Every row is a button; a drag starting on one must still scroll the
    // menu (it did not, so the rows below the card's edge were unreachable).
    UIButton *row = nil;
    for (UIView *view in scroll.subviews) if ([view isKindOfClass:[UIButton class]]) { row = (UIButton *)view; break; }
    YTMU_ASSERT(row != nil && scroll.canCancelContentTouches && [scroll touchesShouldCancelInContentView:row], "a drag on a row scrolls the menu");

    immersiveSwitch.on = YES;
    [immersiveSwitch sendActionsForControlEvents:UIControlEventValueChanged];
    WideSpin(0.6);
    YTMU_ASSERT(YTMULyricsPageBoolDefault(YTMULyricsWideImmersiveKey, NO), "switch writes the setting");
    YTMU_ASSERT(overlay.currentSpec.immersive, "and the layout follows");
    [overlay ytmu_dismissSheet];
    WideSpin(0.3);
    YTMU_ASSERT(overlay.sheetContentView == nil, "dismissed");
    WideTearDown(window);

    WideSettings(nil);
    vc = WideMakePanel(CGSizeMake(390, 844), &window, nil, nil);
    overlay = vc.lyricsOverlayView;
    [overlay ytmu_presentLyricsMenu:overlay.menuButton];
    WideSpin(0.3);
    YTMU_ASSERT(!overlay.sheetIsCard, "a bottom sheet on the phone");
    YTMU_ASSERT(fabs(overlay.sheetContentView.bounds.size.width - vc.view.bounds.size.width) < 0.5, "full width");
    [tags removeAllObjects];
    for (UISwitch *toggle in WideCollect(overlay.sheetContentView, [UISwitch class])) [tags addObject:@(toggle.tag)];
    YTMU_ASSERT(![tags containsObject:@4] && ![tags containsObject:@6], "no large-layout rows on the phone");
    YTMU_ASSERT([tags containsObject:@7], "keep-screen-on is offered everywhere in the panel");
    [overlay ytmu_dismissSheet];
    WideSpin(0.3);
    WideTearDown(window);
}

// The first row button of a sheet (rows are direct subviews; the title bar
// and its back button are not).
static UIButton *WideSheetRow(UIView *sheet, NSUInteger index) {
    NSUInteger seen = 0;
    for (UIView *view in sheet.subviews) {
        if (![view isKindOfClass:[UIButton class]]) continue;
        if (seen++ == index) return (UIButton *)view;
    }
    return nil;
}

YTMU_TEST(LyricsWide_panel_menuPages_goBack_andCardsMove) {
    [YTMULyricsTabOverlayView ytmu_forgetCardPosition];
    WideSettings(nil);
    WideInstall(YTMUTestPlainResult(@"P", @"Plain Song", @"Artist", 4));
    UIWindow *window = nil;
    YTMULyricsPanelViewController *vc = WideMakePanel(CGSizeMake(1194, 834), &window, nil, nil);
    YTMULyricsTabOverlayView *overlay = vc.lyricsOverlayView;
    [overlay ytmu_presentLyricsMenu:overlay.menuButton];
    WideSpin(0.3);
    UIView *menu = overlay.sheetContentView;
    CGRect menuFrame = menu.frame;
    YTMU_ASSERT(overlay.sheetBackButton == nil, "the menu itself has no back button");
    YTMU_ASSERT(overlay.sheetHeaderView != nil && [overlay.sheetHeaderView isDescendantOfView:menu], "a title bar");
    YTMU_ASSERT(menuFrame.size.height >= 52 + 48 * 12 || CGRectGetHeight(menuFrame) >= vc.view.bounds.size.height - 120,
                "the menu uses the height it needs (or the screen's), got %.0f", menuFrame.size.height);

    // The title bar stays at the top while the rows scroll under it.
    UIScrollView *scroll = (UIScrollView *)menu;
    CGFloat maxY = MAX(0.0, scroll.contentSize.height - scroll.bounds.size.height);
    scroll.contentOffset = CGPointMake(0, maxY);
    [scroll layoutIfNeeded];
    YTMU_ASSERT(fabs(overlay.sheetHeaderView.frame.origin.y - scroll.contentOffset.y) < 0.5, "pinned at the top");

    // Source: a page of the menu, in the same place, with a way back.
    [WideSheetRow(menu, 0) sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.4);
    UIView *source = overlay.sheetContentView;
    YTMU_ASSERT(source != menu && source.superview != nil, "a new page");
    YTMU_ASSERT(menu.superview == nil, "the menu made way");
    YTMU_ASSERT(overlay.sheetBackButton != nil && !overlay.sheetBackButton.hidden, "with a back button");
    YTMU_ASSERT_EQ_STR(overlay.sheetBackButton.accessibilityLabel, YTMULyricsPageLocalized(@"LYRICS_BACK", @"Back"));
    YTMU_ASSERT(fabs(source.frame.origin.x - menuFrame.origin.x) < 0.5 && fabs(source.frame.origin.y - menuFrame.origin.y) < 0.5,
                "where the menu was: %@ vs %@", NSStringFromCGRect(source.frame), NSStringFromCGRect(menuFrame));
    YTMU_ASSERT(overlay.sheetBackdropView.superview != nil && overlay.sheetBackdropView.alpha > 0.99, "the dimming stays");

    [overlay.sheetBackButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.4);
    UIView *again = overlay.sheetContentView;
    YTMU_ASSERT(again != source && overlay.sheetBackButton == nil, "back at the menu");
    NSMutableSet *tags = [NSMutableSet set];
    for (UISwitch *toggle in WideCollect(again, [UISwitch class])) [tags addObject:@(toggle.tag)];
    YTMU_ASSERT([tags containsObject:@1] && [tags containsObject:@7], "the whole menu");
    YTMU_ASSERT(fabs([(UIScrollView *)again contentOffset].y - maxY) < 1.0, "scrolled where it was left");
    YTMU_ASSERT(fabs(again.frame.origin.y - menuFrame.origin.y) < 0.5, "and in the same place");

    // Picking a source on the menu's page returns to the menu.
    [(UIScrollView *)again setContentOffset:CGPointZero];
    [WideSheetRow(again, 0) sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.4);
    [WideSheetRow(overlay.sheetContentView, 0) sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.4);
    YTMU_ASSERT(overlay.sheetContentView != nil && overlay.sheetBackButton == nil, "a source picked: back at the menu");

    // Text size from the menu: back button; Done closes everything.
    [WideSheetRow(overlay.sheetContentView, 1) sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.4);
    YTMU_ASSERT(overlay.sheetBackButton != nil && WideCollect(overlay.sheetContentView, [UISlider class]).count == 1, "the text size page");
    [overlay ytmu_dismissSheet];
    WideSpin(0.3);
    YTMU_ASSERT(overlay.sheetContentView == nil && overlay.sheetBackdropView == nil, "closed");

    // Opened from its own button, the text size card has no back button.
    [overlay.textSizeChipButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.3);
    YTMU_ASSERT(overlay.sheetContentView != nil && overlay.sheetBackButton == nil, "no menu to go back to");
    [overlay ytmu_dismissSheet];
    WideSpin(0.3);

    // Dragging the title bar moves the card, never off screen, and cards
    // open there from then on.
    [overlay ytmu_presentLyricsMenu:overlay.menuButton];
    WideSpin(0.3);
    CGRect before = overlay.sheetContentView.frame;
    [overlay ytmu_moveCardBy:CGPointMake(-200, 20) finished:NO];
    CGRect moved = overlay.sheetContentView.frame;
    YTMU_ASSERT(fabs(moved.origin.x - (before.origin.x - 200)) < 0.5 || moved.origin.x < before.origin.x, "follows the finger");
    [overlay ytmu_moveCardBy:CGPointMake(-5000, -5000) finished:YES];
    CGRect parked = overlay.sheetContentView.frame;
    YTMU_ASSERT(WideInside(parked, vc.view.bounds.size) && parked.origin.x >= 15.5 && parked.origin.y >= 15.5, "kept on screen: %@", NSStringFromCGRect(parked));
    [overlay ytmu_dismissSheet];
    WideSpin(0.3);
    [overlay ytmu_presentSourceMenuFromView:overlay.sourceChipButton];
    WideSpin(0.3);
    YTMU_ASSERT(fabs(overlay.sheetContentView.frame.origin.x - parked.origin.x) < 0.5 &&
                fabs(overlay.sheetContentView.frame.origin.y - parked.origin.y) < 0.5, "the next card opens where the last was put");
    [overlay ytmu_dismissSheet];
    WideSpin(0.3);
    WideTearDown(window);

    // The phone's bottom sheet: back button too, no dragging.
    WideSettings(nil);
    vc = WideMakePanel(CGSizeMake(390, 844), &window, nil, nil);
    overlay = vc.lyricsOverlayView;
    [overlay ytmu_presentLyricsMenu:overlay.menuButton];
    WideSpin(0.3);
    [WideSheetRow(overlay.sheetContentView, 2) sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.4);
    YTMU_ASSERT(!overlay.sheetIsCard && overlay.sheetBackButton != nil, "a page of the phone menu has a back button");
    YTMU_ASSERT(fabs(CGRectGetMaxY(overlay.sheetContentView.frame) - vc.view.bounds.size.height) < 0.5, "at the bottom");
    CGRect sheetFrame = overlay.sheetContentView.frame;
    [overlay ytmu_moveCardBy:CGPointMake(-100, -100) finished:YES];
    YTMU_ASSERT(CGRectEqualToRect(sheetFrame, overlay.sheetContentView.frame), "a bottom sheet does not move");
    [overlay.sheetBackButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.4);
    YTMU_ASSERT(overlay.sheetContentView != nil && overlay.sheetBackButton == nil, "back at the menu");
    [overlay ytmu_dismissSheet];
    WideSpin(0.3);
    WideTearDown(window);
    [YTMULyricsTabOverlayView ytmu_forgetCardPosition];
}

YTMU_TEST(LyricsWide_panel_keyboardShortcutsDriveTheApp) {
    WideSettings(nil);
    WideInstall(YTMUTestSyncedResult(@"S", @"Key Song", @"Artist", 6));
    YTMUWideFakeNowPlaying *nowPlaying = [[YTMUWideFakeNowPlaying alloc] init];
    YTMUWideFakePlayer *player = [[YTMUWideFakePlayer alloc] init];
    player.mediaTime = 60;
    player.totalTime = 240;
    UIWindow *window = nil;
    YTMULyricsPanelViewController *vc = WideMakePanel(CGSizeMake(1194, 834), &window, nowPlaying, player);
    NSArray<UIKeyCommand *> *commands = vc.keyCommands;
    UIKeyCommand *(^find)(NSString *, UIKeyModifierFlags) = ^UIKeyCommand *(NSString *input, UIKeyModifierFlags flags) {
        for (UIKeyCommand *command in commands) {
            if ([command.input isEqualToString:input] && command.modifierFlags == flags) return command;
        }
        return nil;
    };
    UIKeyCommand *space = find(@" ", 0);
    UIKeyCommand *right = find(UIKeyInputRightArrow, 0);
    UIKeyCommand *next = find(UIKeyInputRightArrow, UIKeyModifierCommand);
    UIKeyCommand *larger = find(@"=", UIKeyModifierCommand);
    UIKeyCommand *immersive = find(@"i", UIKeyModifierCommand);
    YTMU_ASSERT(space && right && next && larger && immersive && find(UIKeyInputEscape, 0), "all shortcuts registered");
    YTMU_ASSERT(space.discoverabilityTitle.length > 0, "shortcuts are titled for the ⌘ overlay");

    UIApplication *app = UIApplication.sharedApplication;
    [app sendAction:space.action to:vc from:space forEvent:nil];
    YTMU_ASSERT_EQ_INT(nowPlaying.playTaps, 1);
    [app sendAction:right.action to:vc from:right forEvent:nil];
    YTMU_ASSERT(player.seekCount == 1 && fabs(player.lastSeek - 65) < 0.01, "→ seeks 5 s forward, got %.2f", player.lastSeek);
    [app sendAction:next.action to:vc from:next forEvent:nil];
    YTMU_ASSERT_EQ_INT(nowPlaying.nextTaps, 1);
    CGFloat before = YTMULyricsPageBaseFontSize();
    [app sendAction:larger.action to:vc from:larger forEvent:nil];
    YTMU_ASSERT(fabs(YTMULyricsPageBaseFontSize() - (before + 2)) < 0.01, "⌘= grows the lyrics");
    [app sendAction:immersive.action to:vc from:immersive forEvent:nil];
    WideSpin(0.6);
    YTMU_ASSERT(vc.lyricsOverlayView.currentSpec.immersive, "⌘I goes lyrics-only");
    WideTearDown(window);
}

YTMU_TEST(LyricsWide_panel_keepScreenOn_isRestoredWhenThePanelCloses) {
    UIApplication *app = UIApplication.sharedApplication;
    app.idleTimerDisabled = YES;
    BOOL supported = app.idleTimerDisabled;
    app.idleTimerDisabled = NO;
    if (!supported) {
        printf("        (idle timer is not settable in this host; skipping)\n");
        return;
    }
    WideSettings(@{@"lyricsKeepScreenOn": @NO});
    WideInstall(YTMUTestPlainResult(@"P", @"Plain Song", @"Artist", 4));
    UIWindow *window = nil;
    YTMULyricsPanelViewController *vc = WideMakePanel(CGSizeMake(1194, 834), &window, nil, nil);
    [vc beginAppearanceTransition:YES animated:NO];
    [vc endAppearanceTransition];
    YTMU_ASSERT(!app.idleTimerDisabled, "off by default");
    YTMULyricsPageSetSetting(YTMULyricsKeepScreenOnKey, @YES);
    YTMU_ASSERT(app.idleTimerDisabled, "switch keeps the screen on while the panel is up");
    [vc beginAppearanceTransition:NO animated:NO];
    [vc endAppearanceTransition];
    YTMU_ASSERT(!app.idleTimerDisabled, "closing the panel restores the idle timer");
    YTMULyricsPageSetSetting(YTMULyricsKeepScreenOnKey, @NO);
    WideTearDown(window);
    app.idleTimerDisabled = NO;
}

YTMU_TEST(LyricsWide_panel_loadsHighResCoverFromThePlayer_andIsReleased) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responseBody = UIImagePNGRepresentation(WideSolidImage(CGSizeMake(80, 80), [UIColor greenColor]));
    server.responseHeaders = @{@"Content-Type": @"image/png"};
    NSString *artURL = [NSString stringWithFormat:@"%@/cover-%@.png", server.baseURL, NSUUID.UUID.UUIDString];
    WideSettings(nil);
    WideInstall(YTMUTestSyncedResult(@"S", @"Cover Song", @"Artist", 6));
    __weak YTMULyricsPanelViewController *weakVC = nil;
    __weak YTMULyricsTabOverlayView *weakOverlay = nil;
    __weak YTMULyricsNowPlayingControlsView *weakControls = nil;
    @autoreleasepool {
        YTMUWideFakePlayer *player = [[YTMUWideFakePlayer alloc] init];
        player.totalTime = 200;
        player.playerResponse = @{@"playerData": @{@"videoDetails": @{@"thumbnail": @{@"thumbnailsArray": @[@{@"URL": artURL, @"width": @544}]}}}};
        UIWindow *window = nil;
        YTMULyricsPanelViewController *vc = WideMakePanel(CGSizeMake(1194, 834), &window, nil, player);
        YTMULyricsTabOverlayView *overlay = vc.lyricsOverlayView;
        YTMU_ASSERT(YTMUTestWaitUntil(5.0, ^BOOL{ return overlay.highResArtwork != nil; }), "cover downloaded from the player's thumbnail");
        WideSpin(0.5);
        YTMU_ASSERT(overlay.artworkImageView.image.size.width == 80, "the big cover is the downloaded one");
        YTMU_ASSERT(overlay.backgroundImageView.image != nil, "and the backdrop is made from it");
        YTMU_ASSERT_EQ_STR(overlay.highResArtworkURL, artURL);
        weakVC = vc;
        weakOverlay = overlay;
        weakControls = overlay.controlsView;
        WideTearDown(window);
        window = nil;
        vc = nil;
        overlay = nil;
    }
    WideSpin(0.4);
    YTMU_ASSERT(weakVC == nil, "wide panel leaked");
    YTMU_ASSERT(weakOverlay == nil, "wide overlay leaked (timer cycle?)");
    YTMU_ASSERT(weakControls == nil, "controls leaked (timer cycle?)");
    [server stop];
}


// Alpha of one pixel of `image` drawn at its own size.
static CGFloat WideAlphaAt(UIImage *image, CGPoint point) {
    size_t w = (size_t)image.size.width, h = (size_t)image.size.height;
    uint8_t *pixels = calloc(w * h * 4, 1);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, w, h, 8, w * 4, space, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    CGContextDrawImage(context, CGRectMake(0, 0, w, h), image.CGImage);
    CGContextRelease(context);
    size_t row = h - 1 - (size_t)point.y;   // bitmap rows run bottom-up
    CGFloat alpha = pixels[(row * w + (size_t)point.x) * 4 + 3] / 255.0;
    free(pixels);
    return alpha;
}

YTMU_TEST(LyricsWide_backdrop_plainColourAndPatchesComeFromTheCover) {
    UIImage *red = WideSolidImage(CGSizeMake(60, 60), [UIColor colorWithRed:0.9 green:0.1 blue:0.15 alpha:1.0]);
    UIColor *plain = YTMULyricsPlainBackdropColor(red);
    CGFloat hue = 0, saturation = 0, brightness = 0, alpha = 0;
    YTMU_ASSERT([plain getHue:&hue saturation:&saturation brightness:&brightness alpha:&alpha], "a colour");
    YTMU_ASSERT((hue < 0.05 || hue > 0.95) && saturation > 0.5, "a red cover gives a red: h=%.2f s=%.2f", hue, saturation);
    YTMU_ASSERT(brightness > 0.2 && brightness < 0.36, "dark enough for white lyrics, not black: b=%.2f", brightness);
    UIColor *grey = YTMULyricsPlainBackdropColor(WideSolidImage(CGSizeMake(60, 60), [UIColor colorWithWhite:0.8 alpha:1.0]));
    [grey getHue:&hue saturation:&saturation brightness:&brightness alpha:&alpha];
    YTMU_ASSERT(saturation < 0.1 && brightness > 0.1 && brightness < 0.25, "a grey cover gives a dark grey");
    // A grey photo with a red title: the red wins.
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    UIImage *mostlyGrey = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(60, 60) format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [[UIColor colorWithWhite:0.45 alpha:1.0] setFill];
        UIRectFill(CGRectMake(0, 0, 60, 60));
        [[UIColor colorWithRed:0.95 green:0.05 blue:0.1 alpha:1.0] setFill];
        UIRectFill(CGRectMake(0, 0, 60, 14));
    }];
    [YTMULyricsPlainBackdropColor(mostlyGrey) getHue:&hue saturation:&saturation brightness:&brightness alpha:&alpha];
    YTMU_ASSERT((hue < 0.06 || hue > 0.94) && saturation > 0.35, "the colourful part decides: h=%.2f s=%.2f", hue, saturation);
    YTMU_ASSERT(YTMULyricsPlainBackdropColor(nil) == nil, "no cover: nil");

    NSArray<UIImage *> *blobs = YTMULyricsBackdropBlobImages(YTMULyricsBlurredBackdropImage(red), 3);
    YTMU_ASSERT_EQ_INT(blobs.count, 3);
    for (UIImage *blob in blobs) {
        YTMU_ASSERT(WideAlphaAt(blob, CGPointMake(1, 1)) < 0.05, "a round patch: clear in the corner");
        YTMU_ASSERT(WideAlphaAt(blob, CGPointMake(32, 32)) > 0.9, "solid in the middle");
    }
    YTMU_ASSERT(YTMULyricsBackdropBlobImages(nil, 3).count == 0, "no backdrop: no patches");
}

YTMU_TEST(LyricsWide_backdrop_plainIsTheCoversColour_animatedMoves) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responseBody = UIImagePNGRepresentation(WideSolidImage(CGSizeMake(80, 80), [UIColor colorWithRed:0.1 green:0.2 blue:0.9 alpha:1.0]));
    server.responseHeaders = @{@"Content-Type": @"image/png"};
    NSString *artURL = [NSString stringWithFormat:@"%@/cover-%@.png", server.baseURL, NSUUID.UUID.UUIDString];
    WideSettings(@{YTMULyricsWideBackgroundKey: @"solid"});
    WideInstall(YTMUTestSyncedResult(@"S", @"Blue Song", @"Artist", 6));
    YTMUWideFakePlayer *player = [[YTMUWideFakePlayer alloc] init];
    player.totalTime = 200;
    player.playerResponse = @{@"playerData": @{@"videoDetails": @{@"thumbnail": @{@"thumbnailsArray": @[@{@"URL": artURL, @"width": @544}]}}}};
    UIWindow *window = nil;
    YTMULyricsPanelViewController *vc = WideMakePanel(CGSizeMake(1194, 834), &window, nil, player);
    YTMULyricsTabOverlayView *overlay = vc.lyricsOverlayView;
    YTMU_ASSERT(YTMUTestWaitUntil(5.0, ^BOOL{ return overlay.highResArtwork != nil; }), "cover downloaded");
    WideSpin(0.8);
    CGFloat hue = 0, saturation = 0, brightness = 0, alpha = 0;
    YTMU_ASSERT(overlay.plainBackdropColor != nil, "a Plain colour for the cover");
    [overlay.backgroundColor getHue:&hue saturation:&saturation brightness:&brightness alpha:&alpha];
    YTMU_ASSERT(hue > 0.55 && hue < 0.75 && saturation > 0.5 && brightness > 0.2, "Plain is the cover's blue, not black: h=%.2f s=%.2f b=%.2f", hue, saturation, brightness);
    YTMU_ASSERT(overlay.backgroundImageView.hidden && overlay.backdropBlobViews.firstObject.superview.hidden, "no picture, no patches");

    YTMULyricsPageSetSetting(YTMULyricsWideBackgroundKey, @"animated");
    WideSpin(0.4);
    YTMU_ASSERT(!overlay.backgroundImageView.hidden, "the blurred cover");
    for (UIImageView *blob in overlay.backdropBlobViews) {
        YTMU_ASSERT(!blob.superview.hidden && blob.image != nil, "with patches of its colours");
        if (!UIAccessibilityIsReduceMotionEnabled()) {
            YTMU_ASSERT([blob.layer animationForKey:@"ytmu.blobSpin"] != nil && [blob.superview.layer animationForKey:@"ytmu.blobOrbit"] != nil, "that move");
        }
    }
    YTMU_ASSERT(overlay.backdropBlobViews.firstObject.superview.bounds.size.width > 800, "patches about the size of the screen");
    [overlay.backgroundColor getHue:&hue saturation:&saturation brightness:&brightness alpha:&alpha];
    YTMU_ASSERT(brightness < 0.1, "the base under the picture stays dark");

    YTMULyricsPageSetSetting(YTMULyricsWideBackgroundKey, @"artwork");
    WideSpin(0.4);
    YTMU_ASSERT(!overlay.backgroundImageView.hidden && overlay.backdropBlobViews.firstObject.superview.hidden, "Album art: the picture, still");
    YTMU_ASSERT([overlay.backdropBlobViews.firstObject.layer animationForKey:@"ytmu.blobSpin"] == nil, "nothing left running");
    WideTearDown(window);
    [server stop];
}

#pragma mark - Shuffle dot, AirPlay name

// YTMShuffleButton draws its own "on" dot.
@interface YTMUWideDotButton : UIButton
@property (nonatomic, strong) UIView *selectedIndicatorDot;
@end

@implementation YTMUWideDotButton
@end

YTMU_TEST(LyricsWide_appToggle_readsTheAppsOwnDot_thenItsState) {
    YTMUWideDotButton *button = [YTMUWideDotButton buttonWithType:UIButtonTypeCustom];
    button.selected = YES;   // YTM leaves this alone: the dot decides
    button.selectedIndicatorDot = [[UIView alloc] init];
    YTMU_ASSERT(!YTMULyricsAppToggleIsOn(nil, @"shuffleButton", button), "a dot not on screen: off");
    [button addSubview:button.selectedIndicatorDot];
    YTMU_ASSERT(YTMULyricsAppToggleIsOn(nil, @"shuffleButton", button), "the dot shows: on");
    button.selectedIndicatorDot.hidden = YES;
    YTMU_ASSERT(!YTMULyricsAppToggleIsOn(nil, @"shuffleButton", button), "hidden dot: off");
    button.selectedIndicatorDot.hidden = NO;
    button.selectedIndicatorDot.alpha = 0.0;
    YTMU_ASSERT(!YTMULyricsAppToggleIsOn(nil, @"shuffleButton", button), "transparent dot: off");

    // No dot: the player controls' loopEnabled, before a stale `selected`.
    YTMUWideFakeNowPlayingController *app = [[YTMUWideFakeNowPlayingController alloc] init];
    [app loadViewIfNeeded];
    UIButton *loop = app.npView.playerControlsView.loopButton;
    loop.selected = YES;
    app.npView.playerControlsView.loopEnabled = NO;
    YTMU_ASSERT(!YTMULyricsAppToggleIsOn(app, @"loopButton", loop), "loopEnabled NO wins over selected");
    app.npView.playerControlsView.loopEnabled = YES;
    loop.selected = NO;
    YTMU_ASSERT(YTMULyricsAppToggleIsOn(app, @"loopButton", loop), "loopEnabled YES");
    UIButton *plain = [UIButton buttonWithType:UIButtonTypeCustom];
    plain.selected = YES;
    YTMU_ASSERT(YTMULyricsAppToggleIsOn(nil, @"loopButton", plain), "nothing else to go by: selected");
    YTMU_ASSERT(!YTMULyricsAppToggleIsOn(nil, @"loopButton", nil), "no button: off");
}

YTMU_TEST(LyricsWide_controls_routeNameOpensThePickerToo) {
    // The suite does not link AVKit; the controls find AVRoutePickerView at
    // runtime, so load it the way the app has it loaded.
    for (NSString *path in @[@"/System/iOSSupport/System/Library/Frameworks/AVKit.framework", @"/System/Library/Frameworks/AVKit.framework"]) {
        if (NSClassFromString(@"AVRoutePickerView")) break;
        [[NSBundle bundleWithPath:path] load];
    }
    YTMU_ASSERT(NSClassFromString(@"AVRoutePickerView") != nil, "AVKit loads on this Mac");
    CGFloat height = [YTMULyricsNowPlayingControlsView preferredHeightShowingVolume:YES showingRoute:YES];
    YTMULyricsNowPlayingControlsView *controls = [[YTMULyricsNowPlayingControlsView alloc] initWithFrame:CGRectMake(0, 0, 400, height)];
    YTMU_ASSERT(controls.routePickerView != nil, "with AVKit there is an AirPlay row");
    YTMU_ASSERT(controls.routeNamePickerView != nil && [controls.routeNamePickerView isKindOfClass:[controls.routePickerView class]], "a second picker over the name");
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 500, height + 40)];
    window.hidden = NO;
    [window addSubview:controls];
    WideSpin(0.1);
    controls.routeLabel.text = @"Living Room HomePod";
    [controls setNeedsLayout];
    [controls layoutIfNeeded];
    CGRect label = controls.routeLabel.frame;
    CGFloat textW = MIN(label.size.width, [controls.routeLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, label.size.height)].width);
    CGRect name = controls.routeNamePickerView.frame;
    YTMU_ASSERT(CGRectGetMinX(name) <= CGRectGetMinX(label) && CGRectGetMaxX(name) >= CGRectGetMinX(label) + textW,
                "the tap area covers the whole name: %@ vs %@ (+%.0f)", NSStringFromCGRect(name), NSStringFromCGRect(label), textW);
    YTMU_ASSERT(CGRectGetMinY(name) <= CGRectGetMidY(label) && CGRectGetMaxY(name) >= CGRectGetMidY(label), "on the name's row");
    YTMU_ASSERT(controls.routeNamePickerView.alpha > 0.0 && controls.routeNamePickerView.alpha < 0.1, "invisible, but still takes taps");
    YTMU_ASSERT(controls.routeNamePickerView.accessibilityElementsHidden, "VoiceOver keeps the one real picker");
    YTMU_ASSERT(controls.routePickerView.bounds.size.width <= 44.0, "the icon keeps its size");
    UIView *hit = [controls hitTest:CGPointMake(CGRectGetMinX(label) + MIN(textW, 60.0) - 4.0, CGRectGetMidY(label)) withEvent:nil];
    YTMU_ASSERT([hit isDescendantOfView:controls.routeNamePickerView], "a tap on the name reaches the picker (hit %@)", hit);
    [controls removeFromSuperview];
    window.hidden = YES;
}

#pragma mark - Up next

@interface YTMUWideFakeFormatted : NSObject
@property (nonatomic, copy) NSString *plain;
@end

@implementation YTMUWideFakeFormatted
+ (instancetype)text:(NSString *)text { YTMUWideFakeFormatted *f = [[self alloc] init]; f.plain = text; return f; }
- (NSString *)stringWithFormattingRemoved { return self.plain; }
@end

@interface YTMUWideFakeThumbnail : NSObject
@property (nonatomic, copy) NSString *url;
@property (nonatomic) unsigned int width;
@end

@implementation YTMUWideFakeThumbnail
@end

@interface YTMUWideFakeThumbnailDetails : NSObject
@property (nonatomic, copy) NSArray *thumbnailsArray;
@end

@implementation YTMUWideFakeThumbnailDetails
@end

@interface YTMUWideFakeVideoRenderer : NSObject
@property (nonatomic, copy) NSString *videoId;
@property (nonatomic, strong) id title;
@property (nonatomic, strong) id shortBylineText;
@property (nonatomic, strong) id longBylineText;
@property (nonatomic, strong) id lengthText;
@property (nonatomic, strong) YTMUWideFakeThumbnailDetails *thumbnail;
@end

@implementation YTMUWideFakeVideoRenderer
@end

@interface YTMUWideFakeQueueItem : NSObject
@property (nonatomic, strong) id videoRenderer;
@property (nonatomic, strong) id messageRenderer;
@end

@implementation YTMUWideFakeQueueItem
@end

// YTQueueController's surface as the panel uses it.
@interface YTMUWideFakeQueue : NSObject
@property (nonatomic, strong) NSMutableArray<YTMUWideFakeQueueItem *> *items;
@property (nonatomic) NSInteger playing;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *played;
@end

@implementation YTMUWideFakeQueue
- (instancetype)init {
    self = [super init];
    if (self) { _items = [NSMutableArray array]; _played = [NSMutableArray array]; }
    return self;
}
- (NSUInteger)queueCount { return self.items.count; }
- (NSInteger)nowPlayingIndex { return self.playing; }
- (id)queueItemAtIndex:(NSUInteger)index { return index < self.items.count ? self.items[index] : nil; }
- (void)playItemAtIndex:(NSUInteger)index { [self.played addObject:@(index)]; self.playing = (NSInteger)index; }
- (void)addSong:(NSString *)videoId title:(NSString *)title artist:(NSString *)artist {
    YTMUWideFakeVideoRenderer *renderer = [[YTMUWideFakeVideoRenderer alloc] init];
    renderer.videoId = videoId;
    renderer.title = [YTMUWideFakeFormatted text:title];
    renderer.shortBylineText = artist ? [YTMUWideFakeFormatted text:artist] : nil;
    renderer.lengthText = [YTMUWideFakeFormatted text:@"3:30"];
    YTMUWideFakeThumbnail *thumbnail = [[YTMUWideFakeThumbnail alloc] init];
    thumbnail.url = [NSString stringWithFormat:@"http://127.0.0.1:9/%@.jpg", videoId];   // refused at once: no real network
    thumbnail.width = 120;
    renderer.thumbnail = [[YTMUWideFakeThumbnailDetails alloc] init];
    renderer.thumbnail.thumbnailsArray = @[thumbnail];
    YTMUWideFakeQueueItem *item = [[YTMUWideFakeQueueItem alloc] init];
    item.videoRenderer = renderer;
    [self.items addObject:item];
}
- (void)addHeader {
    YTMUWideFakeQueueItem *item = [[YTMUWideFakeQueueItem alloc] init];
    item.messageRenderer = @"Autoplay";
    [self.items addObject:item];
}
@end

// The app's queue with its move calls: songs in section 0, then a header
// and the autoplay songs in section 1. Like the app, it refuses a move from
// one section into the other, and indexing past a section raises.
@interface YTMUWideFakeMovableQueue : YTMUWideFakeQueue
@property (nonatomic) NSInteger headerIndex;   // -1: no autoplay section
@property (nonatomic, strong) NSMutableArray<NSString *> *moves;
@end

@implementation YTMUWideFakeMovableQueue
- (instancetype)init {
    self = [super init];
    if (self) { _headerIndex = -1; _moves = [NSMutableArray array]; }
    return self;
}
- (NSInteger)indexOfAdditionalContentHeader { return self.headerIndex; }
- (NSUInteger)queueItemsCountWithoutAdditionalContents { return self.headerIndex >= 0 ? (NSUInteger)self.headerIndex : self.items.count; }
- (NSInteger)ytmu_flatIndex:(NSIndexPath *)path {
    NSInteger main = (NSInteger)[self queueItemsCountWithoutAdditionalContents];
    if (path.section == 0) {
        if (path.row >= main) [NSException raise:NSRangeException format:@"row %ld beyond %ld", (long)path.row, (long)main];
        return path.row;
    }
    NSInteger index = self.headerIndex + 1 + path.row;
    if (self.headerIndex < 0 || index >= (NSInteger)self.items.count) [NSException raise:NSRangeException format:@"no such autoplay row"];
    return index;
}
- (id)queueItemAtIndexPath:(NSIndexPath *)path { return self.items[(NSUInteger)[self ytmu_flatIndex:path]]; }
- (BOOL)canMoveItemAtIndexPath:(NSIndexPath *)from toIndexPath:(NSIndexPath *)to { return from.section == to.section; }
- (void)moveItemAtIndexPath:(NSIndexPath *)from toIndexPath:(NSIndexPath *)to userTriggered:(BOOL)userTriggered {
    NSInteger a = [self ytmu_flatIndex:from];
    NSInteger b = [self ytmu_flatIndex:to];
    [self.moves addObject:[NSString stringWithFormat:@"%ld>%ld%@", (long)a, (long)b, userTriggered ? @"" : @"?"]];
    YTMUWideFakeQueueItem *item = self.items[(NSUInteger)a];
    [self.items removeObjectAtIndex:(NSUInteger)a];
    [self.items insertObject:item atIndex:(NSUInteger)b];
    if (self.playing == a) self.playing = b;
    else if (a < self.playing && self.playing <= b) self.playing -= 1;
    else if (b <= self.playing && self.playing < a) self.playing += 1;
}
- (NSArray<NSString *> *)videoIds {
    NSMutableArray *ids = [NSMutableArray array];
    for (YTMUWideFakeQueueItem *item in self.items) [ids addObject:[item.videoRenderer videoId] ?: @"-"];
    return ids;
}
@end

@interface YTMULyricsQueueView (YTMUWideTesting)
- (void)ytmu_beginDragAtPoint:(CGPoint)point;
- (void)ytmu_dragToPoint:(CGPoint)point;
- (void)ytmu_endDrag:(BOOL)commit;
@end

// A now-playing controller that knows its queue, as YTMWatchViewController does.
@interface YTMUWideFakeQueueHost : UIViewController
@property (nonatomic, strong) id queueController;
@end

@implementation YTMUWideFakeQueueHost
@end

@interface YTMUWideFakeQueueDelegator : NSObject
@property (nonatomic, weak) id delegate;
@end

@implementation YTMUWideFakeQueueDelegator
@end

// A renamed build: queueCount no longer returns an integer.
@interface YTMUWideOddQueue : NSObject
@end

@implementation YTMUWideOddQueue
- (id)queueCount { return @"3"; }
- (NSInteger)nowPlayingIndex { return 0; }
- (id)queueItemAtIndex:(NSUInteger)index { return nil; }
- (void)playItemAtIndex:(NSUInteger)index {}
@end

YTMU_TEST(LyricsWide_queue_readsTheAppsQueue_andPlaysASong) {
    YTMUWideFakeQueue *queue = [[YTMUWideFakeQueue alloc] init];
    [queue addSong:@"v-played" title:@"Played Song" artist:@"Artist A"];
    [queue addSong:@"v-now" title:@"Now Song" artist:@"Artist B"];
    [queue addHeader];
    [queue addSong:@"v-next" title:@"Next Song" artist:nil];
    YTMUWideFakeVideoRenderer *next = [queue.items.lastObject videoRenderer];
    next.longBylineText = [YTMUWideFakeFormatted text:@"Artist C • Album • 2024"];
    YTMUWideFakeThumbnail *small = [[YTMUWideFakeThumbnail alloc] init];
    small.url = @"https://lh3.googleusercontent.com/abc=w60-h60-l90-rj";
    small.width = 60;
    YTMUWideFakeThumbnail *medium = [[YTMUWideFakeThumbnail alloc] init];
    medium.url = @"https://lh3.googleusercontent.com/abc=w120-h120-l90-rj";
    medium.width = 120;
    YTMUWideFakeThumbnail *large = [[YTMUWideFakeThumbnail alloc] init];
    large.url = @"https://lh3.googleusercontent.com/abc=w544-h544-l90-rj";
    large.width = 544;
    next.thumbnail.thumbnailsArray = @[small, medium, large];
    queue.playing = 1;

    YTMU_ASSERT(YTMULyricsQueueControllerIsUsable(queue), "the fake answers like the app");
    YTMU_ASSERT(!YTMULyricsQueueControllerIsUsable([[YTMUWideOddQueue alloc] init]), "a queueCount that is not a number is refused");
    YTMU_ASSERT(!YTMULyricsQueueControllerIsUsable(@"queue"), "anything else is refused");

    YTMULyricsQueueSnapshot *snapshot = YTMULyricsQueueSnapshotFromController(queue, 200);
    YTMU_ASSERT_EQ_INT(snapshot.entries.count, 3);
    YTMU_ASSERT_EQ_INT(snapshot.nowPlayingIndex, 1);
    YTMU_ASSERT_EQ_INT(snapshot.nowPlayingRow, 1);
    YTMULyricsQueueEntry *now = snapshot.entries[1];
    YTMU_ASSERT_EQ_STR(now.title, @"Now Song");
    YTMU_ASSERT_EQ_STR(now.artist, @"Artist B");
    YTMU_ASSERT_EQ_STR(now.duration, @"3:30");
    YTMU_ASSERT_EQ_STR(now.videoId, @"v-now");
    YTMULyricsQueueEntry *last = snapshot.entries[2];
    YTMU_ASSERT_EQ_INT(last.index, 3);   // the header keeps its place in the app's numbering
    YTMU_ASSERT_EQ_STR(last.artist, @"Artist C");
    YTMU_ASSERT_EQ_STR(last.thumbnailURL, @"https://lh3.googleusercontent.com/abc=w160-h160-l90-rj");

    YTMU_ASSERT(YTMULyricsQueuePlayItem(queue, 3), "plays by the app's index");
    YTMU_ASSERT(queue.played.count == 1 && queue.played.firstObject.integerValue == 3, "the app was asked for index 3");
    YTMU_ASSERT(!YTMULyricsQueuePlayItem(queue, 9) && !YTMULyricsQueuePlayItem(queue, -1), "out of range: nothing played");
    YTMU_ASSERT(!YTMULyricsQueuePlayItem(nil, 0), "no queue: nothing played");
    YTMU_ASSERT(![YTMULyricsQueueSnapshotFromController(queue, 200).signature isEqualToString:snapshot.signature], "a new song playing changes the signature");

    // Finding it: the controller itself, its delegate, a parent, the window.
    YTMUWideFakeQueueHost *host = [[YTMUWideFakeQueueHost alloc] init];
    host.queueController = queue;
    YTMU_ASSERT(YTMULyricsFindQueueController(@[host], nil) == queue, "from the now-playing controller");
    YTMUWideFakeQueueDelegator *delegator = [[YTMUWideFakeQueueDelegator alloc] init];
    delegator.delegate = host;
    YTMU_ASSERT(YTMULyricsFindQueueController(@[delegator], nil) == queue, "through its delegate");
    UIViewController *child = [[UIViewController alloc] init];
    [host addChildViewController:child];
    YTMU_ASSERT(YTMULyricsFindQueueController(@[child], nil) == queue, "through a parent");
    YTMU_ASSERT(YTMULyricsFindQueueController(@[[[UIViewController alloc] init]], nil) == nil, "nothing near: nil");
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 400, 400)];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:[[UIViewController alloc] init]];
    [navigation addChildViewController:host];
    window.rootViewController = navigation;
    YTMU_ASSERT(YTMULyricsFindQueueController(@[], window) == queue, "by walking the window's controllers");
    host.queueController = [[YTMUWideOddQueue alloc] init];
    YTMU_ASSERT(YTMULyricsFindQueueController(@[host], window) == nil, "an unusable queue is not used");
    window.rootViewController = nil;

    // A long queue: what is around the playing song.
    YTMUWideFakeQueue *radio = [[YTMUWideFakeQueue alloc] init];
    for (NSUInteger i = 0; i < 300; i++) [radio addSong:[NSString stringWithFormat:@"r%lu", (unsigned long)i] title:@"Radio" artist:@"Artist"];
    radio.playing = 250;
    YTMULyricsQueueSnapshot *window200 = YTMULyricsQueueSnapshotFromController(radio, 200);
    YTMU_ASSERT_EQ_INT(window200.entries.count, 200);
    YTMU_ASSERT(window200.nowPlayingRow != NSNotFound && window200.entries[window200.nowPlayingRow].index == 250, "the playing song is in the list");
    YTMU_ASSERT(window200.entries.lastObject.index == 299, "and what comes after it, to the end");
    radio.playing = 3;
    YTMULyricsQueueSnapshot *early = YTMULyricsQueueSnapshotFromController(radio, 200);
    YTMU_ASSERT(early.entries.firstObject.index == 0 && early.nowPlayingRow == 3, "near the start: from the start");
}

YTMU_TEST(LyricsWide_queue_movesSongsThroughTheApp) {
    YTMUWideFakeMovableQueue *queue = [[YTMUWideFakeMovableQueue alloc] init];
    for (NSUInteger i = 0; i < 4; i++) [queue addSong:[NSString stringWithFormat:@"m%lu", (unsigned long)i] title:@"Song" artist:@"A"];
    queue.headerIndex = 4;
    [queue addHeader];
    [queue addSong:@"auto0" title:@"Auto" artist:@"A"];
    [queue addSong:@"auto1" title:@"Auto" artist:@"A"];
    queue.playing = 1;

    YTMU_ASSERT(YTMULyricsQueueControllerCanReorder(queue), "the app's move calls are there");
    YTMUWideFakeQueue *plain = [[YTMUWideFakeQueue alloc] init];
    [plain addSong:@"p" title:@"P" artist:@"A"];
    YTMU_ASSERT(YTMULyricsQueueControllerIsUsable(plain) && !YTMULyricsQueueControllerCanReorder(plain), "a queue without them: no handles");
    YTMU_ASSERT(!YTMULyricsQueueMoveItem(plain, 0, 0, YES), "and nothing moves");

    YTMU_ASSERT(YTMULyricsQueueMoveItem(queue, 0, 2, NO), "asking does not move");
    YTMU_ASSERT_EQ_INT(queue.moves.count, 0);
    YTMU_ASSERT(YTMULyricsQueueMoveItem(queue, 0, 2, YES), "within the songs: moved");
    YTMU_ASSERT_EQ_STR([queue.videoIds componentsJoinedByString:@","], @"m1,m2,m0,m3,-,auto0,auto1");
    YTMU_ASSERT_EQ_INT(queue.playing, 0);   // the app keeps the playing song
    YTMU_ASSERT_EQ_STR(queue.moves.lastObject, @"0>2");   // and is told the user did it
    YTMU_ASSERT(YTMULyricsQueueMoveItem(queue, 6, 5, YES), "autoplay songs sit in section 1");
    YTMU_ASSERT_EQ_STR([queue.videoIds componentsJoinedByString:@","], @"m1,m2,m0,m3,-,auto1,auto0");
    NSUInteger before = queue.moves.count;
    YTMU_ASSERT(!YTMULyricsQueueMoveItem(queue, 1, 5, YES), "the app refuses a move across sections");
    YTMU_ASSERT(!YTMULyricsQueueMoveItem(queue, 1, 99, YES) && !YTMULyricsQueueMoveItem(queue, -1, 2, YES), "an index outside the queue: nothing");
    YTMU_ASSERT(!YTMULyricsQueueMoveItem(queue, 2, 2, YES), "the same place: nothing");
    YTMU_ASSERT_EQ_INT(queue.moves.count, before);

    // The app's section 0 holds every song when it reports no autoplay
    // header; an index path it would raise on is never sent as a move.
    queue.headerIndex = -1;
    YTMU_ASSERT(YTMULyricsQueueMoveItem(queue, 0, 3, YES), "no autoplay section: section 0 throughout");
}

YTMU_TEST(LyricsWide_queue_listScrollsToTheEnd_andRowsAreDragged) {
    YTMUWideFakeMovableQueue *queue = [[YTMUWideFakeMovableQueue alloc] init];
    for (NSUInteger i = 0; i < 30; i++) [queue addSong:[NSString stringWithFormat:@"s%lu", (unsigned long)i] title:[NSString stringWithFormat:@"Song %lu", (unsigned long)i] artist:@"A"];
    queue.playing = 0;
    YTMUWideFakeQueueHost *host = [[YTMUWideFakeQueueHost alloc] init];
    host.queueController = queue;
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 600, 700)];
    window.rootViewController = [[UIViewController alloc] init];
    [window makeKeyAndVisible];
    YTMULyricsQueueView *list = [[YTMULyricsQueueView alloc] initWithFrame:CGRectMake(20, 20, 500, 600)];
    list.nowPlayingViewController = host;
    [window.rootViewController.view addSubview:list];
    [list refresh];
    [list layoutIfNeeded];
    YTMU_ASSERT(list.reorderAvailable, "the handles show for a queue that moves");
    UITableView *table = list.tableView;
    YTMU_ASSERT(table.layer.mask == nil && list.listContainer.layer.mask != nil, "the edge fade is on the container, not the scrolling table");
    YTMU_ASSERT([table isDescendantOfView:list.listContainer], "which holds the table");

    // Scrolled to the very end, the last songs are inside what the fade
    // lets through (a mask on the table stayed where the list started).
    CGFloat maxY = table.contentSize.height + table.adjustedContentInset.bottom - table.bounds.size.height;
    [table setContentOffset:CGPointMake(0, maxY) animated:NO];
    [table layoutIfNeeded];
    [list layoutIfNeeded];
    CALayer *mask = list.listContainer.layer.mask;
    CGRect lastRow = [list.listContainer convertRect:[table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:29 inSection:0]] fromView:table];
    YTMU_ASSERT(CGRectContainsRect(mask.frame, lastRow), "the last song is inside the fade's frame");
    YTMU_ASSERT(CGRectGetMaxY(lastRow) <= CGRectGetHeight(mask.frame) - 8.0, "and clear of the faded bottom edge");
    [table setContentOffset:CGPointMake(0, -table.adjustedContentInset.top) animated:NO];
    [table layoutIfNeeded];

    // A drag: pick up song 1 by its handle, move it down three rows, drop.
    CGRect row1 = [table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:0]];
    CGFloat rowH = row1.size.height;
    CGPoint start = CGPointMake(CGRectGetMaxX(row1) - 20.0, CGRectGetMidY(row1));
    [list ytmu_beginDragAtPoint:start];
    YTMU_ASSERT(list.reordering, "the row is lifted");
    YTMU_ASSERT(![list refresh], "the list is not reloaded under the finger");
    // The held row is a card above the list, not a view inside the table
    // (whose rows were drawn over it); its own row is an empty slot.
    UIView *card = YTMUSafeValueForKey(list, @"dragSnapshot");
    YTMU_ASSERT(card.superview == list && ![card isDescendantOfView:table], "the card is above the list");
    YTMU_ASSERT([list.subviews indexOfObject:card] > [list.subviews indexOfObject:list.listContainer], "in front of it");
    BOOL (^onlyTheSlotIsEmpty)(NSInteger) = ^BOOL(NSInteger slot) {
        BOOL ok = YES;
        for (UITableViewCell *cell in table.visibleCells) {
            NSInteger row = [table indexPathForCell:cell].row;
            ok = ok && cell.contentView.hidden == (row == slot) && cell.alpha > 0.99;
        }
        return ok;
    };
    YTMU_ASSERT(onlyTheSlotIsEmpty(1), "row 1's content is hidden, the others show");
    for (int step = 1; step <= 6; step++) {
        [list ytmu_dragToPoint:CGPointMake(start.x, start.y + rowH * 0.5 * step)];
        [table layoutIfNeeded];
    }
    YTMU_ASSERT(fabs(card.center.y - [list convertPoint:CGPointMake(0, start.y + rowH * 3.0) fromView:table].y) < 1.0, "the card follows the finger");
    YTMU_ASSERT(onlyTheSlotIsEmpty(4), "the empty slot moved with the song, and only it is empty");
    [list ytmu_endDrag:YES];
    YTMU_ASSERT(YTMUTestWaitUntil(1.0, ^BOOL{ return !list.reordering; }), "dropped");
    YTMU_ASSERT(card.superview == nil && onlyTheSlotIsEmpty(-1), "the card is gone and every row shows");
    YTMU_ASSERT_EQ_STR(queue.moves.lastObject, @"1>4");
    YTMU_ASSERT_EQ_STR([[queue.videoIds subarrayWithRange:NSMakeRange(0, 6)] componentsJoinedByString:@","], @"s0,s2,s3,s4,s1,s5");
    UITableViewCell *moved = [table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:4 inSection:0]];
    YTMU_ASSERT_EQ_STR(moved.accessibilityLabel, @"Song 1, A");   // the new order shows at once
    YTMU_ASSERT(YTMUTestWaitUntil(1.0, ^BOOL{ return list.snapshot.entries[4].index == 4 && [list.snapshot.entries[4].videoId isEqualToString:@"s1"]; }), "and reads it back from the app");

    // A drop where the app refuses: the list is put back as the app has it.
    queue.headerIndex = 10;   // rows 0–9 songs; row 10 the header's place
    YTMU_ASSERT(![list moveEntryFromRow:2 toRow:15], "the app refused");
    YTMU_ASSERT_EQ_STR([[queue.videoIds subarrayWithRange:NSMakeRange(0, 4)] componentsJoinedByString:@","], @"s0,s2,s3,s4");
    UITableViewCell *same = [table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:2 inSection:0]];
    YTMU_ASSERT_EQ_STR(same.accessibilityLabel, @"Song 3, A");   // the row stays where the app has it

    // A drag that is let go of without moving changes nothing.
    NSUInteger moves = queue.moves.count;
    [list ytmu_beginDragAtPoint:start];
    [list ytmu_endDrag:NO];
    YTMU_ASSERT(YTMUTestWaitUntil(1.0, ^BOOL{ return !list.reordering; }), "put down");
    YTMU_ASSERT_EQ_INT(queue.moves.count, moves);

    // No move calls: no handles, and a touch at the right edge just plays.
    host.queueController = [[YTMUWideFakeQueue alloc] init];
    [(YTMUWideFakeQueue *)host.queueController addSong:@"x" title:@"X" artist:@"A"];
    [list refresh];
    YTMU_ASSERT(!list.reorderAvailable, "no handles");
    [list removeFromSuperview];
    window.hidden = YES;
}

// The playing song is usually the list's top row, so putting a song above
// it means holding the row at the top edge. The list must scroll there
// gently (it used to run at 14 pt a frame, ~1700 pt/s on a 120 Hz iPad,
// and could not be stopped on the right row), and not at all for a row
// that is only picked up near the edge.
YTMU_TEST(LyricsWide_queue_dragUpPastThePlayingSong) {
    YTMUWideFakeMovableQueue *queue = [[YTMUWideFakeMovableQueue alloc] init];
    for (NSUInteger i = 0; i < 30; i++) [queue addSong:[NSString stringWithFormat:@"s%lu", (unsigned long)i] title:[NSString stringWithFormat:@"Song %lu", (unsigned long)i] artist:@"A"];
    queue.playing = 10;
    YTMUWideFakeQueueHost *host = [[YTMUWideFakeQueueHost alloc] init];
    host.queueController = queue;
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 600, 700)];
    window.rootViewController = [[UIViewController alloc] init];
    [window makeKeyAndVisible];
    YTMULyricsQueueView *list = [[YTMULyricsQueueView alloc] initWithFrame:CGRectMake(20, 20, 500, 600)];
    list.nowPlayingViewController = host;
    [window.rootViewController.view addSubview:list];
    [list refresh];
    [list layoutIfNeeded];
    [list scrollToNowPlayingAnimated:NO];
    UITableView *table = list.tableView;
    [table layoutIfNeeded];
    NSIndexPath *top = [table indexPathForRowAtPoint:CGPointMake(10, table.contentOffset.y + table.adjustedContentInset.top + 1.0)];
    YTMU_ASSERT_EQ_INT(top.row, 10);   // the playing song at the top, played ones above
    CGPoint (^inTable)(CGFloat) = ^CGPoint(CGFloat listY) {
        return [table convertPoint:CGPointMake(CGRectGetMaxX(table.bounds) - 20.0, listY) fromView:list.listContainer];
    };

    // The playing song picked up where it sits, in the top zone: nothing scrolls.
    CGRect playingRow = [table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:10 inSection:0]];
    CGFloat restY = [list.listContainer convertPoint:CGPointMake(0, CGRectGetMidY(playingRow)) fromView:table].y;
    YTMU_ASSERT(restY < 56.0, "the row sits in the top zone (y %.0f)", restY);
    CGFloat offset = table.contentOffset.y;
    [list ytmu_beginDragAtPoint:inTable(restY)];
    [list ytmu_dragToPoint:inTable(restY + 3.0)];
    WideSpin(0.4);
    YTMU_ASSERT(fabs(table.contentOffset.y - offset) < 0.5, "picked up near the edge, the list stays (moved %.1f)", table.contentOffset.y - offset);
    [list ytmu_endDrag:NO];
    YTMU_ASSERT(YTMUTestWaitUntil(1.0, ^BOOL{ return !list.reordering; }), "put down");

    // Song 12 taken up to the top edge: the list scrolls, at a pace a
    // finger can stop, and the song can go above the playing one.
    CGRect row12 = [table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:12 inSection:0]];
    CGFloat startY = [list.listContainer convertPoint:CGPointMake(0, CGRectGetMidY(row12)) fromView:table].y;
    [list ytmu_beginDragAtPoint:inTable(startY)];
    offset = table.contentOffset.y;
    [list ytmu_dragToPoint:inTable(20.0)];
    WideSpin(0.6);
    CGFloat scrolled = offset - table.contentOffset.y;
    YTMU_ASSERT(scrolled > 40.0 && scrolled < 320.0, "scrolled up %.0f pt in 0.6 s", scrolled);
    [list ytmu_dragToPoint:inTable(200.0)];   // out of the zone: it stops
    CGFloat stopped = table.contentOffset.y;
    WideSpin(0.3);
    YTMU_ASSERT(fabs(table.contentOffset.y - stopped) < 0.5, "and stops when the finger leaves the edge");
    // Back over the row above the playing song and let go.
    NSUInteger playingRowNow = NSNotFound;
    for (UITableViewCell *cell in table.visibleCells) {
        if ((cell.accessibilityTraits & UIAccessibilityTraitSelected) != 0) playingRowNow = (NSUInteger)[table indexPathForCell:cell].row;
    }
    YTMU_ASSERT(playingRowNow != NSNotFound, "the playing song is on screen");
    CGRect above = [table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)playingRowNow - 1 inSection:0]];
    [list ytmu_dragToPoint:inTable([list.listContainer convertPoint:CGPointMake(0, CGRectGetMidY(above)) fromView:table].y)];
    [list ytmu_endDrag:YES];
    YTMU_ASSERT(YTMUTestWaitUntil(1.0, ^BOOL{ return !list.reordering; }), "dropped");
    YTMU_ASSERT_EQ_STR(queue.moves.lastObject, @"12>10");
    YTMU_ASSERT_EQ_INT(queue.playing, 11);   // the song now comes before the playing one
    YTMU_ASSERT_EQ_STR([[queue.videoIds subarrayWithRange:NSMakeRange(9, 3)] componentsJoinedByString:@","], @"s9,s12,s10");
    [list removeFromSuperview];
    window.hidden = YES;
}

// The app's queue loads in pages, as its own list scrolls: the next page,
// the earlier songs of a playlist started in its middle, and the autoplay
// section once the playlist has no more. Each arrives a moment later.
@interface YTMUWideFakePagedQueue : YTMUWideFakeQueue
@property (nonatomic) NSInteger pagesAfter;
@property (nonatomic) NSInteger pagesBefore;
@property (nonatomic) BOOL autoplayPending;
@property (nonatomic, strong) NSMutableArray<NSString *> *fetches;
@property (nonatomic) BOOL fetching;
@property (nonatomic) NSUInteger nextId;
@end

@implementation YTMUWideFakePagedQueue
- (instancetype)init {
    self = [super init];
    if (self) _fetches = [NSMutableArray array];
    return self;
}
- (void)addSongs:(NSUInteger)count atStart:(BOOL)atStart {
    for (NSUInteger i = 0; i < count; i++) {
        NSString *videoId = [NSString stringWithFormat:@"n%lu", (unsigned long)self.nextId++];
        [self addSong:videoId title:videoId artist:@"A"];
        if (atStart) {
            id item = self.items.lastObject;
            [self.items removeLastObject];
            [self.items insertObject:item atIndex:i];
        }
    }
    if (atStart) self.playing += (NSInteger)count;
}
- (void)later:(dispatch_block_t)block {
    self.fetching = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        block();
        self.fetching = NO;
    });
}
- (BOOL)hasNextContinuation { return self.pagesAfter > 0; }
- (BOOL)hasPreviousContinuation { return self.pagesBefore > 0; }
- (BOOL)hasPendingAutomixPreviewRenderer { return self.autoplayPending; }
- (void)fetchNextItems {
    if (self.fetching || self.pagesAfter <= 0) return;   // as the app's: one request at a time
    [self.fetches addObject:@"next"];
    [self later:^{ self.pagesAfter--; [self addSongs:20 atStart:NO]; }];
}
- (void)fetchPreviousItems {
    if (self.fetching || self.pagesBefore <= 0) return;
    [self.fetches addObject:@"previous"];
    [self later:^{ self.pagesBefore--; [self addSongs:10 atStart:YES]; }];
}
- (void)fetchAutoplaySectionIfNeeded {
    [self.fetches addObject:@"autoplay"];
    self.autoplayPending = NO;
    [self later:^{ [self addHeader]; [self addSongs:5 atStart:NO]; }];
}
@end

static void WideScrollQueue(UITableView *table, BOOL toEnd) {
    UIEdgeInsets inset = table.adjustedContentInset;
    CGFloat y = toEnd ? MAX(-inset.top, table.contentSize.height + inset.bottom - table.bounds.size.height) : -inset.top;
    [table setContentOffset:CGPointMake(0, y) animated:NO];
    [table layoutIfNeeded];
}

YTMU_TEST(LyricsWide_queue_loadsMoreAtEitherEnd_likeTheAppsList) {
    YTMUWideFakeQueue *plain = [[YTMUWideFakeQueue alloc] init];
    [plain addSong:@"p" title:@"P" artist:@"A"];
    YTMU_ASSERT(!YTMULyricsQueueRequestMore(plain, NO) && !YTMULyricsQueueRequestMore(plain, YES), "a queue without pages: nothing asked");
    YTMU_ASSERT(!YTMULyricsQueueRequestMore(nil, NO), "no queue: nothing asked");

    YTMUWideFakePagedQueue *queue = [[YTMUWideFakePagedQueue alloc] init];
    [queue addSongs:30 atStart:NO];   // n0 … n29
    queue.playing = 0;
    queue.pagesAfter = 2;
    YTMU_ASSERT(!YTMULyricsQueueRequestMore(queue, YES), "no earlier page: not asked");
    YTMUWideFakeQueueHost *host = [[YTMUWideFakeQueueHost alloc] init];
    host.queueController = queue;
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 600, 700)];
    window.rootViewController = [[UIViewController alloc] init];
    [window makeKeyAndVisible];
    YTMULyricsQueueView *list = [[YTMULyricsQueueView alloc] initWithFrame:CGRectMake(20, 20, 500, 600)];
    list.nowPlayingViewController = host;
    [window.rootViewController.view addSubview:list];
    [list refresh];
    [list layoutIfNeeded];
    UITableView *table = list.tableView;
    YTMU_ASSERT_EQ_INT([table numberOfRowsInSection:0], 30);
    WideSpin(0.2);
    YTMU_ASSERT_EQ_INT(queue.fetches.count, 0);   // the end is not on screen yet

    // The end comes on screen: the next page is asked for and shows.
    WideScrollQueue(table, YES);
    YTMU_ASSERT(YTMUTestWaitUntil(2.0, ^BOOL{ return [table numberOfRowsInSection:0] == 50; }), "the next 20 songs show, got %ld", (long)[table numberOfRowsInSection:0]);
    YTMU_ASSERT_EQ_STR([queue.fetches componentsJoinedByString:@","], @"next");
    WideSpin(1.1);
    WideScrollQueue(table, YES);
    YTMU_ASSERT(YTMUTestWaitUntil(2.5, ^BOOL{ return [table numberOfRowsInSection:0] == 70; }), "and the page after");
    // No more pages: the autoplay section the app holds back comes next.
    queue.autoplayPending = YES;
    WideSpin(1.1);
    WideScrollQueue(table, YES);
    YTMU_ASSERT(YTMUTestWaitUntil(2.5, ^BOOL{ return [table numberOfRowsInSection:0] == 75; }), "then the autoplay songs (the header is no row)");
    YTMU_ASSERT_EQ_STR([queue.fetches componentsJoinedByString:@","], @"next,next,autoplay");
    WideSpin(1.1);
    WideScrollQueue(table, YES);
    WideSpin(0.4);
    YTMU_ASSERT_EQ_INT(queue.fetches.count, 3);   // nothing left: nothing asked

    // At the top, a playlist started in its middle loads its earlier
    // songs; the row at the top of the list stays where it is.
    queue.pagesBefore = 1;
    WideSpin(1.1);
    WideScrollQueue(table, NO);
    NSString *topBefore = list.snapshot.entries[(NSUInteger)[table.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)].firstObject.row].videoId;
    YTMU_ASSERT(YTMUTestWaitUntil(2.5, ^BOOL{ return [table numberOfRowsInSection:0] == 85; }), "the 10 earlier songs show");
    YTMU_ASSERT_EQ_STR(queue.fetches.lastObject, @"previous");
    NSIndexPath *top = [table indexPathForRowAtPoint:CGPointMake(10, table.contentOffset.y + table.adjustedContentInset.top + 1.0)];
    YTMU_ASSERT_EQ_STR(list.snapshot.entries[(NSUInteger)top.row].videoId, topBefore);
    YTMU_ASSERT_EQ_INT(top.row, 10);
    [list removeFromSuperview];

    // A queue longer than the list reads: the window grows as its end is
    // reached, before the app is asked for anything.
    YTMUWideFakePagedQueue *radio = [[YTMUWideFakePagedQueue alloc] init];
    [radio addSongs:600 atStart:NO];
    radio.playing = 0;
    radio.pagesAfter = 1;
    host.queueController = radio;
    YTMULyricsQueueView *long_ = [[YTMULyricsQueueView alloc] initWithFrame:CGRectMake(20, 20, 500, 600)];
    long_.nowPlayingViewController = host;
    [window.rootViewController.view addSubview:long_];
    [long_ refresh];
    [long_ layoutIfNeeded];
    YTMU_ASSERT_EQ_INT([long_.tableView numberOfRowsInSection:0], 200);
    WideScrollQueue(long_.tableView, YES);
    YTMU_ASSERT(YTMUTestWaitUntil(2.0, ^BOOL{ return [long_.tableView numberOfRowsInSection:0] == 300; }), "100 more of what the app has");
    YTMU_ASSERT_EQ_INT(radio.fetches.count, 0);
    YTMU_ASSERT_EQ_INT(long_.snapshot.windowEnd, 300);
    YTMU_ASSERT_EQ_INT(long_.snapshot.queueCount, 600);
    [long_ removeFromSuperview];
    window.hidden = YES;
}

YTMU_TEST(LyricsWide_panel_queueButton_swapsTheLyricsForUpNext) {
    WideSettings(nil);
    WideInstall(YTMUTestSyncedResult(@"S", @"Queue Song", @"Artist", 8));
    YTMUWideFakeQueue *queue = [[YTMUWideFakeQueue alloc] init];
    for (NSUInteger i = 0; i < 6; i++) {
        [queue addSong:[NSString stringWithFormat:@"q%lu", (unsigned long)i] title:[NSString stringWithFormat:@"Song %lu", (unsigned long)i] artist:@"Artist"];
    }
    queue.playing = 2;
    YTMUWideFakeQueueHost *host = [[YTMUWideFakeQueueHost alloc] init];
    host.queueController = queue;
    UIWindow *window = nil;
    YTMULyricsPanelViewController *vc = WideMakePanel(CGSizeMake(1194, 834), &window, host, nil);
    YTMULyricsTabOverlayView *overlay = vc.lyricsOverlayView;
    [overlay setNeedsLayout];
    [overlay layoutIfNeeded];
    YTMU_ASSERT(!overlay.queueButton.hidden, "a queue to show: the button is there");
    YTMU_ASSERT(CGRectEqualToRect(overlay.queueButton.frame, overlay.currentSpec.toolButtonFrames[3].CGRectValue), "fourth of the tool buttons");
    YTMU_ASSERT(!overlay.showingQueue && overlay.queueView.hidden, "lyrics first");

    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.45);
    YTMU_ASSERT(overlay.showingQueue && !overlay.queueView.hidden && overlay.queueView.alpha > 0.99, "the queue takes the lyrics' place");
    YTMU_ASSERT(overlay.syncedLyricsView.alpha < 0.01 && !overlay.syncedLyricsView.userInteractionEnabled, "the lyrics step aside");
    YTMU_ASSERT((overlay.queueButton.accessibilityTraits & UIAccessibilityTraitSelected) != 0, "the button shows it is on");
    YTMU_ASSERT(CGRectGetMinX(overlay.queueView.frame) >= CGRectGetMinX(overlay.currentSpec.lyricsFrame) - 0.5 &&
                CGRectGetMaxX(overlay.queueView.frame) <= CGRectGetMaxX(overlay.currentSpec.lyricsFrame) + 0.5, "in the lyrics column");
    UITableView *table = overlay.queueView.tableView;
    YTMU_ASSERT_EQ_INT([table numberOfRowsInSection:0], 6);
    YTMU_ASSERT([table.indexPathsForVisibleRows containsObject:[NSIndexPath indexPathForRow:2 inSection:0]], "opens at the playing song");
    UITableViewCell *playing = [table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:2 inSection:0]];
    YTMU_ASSERT((playing.accessibilityTraits & UIAccessibilityTraitSelected) != 0, "the playing song is marked");
    YTMU_ASSERT_EQ_STR(overlay.queueView.headerLabel.text, YTMULyricsPageLocalized(@"LYRICS_UP_NEXT", @"Up next"));

    [table.delegate tableView:table didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:4 inSection:0]];
    YTMU_ASSERT(queue.played.count == 1 && queue.played.firstObject.integerValue == 4, "a tap plays that song through the app");
    YTMU_ASSERT(YTMUTestWaitUntil(2.0, ^BOOL{ return overlay.queueView.snapshot.nowPlayingIndex == 4; }), "the list follows the new song");
    [table.delegate tableView:table didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:4 inSection:0]];
    YTMU_ASSERT_EQ_INT(queue.played.count, 1);   // already playing: left alone

    // The app changes the queue on its own: picked up within a second or so.
    [queue addSong:@"q-new" title:@"Added Later" artist:@"Artist"];
    YTMU_ASSERT(YTMUTestWaitUntil(2.5, ^BOOL{ return [table numberOfRowsInSection:0] == 7; }), "a song added in the app shows up");

    UIKeyCommand *queueKey = nil;
    for (UIKeyCommand *command in vc.keyCommands) {
        if ([command.input isEqualToString:@"u"] && command.modifierFlags == UIKeyModifierCommand) queueKey = command;
    }
    YTMU_ASSERT(queueKey != nil, "⌘U toggles the queue");
    [UIApplication.sharedApplication sendAction:queueKey.action to:vc from:queueKey forEvent:nil];
    WideSpin(0.45);
    YTMU_ASSERT(!overlay.showingQueue && overlay.queueView.hidden && overlay.syncedLyricsView.alpha > 0.99, "and back to the lyrics");
    YTMU_ASSERT(overlay.syncedLyricsView.userInteractionEnabled, "which take touches again");

    // Lyrics-only mode keeps the button; the phone layout has none.
    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.3);
    YTMULyricsPageSetSetting(YTMULyricsWideImmersiveKey, @YES);
    WideSpin(0.6);
    YTMU_ASSERT(overlay.showingQueue && !overlay.queueButton.hidden, "lyrics-only keeps the queue");
    YTMU_ASSERT(overlay.queueView.frame.size.width <= 620.5, "a list no wider than it reads well");
    YTMULyricsPageSetSetting(YTMULyricsWideImmersiveKey, @NO);
    WideSpin(0.6);

    // The queue goes away in the app: so does the button, and the lyrics return.
    host.queueController = nil;
    YTMU_ASSERT(YTMUTestWaitUntil(2.5, ^BOOL{ return overlay.queueButton.hidden; }), "no queue: no button");
    YTMU_ASSERT(!overlay.showingQueue, "and the lyrics are back");
    WideSpin(0.4);
    YTMU_ASSERT(overlay.syncedLyricsView.alpha > 0.99, "visible again");
    WideTearDown(window);

    // The phone: up next is the last of the bottom row and takes the
    // lyrics' place too.
    host.queueController = queue;
    vc = WideMakePanel(CGSizeMake(390, 844), &window, host, nil);
    overlay = vc.lyricsOverlayView;
    [overlay setNeedsLayout];
    [overlay layoutIfNeeded];
    YTMU_ASSERT(!overlay.queueButton.hidden, "a queue: the button is in the phone's row");
    YTMU_ASSERT(fabs(CGRectGetMaxX(overlay.queueButton.frame) - CGRectGetMaxX(overlay.currentSpec.toolRowFrame)) < 0.5, "at its right end: %@",
                NSStringFromCGRect(overlay.queueButton.frame));
    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.45);
    YTMU_ASSERT(overlay.showingQueue && !overlay.queueView.hidden && overlay.queueView.alpha > 0.99, "the queue takes the lyrics' place on the phone");
    YTMU_ASSERT(CGRectGetMaxY(overlay.queueView.frame) <= CGRectGetMinY(overlay.controlsView.frame), "above the player");
    [overlay ytmu_playerIdleTimerFired:nil];
    YTMU_ASSERT(!overlay.playerHidden, "the player stays while up next is open");
    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.45);
    YTMU_ASSERT(!overlay.showingQueue, "and back to the lyrics");
    WideTearDown(window);
}

#pragma mark - The lyrics keep following

@interface YTMUSyncedLyricsView (YTMUWideFollowTesting)
- (CGPoint)followOffsetForLineAtIndex:(NSInteger)index;
@end

// The player used by the follow checks below (nil: time comes from
// YTMULyricsPlaybackState alone).
static YTMUWideFakePlayer *gWideFollowPlayer;

static void WidePlayAt(NSTimeInterval seconds) {
    gWideFollowPlayer.mediaTime = (CGFloat)seconds;
    [[YTMULyricsPlaybackState sharedState] notePlaybackTimeMs:seconds * 1000.0];
}

// Plays `line` and waits for the lyrics to highlight it and put it in its
// place. YES when they did within `timeout`.
static BOOL WideLyricsFollow(YTMUSyncedLyricsView *view, NSInteger line, NSTimeInterval timeout) {
    WidePlayAt((NSTimeInterval)line + 0.5);
    UIScrollView *scroller = [view valueForKey:@"scrollView"];
    return YTMUTestWaitUntil(timeout, ^BOOL{
        return [[view valueForKey:@"activeIndex"] integerValue] == line &&
               fabs(scroller.contentOffset.y - [view followOffsetForLineAtIndex:line].y) < 2.0;
    });
}

// After each step the song moves on twice: the first line change has to
// show straight away, the second shows the lyrics carry on by themselves.
static void WideCheckStillFollowing(YTMUSyncedLyricsView *lyrics, NSInteger *line, NSString *step) {
    YTMU_ASSERT(!lyrics.hidden && lyrics.alpha > 0.99 && lyrics.window != nil, "%@: the lyrics are back on screen", step);
    *line += 3;
    YTMU_ASSERT(WideLyricsFollow(lyrics, *line, 0.6), "%@: the lyrics stopped (line %ld, showing %@)", step, (long)*line, [lyrics valueForKey:@"activeIndex"]);
    *line += 2;
    YTMU_ASSERT(WideLyricsFollow(lyrics, *line, 0.6), "%@: the lyrics did not carry on (line %ld, showing %@)", step, (long)*line, [lyrics valueForKey:@"activeIndex"]);
    // The progress bar beside them, where it shows.
    YTMULyricsTabOverlayView *overlay = (YTMULyricsTabOverlayView *)lyrics.superview;
    while (overlay && ![overlay isKindOfClass:[YTMULyricsTabOverlayView class]]) overlay = (YTMULyricsTabOverlayView *)overlay.superview;
    YTMULyricsNowPlayingControlsView *controls = overlay.controlsView;
    if (gWideFollowPlayer && controls.window && !controls.hidden) {
        float expected = (float)*line + 0.5f;
        YTMU_ASSERT(YTMUTestWaitUntil(1.2, ^BOOL{ return fabsf(controls.progressSlider.value - expected) < 0.01f; }),
                    "%@: the progress bar stopped (%.1f, expected %.1f)", step, controls.progressSlider.value, expected);
    }
}

// Every way the panel covers, moves or re-dresses the lyrics has to leave
// them following the song. Showing up next used to stop them until the next
// song: they were faded out, their display link paused itself on seeing
// that, and nothing woke it when they faded back in.
YTMU_TEST(LyricsWide_lyricsKeepFollowing_afterEveryPanelAction) {
    WideSettings(nil);
    YTMULyricsManager *manager = [YTMULyricsManager sharedManager];
    [manager setValue:@[] forKey:@"providers"];
    WideInstall(YTMUTestSyncedResult(@"F", @"Follow Song", @"Artist", 160));
    [[YTMULyricsPlaybackState sharedState] notePlaybackTimeMs:500.0];
    YTMUWideFakeQueue *queue = [[YTMUWideFakeQueue alloc] init];
    for (NSUInteger i = 0; i < 8; i++) {
        [queue addSong:[NSString stringWithFormat:@"f%lu", (unsigned long)i] title:[NSString stringWithFormat:@"Song %lu", (unsigned long)i] artist:@"Artist"];
    }
    queue.playing = 1;
    YTMUWideFakeQueueHost *host = [[YTMUWideFakeQueueHost alloc] init];
    host.queueController = queue;
    YTMUWideFakePlayer *player = [[YTMUWideFakePlayer alloc] init];
    player.totalTime = 200.0;
    gWideFollowPlayer = player;

    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 1194, 834)];
    UIViewController *root = [[UIViewController alloc] init];
    window.rootViewController = root;
    window.hidden = NO;
    YTMULyricsPanelViewController *vc = [[YTMULyricsPanelViewController alloc] init];
    vc.nowPlayingViewController = host;
    vc.playerViewController = (id)player;
    vc.modalPresentationStyle = UIModalPresentationFullScreen;
    [root presentViewController:vc animated:NO completion:nil];
    WideSpin(0.4);
    YTMULyricsTabOverlayView *overlay = vc.lyricsOverlayView;
    YTMUSyncedLyricsView *lyrics = overlay.syncedLyricsView;
    YTMU_ASSERT(overlay.layoutMode == YTMULyricsPanelLayoutModeWide && !lyrics.hidden, "setup: a wide panel showing synced lyrics");
    YTMU_ASSERT(!overlay.queueButton.hidden, "setup: up next is there");
    NSInteger line = 2;
    YTMU_ASSERT(WideLyricsFollow(lyrics, line, 3.0), "setup: the lyrics follow");

    // Up next, the song moving on while it shows.
    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.45);
    YTMU_ASSERT(overlay.showingQueue, "up next shows");
    WidePlayAt(line + 6.5);
    WideSpin(0.3);
    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideCheckStillFollowing(lyrics, &line, @"up next shown and hidden");

    // Hidden again before the fade had finished.
    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.08);
    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideCheckStillFollowing(lyrics, &line, @"up next toggled quickly");

    // A song picked in up next: the lyrics change while they are not shown.
    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.45);
    UITableView *table = overlay.queueView.tableView;
    [table.delegate tableView:table didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:3 inSection:0]];
    WideInstall(YTMUTestSyncedResult(@"G", @"Next Song", @"Artist", 160));
    [manager setValue:@"wide-video-2" forKey:@"activeVideoId"];
    line = 0;
    WidePlayAt(0.5);
    [[NSNotificationCenter defaultCenter] postNotificationName:YTMULyricsDidUpdateNotification object:nil];
    WideSpin(0.4);
    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideCheckStillFollowing(lyrics, &line, @"a song picked in up next");

    // The ⋯ menu and its cards.
    [overlay ytmu_presentLyricsMenu:overlay.menuButton];
    WideSpin(0.3);
    [overlay ytmu_dismissSheet];
    WideSpin(0.3);
    WideCheckStillFollowing(lyrics, &line, @"the ⋯ menu");
    [overlay ytmu_presentFontSheet];
    WideSpin(0.3);
    [overlay ytmu_dismissSheet];
    WideSpin(0.3);
    WideCheckStillFollowing(lyrics, &line, @"the text size card");
    [overlay ytmu_presentSourceMenuFromView:overlay.sourceChipButton];
    WideSpin(0.3);
    [overlay ytmu_dismissSheet];
    WideSpin(0.3);
    WideCheckStillFollowing(lyrics, &line, @"the source card");

    // Settings that re-arrange or re-dress the panel.
    NSArray<NSArray *> *settings = @[
        @[YTMULyricsWideImmersiveKey, @YES], @[YTMULyricsWideImmersiveKey, @NO],
        @[YTMULyricsWideControlsKey, @NO], @[YTMULyricsWideControlsKey, @YES],
        @[YTMULyricsWideBackgroundKey, @"animated"], @[YTMULyricsWideBackgroundKey, @"solid"], @[YTMULyricsWideBackgroundKey, @"artwork"],
        @[YTMULyricsWideAlignmentKey, @"center"], @[YTMULyricsWideAlignmentKey, @"left"],
    ];
    for (NSArray *setting in settings) {
        YTMULyricsPageSetSetting(setting[0], setting[1]);
        WideSpin(0.6);
        WideCheckStillFollowing(lyrics, &line, [NSString stringWithFormat:@"%@ = %@", setting[0], setting[1]]);
    }

    // Lyrics only with up next showing, then back.
    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.45);
    YTMULyricsPageSetSetting(YTMULyricsWideImmersiveKey, @YES);
    WideSpin(0.6);
    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideCheckStillFollowing(lyrics, &line, @"up next in lyrics-only mode");
    YTMULyricsPageSetSetting(YTMULyricsWideImmersiveKey, @NO);
    WideSpin(0.6);

    // Rotating, also with up next showing.
    WideSetPanelSize(window, vc, CGSizeMake(834, 1194));
    WideSpin(0.3);
    YTMU_ASSERT(overlay.layoutMode == YTMULyricsPanelLayoutModeTall, "portrait: the tall layout");
    WideCheckStillFollowing(lyrics, &line, @"rotated to portrait");
    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideSpin(0.45);
    WideSetPanelSize(window, vc, CGSizeMake(1194, 834));
    WideSpin(0.3);
    [overlay.queueButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    WideCheckStillFollowing(lyrics, &line, @"rotated back with up next showing");

    // Pulled down a little and let go.
    [vc ytmu_beginInteractiveDismiss];
    [vc ytmu_updateInteractiveDismiss:0.2];
    WideSpin(0.15);
    [vc ytmu_endInteractiveDismissClosing:NO];
    WideSpin(0.9);
    WideCheckStillFollowing(lyrics, &line, @"pulled down and let go");

    // The app in the background and back.
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationWillResignActiveNotification object:UIApplication.sharedApplication];
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidEnterBackgroundNotification object:UIApplication.sharedApplication];
    WideSpin(0.2);
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationWillEnterForegroundNotification object:UIApplication.sharedApplication];
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidBecomeActiveNotification object:UIApplication.sharedApplication];
    WideCheckStillFollowing(lyrics, &line, @"background and back");

    // Something else covering the panel for a while.
    UIViewController *cover = [[UIViewController alloc] init];
    cover.modalPresentationStyle = UIModalPresentationFullScreen;
    [vc presentViewController:cover animated:NO completion:nil];
    WideSpin(0.3);
    WidePlayAt(line + 4.5);
    WideSpin(0.2);
    [vc dismissViewControllerAnimated:NO completion:nil];
    WideSpin(0.1);
    WideCheckStillFollowing(lyrics, &line, @"covered by another screen");

    // Whatever holds the lyrics faded or hidden, and shown again.
    vc.view.alpha = 0.0;
    WideSpin(0.3);
    vc.view.alpha = 1.0;
    WideCheckStillFollowing(lyrics, &line, @"the panel faded out and in");
    overlay.hidden = YES;
    WideSpin(0.3);
    overlay.hidden = NO;
    WideCheckStillFollowing(lyrics, &line, @"the panel hidden and shown");

    YTMU_ASSERT(line < 160, "the song is long enough for every step (line %ld)", (long)line);
    gWideFollowPlayer = nil;
    [root dismissViewControllerAnimated:NO completion:nil];
    window.rootViewController = nil;
    window.hidden = YES;
}

// The phone: the lyrics tab's overlay is hidden whenever another tab of
// the player is picked, and the panel's sheets cover the lyrics.
YTMU_TEST(LyricsWide_lyricsKeepFollowing_onThePhone) {
    WideSettings(nil);
    [[YTMULyricsManager sharedManager] setValue:@[] forKey:@"providers"];
    WideInstall(YTMUTestSyncedResult(@"F", @"Phone Song", @"Artist", 120));
    [[YTMULyricsPlaybackState sharedState] notePlaybackTimeMs:500.0];

    // The tab overlay, mounted and hidden the way SelectableLyrics.x does.
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
    UIViewController *tabHost = [[UIViewController alloc] init];
    window.rootViewController = tabHost;
    window.hidden = NO;
    YTMULyricsTabOverlayView *overlay = [[YTMULyricsTabOverlayView alloc] initWithFrame:CGRectMake(0, 0, 390, 700)];
    [tabHost.view addSubview:overlay];
    [overlay ytmu_renderTabOverlay];
    WideSpin(0.4);
    YTMUSyncedLyricsView *lyrics = overlay.syncedLyricsView;
    YTMU_ASSERT(overlay.layoutMode == YTMULyricsPanelLayoutModeCompact && !lyrics.hidden, "setup: the phone layout showing synced lyrics");
    NSInteger line = 2;
    YTMU_ASSERT(WideLyricsFollow(lyrics, line, 3.0), "setup: the lyrics follow");
    for (int round = 0; round < 2; round++) {
        overlay.hidden = YES;   // another tab
        WideSpin(0.3);
        [[YTMULyricsPlaybackState sharedState] notePlaybackTimeMs:(line + 5) * 1000.0 + 500.0];
        WideSpin(0.2);
        overlay.hidden = NO;    // back to lyrics
        if (round == 0) [overlay ytmu_renderTabOverlay];   // the hook re-renders; the second round checks it is not needed
        WideCheckStillFollowing(lyrics, &line, round == 0 ? @"tab switch" : @"tab switch without a re-render");
    }
    [overlay ytmu_presentLyricsMenu:overlay.menuButton];
    WideSpin(0.4);
    [overlay ytmu_dismissSheet];
    WideSpin(0.4);
    WideCheckStillFollowing(lyrics, &line, @"the menu sheet");
    [overlay removeFromSuperview];
    WideSpin(0.2);
    [tabHost.view addSubview:overlay];
    WideCheckStillFollowing(lyrics, &line, @"taken off screen and put back");
    [overlay removeFromSuperview];
    window.rootViewController = nil;
    window.hidden = YES;

    // The full-screen panel at phone size.
    UIWindow *panelWindow = nil;
    YTMULyricsPanelViewController *vc = WideMakePanel(CGSizeMake(390, 844), &panelWindow, nil, nil);
    YTMULyricsTabOverlayView *panel = vc.lyricsOverlayView;
    YTMU_ASSERT_EQ_INT(panel.layoutMode, YTMULyricsPanelLayoutModePhone);
    lyrics = panel.syncedLyricsView;
    YTMU_ASSERT(WideLyricsFollow(lyrics, line, 3.0), "panel setup: the lyrics follow");
    vc.view.alpha = 0.0;
    WideSpin(0.3);
    vc.view.alpha = 1.0;
    WideCheckStillFollowing(lyrics, &line, @"the phone panel faded out and in");
    [panel ytmu_setPlayerHidden:YES animated:YES];
    WideSpin(0.7);
    WideCheckStillFollowing(lyrics, &line, @"the player put away");
    [panel ytmu_setPlayerHidden:NO animated:YES];
    WideSpin(0.7);
    WideCheckStillFollowing(lyrics, &line, @"the player brought back");
    WideSetPanelSize(panelWindow, vc, CGSizeMake(844, 390));
    WideSpin(0.3);
    WideCheckStillFollowing(lyrics, &line, @"the phone turned on its side");
    WideSetPanelSize(panelWindow, vc, CGSizeMake(390, 844));
    WideSpin(0.3);
    WideCheckStillFollowing(lyrics, &line, @"and upright again");
    WideTearDown(panelWindow);
}

#pragma mark - Karaoke fill

// How many characters of a label's text are drawn fully lit.
static NSUInteger WideLitCharacters(UILabel *label) {
    NSAttributedString *text = label.attributedText;
    __block NSUInteger lit = 0;
    if (!text.length) return 0;
    [text enumerateAttribute:NSForegroundColorAttributeName inRange:NSMakeRange(0, text.length) options:0 usingBlock:^(UIColor *color, NSRange range, __unused BOOL *stop) {
        CGFloat white = 0.0, alpha = 0.0;
        if ([color getWhite:&white alpha:&alpha] && alpha > 0.95) lit += range.length;
    }];
    return lit;
}

static UILabel *WideMainLabel(YTMUSyncedLyricsView *view, NSUInteger line) {
    NSArray *lines = [view valueForKey:@"lineViews"];
    return line < lines.count ? [lines[line] valueForKey:@"mainLabel"] : nil;
}

// The current line follows its words wherever they are timed, the way the
// lyrics scroll wherever lines are timed: there is no switch for it. A line
// timed only as a whole lights all at once (guessing from the line's length
// was what looked wrong).
YTMU_TEST(LyricsWide_karaoke_fillsTimedWords_lightsUntimedLinesWhole) {
    YTMU_ASSERT(YTMUSettingsBuiltInDefaults()[@"lyricsKaraoke"] == nil, "no karaoke setting");
    WideSettings(nil);
    [[YTMULyricsManager sharedManager] setValue:@[] forKey:@"providers"];
    // "Karaoke line N": Karaoke, line and N each sung for 300 ms from the
    // line's start; line 7 has no word times.
    YTMULyricsResult *result = YTMUTestWordTimedResult(@"Karaoke", @"Fill Song", @"Artist", 12);
    result.lines[6].words = @[];
    WideInstall(result);
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
    window.hidden = NO;
    YTMUSyncedLyricsView *view = [[YTMUSyncedLyricsView alloc] initWithFrame:CGRectMake(0, 0, 390, 600)];
    [window addSubview:view];
    view.hidden = NO;
    YTMU_ASSERT(WideLyricsFollow(view, 4, 3.0), "setup: line 4 current");
    UILabel *line = WideMainLabel(view, 4);
    YTMU_ASSERT_EQ_INT(line.attributedText.length, 14);
    [[YTMULyricsPlaybackState sharedState] notePlaybackTimeMs:4150.0];
    YTMU_ASSERT(YTMUTestWaitUntil(1.0, ^BOOL{ return WideLitCharacters(line) == 3; }),
                "half of \"Karaoke\" (%lu of 14)", (unsigned long)WideLitCharacters(line));
    [[YTMULyricsPlaybackState sharedState] notePlaybackTimeMs:4450.0];
    YTMU_ASSERT(YTMUTestWaitUntil(1.0, ^BOOL{ return WideLitCharacters(line) == 10; }),
                "\"Karaoke\" and half of \"line\" (%lu of 14)", (unsigned long)WideLitCharacters(line));
    [[YTMULyricsPlaybackState sharedState] notePlaybackTimeMs:4950.0];
    YTMU_ASSERT(YTMUTestWaitUntil(1.0, ^BOOL{ return WideLitCharacters(line) == 14; }), "all of it once the last word is sung");
    // (Other lines are dimmed by the line's alpha, not by their text.)
    [[YTMULyricsPlaybackState sharedState] notePlaybackTimeMs:6100.0];
    YTMU_ASSERT(YTMUTestWaitUntil(1.0, ^BOOL{
        return [[view valueForKey:@"activeIndex"] integerValue] == 6 && WideLitCharacters(WideMainLabel(view, 6)) == 14;
    }), "a line without word times lights whole the moment it starts");
    [[YTMULyricsPlaybackState sharedState] notePlaybackTimeMs:7050.0];
    YTMU_ASSERT(YTMUTestWaitUntil(1.0, ^BOOL{
        return [[view valueForKey:@"activeIndex"] integerValue] == 7 && WideLitCharacters(WideMainLabel(view, 7)) <= 1;
    }), "a timed line starts from its first word");
    [view removeFromSuperview];
    window.hidden = YES;
}
