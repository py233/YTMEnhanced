// The phone's lyrics panel: Apple Music's iPhone lyrics screen upright (a
// header row, the lyrics, the player and a row of tools at the bottom,
// put away while a song plays), a small wide layout on its side.
#import <UIKit/UIKit.h>
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestFakeLyricsProvider.h"
#import "Lyrics/YTMULyricsWideLayout.h"
#import "Lyrics/YTMULyricsNowPlayingControlsView.h"
#import "Lyrics/YTMULyricsTabOverlayView.h"
#import "Lyrics/YTMULyricsPanelViewController.h"
#import "Lyrics/YTMULyricsPanelSupport.h"
#import "Lyrics/YTMULyricsManager.h"
#import "Lyrics/YTMULyricsTypes.h"
#import "Lyrics/YTMULyricsPlaybackState.h"

static CGFloat PhoneControlsHeight(void) {
    return [YTMULyricsNowPlayingControlsView preferredHeightShowingVolume:NO showingRoute:NO];
}

static YTMULyricsWideLayoutSpec *PhoneSpec(CGSize size, UIEdgeInsets safe, YTMULyricsPanelLayoutMode mode, BOOL hidden, BOOL controls) {
    return [YTMULyricsWideLayoutSpec specForBounds:size safeInsets:safe mode:mode immersive:hidden showsControls:controls
                                    controlsHeight:PhoneControlsHeight() centeredLyrics:NO];
}

static BOOL PhoneInside(CGRect r, CGSize size, UIEdgeInsets safe) {
    return r.origin.x >= safe.left - 0.5 && r.origin.y >= -0.5 &&
           CGRectGetMaxX(r) <= size.width - safe.right + 0.5 && CGRectGetMaxY(r) <= size.height - safe.bottom + 0.5;
}

static BOOL PhoneApart(CGRect a, CGRect b) {
    if (CGRectIsEmpty(a) || CGRectIsEmpty(b)) return YES;
    return !CGRectIntersectsRect(CGRectInset(a, 0.5, 0.5), CGRectInset(b, 0.5, 0.5));
}

static void PhoneSpin(NSTimeInterval seconds) {
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

YTMU_TEST(LyricsPhone_spec_headerLyricsPlayerAndTools_topToBottom) {
    struct { CGSize size; UIEdgeInsets safe; const char *name; } phones[] = {
        {{390, 844}, {47, 0, 34, 0}, "iPhone 14"},
        {{430, 932}, {59, 0, 34, 0}, "iPhone 15 Pro Max"},
        {{375, 667}, {20, 0, 0, 0}, "iPhone SE"},
        {{320, 568}, {20, 0, 0, 0}, "iPhone SE (1st)"},
    };
    for (size_t i = 0; i < sizeof(phones) / sizeof(phones[0]); i++) {
        CGSize size = phones[i].size;
        UIEdgeInsets safe = phones[i].safe;
        NSString *name = @(phones[i].name);
        YTMULyricsWideLayoutSpec *spec = PhoneSpec(size, safe, YTMULyricsPanelLayoutModePhone, NO, YES);
        CGRect pieces[] = {spec.grabberFrame, spec.artworkFrame, spec.titleFrame, spec.artistFrame, spec.menuButtonFrame,
                           spec.lyricsFrame, spec.attributionFrame, spec.controlsFrame, spec.toolRowFrame, spec.routeButtonFrame};
        for (size_t p = 0; p < sizeof(pieces) / sizeof(pieces[0]); p++) {
            YTMU_ASSERT(!CGRectIsEmpty(pieces[p]) && PhoneInside(pieces[p], size, safe), "%@: piece %zu outside the screen: %@", name, p, NSStringFromCGRect(pieces[p]));
            YTMU_ASSERT(CGRectEqualToRect(CGRectIntegral(pieces[p]), pieces[p]) || p == 2 || p == 3, "%@: piece %zu off whole points: %@", name, p, NSStringFromCGRect(pieces[p]));
        }
        YTMU_ASSERT(CGRectGetMinY(spec.grabberFrame) >= safe.top, "%@: grabber under the status bar", name);
        YTMU_ASSERT(CGRectGetMaxY(spec.grabberFrame) <= CGRectGetMinY(spec.artworkFrame) + 0.5, "%@: grabber above the header", name);
        YTMU_ASSERT(spec.artworkFrame.size.width == 52 && spec.artworkFrame.size.height == 52, "%@: small square cover", name);
        YTMU_ASSERT(CGRectGetMinX(spec.titleFrame) > CGRectGetMaxX(spec.artworkFrame) && CGRectGetMaxX(spec.titleFrame) < CGRectGetMinX(spec.menuButtonFrame),
                    "%@: cover, title, ⋯ in a row", name);
        YTMU_ASSERT(CGRectGetMinY(spec.lyricsFrame) > CGRectGetMaxY(spec.artworkFrame), "%@: lyrics under the header", name);
        YTMU_ASSERT(CGRectGetMaxY(spec.lyricsFrame) <= CGRectGetMinY(spec.attributionFrame), "%@: attribution under the lyrics", name);
        YTMU_ASSERT(CGRectGetMaxY(spec.attributionFrame) <= CGRectGetMinY(spec.controlsFrame), "%@: player under the attribution", name);
        YTMU_ASSERT(CGRectGetMaxY(spec.controlsFrame) <= CGRectGetMinY(spec.toolRowFrame), "%@: tools under the player", name);
        YTMU_ASSERT(spec.controlsFrame.size.height == PhoneControlsHeight(), "%@: the player gets its height", name);
        YTMU_ASSERT(spec.lyricsFrame.size.height >= 250, "%@: room for the lyrics: %.0f", name, spec.lyricsFrame.size.height);
        YTMU_ASSERT(CGRectGetMaxY(spec.toolRowFrame) >= size.height - safe.bottom - 16, "%@: the row sits at the bottom", name);
        YTMU_ASSERT(CGRectGetMinX(spec.toolRowFrame) == CGRectGetMinX(spec.lyricsFrame) && CGRectGetMaxX(spec.toolRowFrame) == CGRectGetMaxX(spec.lyricsFrame),
                    "%@: row as wide as the lyrics", name);
        // Five buttons: source, size, translation, AirPlay, up next.
        NSMutableArray<NSValue *> *row = [spec.toolButtonFrames mutableCopy];
        YTMU_ASSERT_EQ_INT(row.count, YTMULyricsWideToolButtonCount);
        [row insertObject:@(spec.routeButtonFrame) atIndex:3];
        for (NSUInteger a = 0; a < row.count; a++) {
            CGRect frame = row[a].CGRectValue;
            YTMU_ASSERT(frame.size.width == spec.toolButtonSide && spec.toolButtonSide >= 36, "%@: a thumb-sized button", name);
            YTMU_ASSERT(CGRectContainsRect(CGRectInset(spec.toolRowFrame, -0.5, -0.5), frame), "%@: button %lu in the row", name, (unsigned long)a);
            if (a > 0) YTMU_ASSERT(CGRectGetMinX(frame) > CGRectGetMaxX(row[a - 1].CGRectValue) + 8, "%@: buttons %lu and %lu apart", name, (unsigned long)a - 1, (unsigned long)a);
        }
        YTMU_ASSERT(CGRectIsEmpty(spec.immersiveButtonFrame), "%@: no lyrics-only toggle", name);

        // Put away: the lyrics reach the bottom, the player stays put to fade.
        YTMULyricsWideLayoutSpec *away = PhoneSpec(size, safe, YTMULyricsPanelLayoutModePhone, YES, YES);
        YTMU_ASSERT(CGRectEqualToRect(away.controlsFrame, spec.controlsFrame) && CGRectEqualToRect(away.toolRowFrame, spec.toolRowFrame),
                    "%@: the player fades where it is", name);
        YTMU_ASSERT(CGRectGetMinY(away.lyricsFrame) == CGRectGetMinY(spec.lyricsFrame) && away.lyricsFrame.size.width == spec.lyricsFrame.size.width,
                    "%@: the lyrics keep their top and width (no re-wrap)", name);
        YTMU_ASSERT(CGRectGetMaxY(away.lyricsFrame) > CGRectGetMaxY(spec.controlsFrame), "%@: and grow down over the player's place", name);
        YTMU_ASSERT(CGRectGetMaxY(away.attributionFrame) >= CGRectGetMaxY(spec.toolRowFrame) - 0.5, "%@: attribution at the bottom", name);

        // Without the player: the tools alone at the bottom.
        YTMULyricsWideLayoutSpec *bare = PhoneSpec(size, safe, YTMULyricsPanelLayoutModePhone, NO, NO);
        YTMU_ASSERT(CGRectIsEmpty(bare.controlsFrame) && CGRectEqualToRect(bare.toolRowFrame, spec.toolRowFrame), "%@: no player, same row", name);
        YTMU_ASSERT(CGRectGetMaxY(bare.attributionFrame) <= CGRectGetMinY(bare.toolRowFrame) && bare.lyricsFrame.size.height > spec.lyricsFrame.size.height,
                    "%@: lyrics take the player's room", name);
    }
}

YTMU_TEST(LyricsPhone_spec_onItsSide_coverLeft_lyricsRight_toolsAtTheEdge) {
    struct { CGSize size; UIEdgeInsets safe; const char *name; } phones[] = {
        {{844, 390}, {0, 47, 21, 47}, "iPhone 14"},
        {{932, 430}, {0, 59, 21, 59}, "iPhone 15 Pro Max"},
        {{667, 375}, {0, 0, 0, 0}, "iPhone SE"},
        {{568, 320}, {0, 0, 0, 0}, "iPhone SE (1st)"},
    };
    for (size_t i = 0; i < sizeof(phones) / sizeof(phones[0]); i++) {
        CGSize size = phones[i].size;
        UIEdgeInsets safe = phones[i].safe;
        NSString *name = @(phones[i].name);
        YTMULyricsWideLayoutSpec *spec = PhoneSpec(size, safe, YTMULyricsPanelLayoutModePhoneWide, NO, YES);
        CGRect pieces[] = {spec.artworkFrame, spec.titleFrame, spec.menuButtonFrame, spec.controlsFrame, spec.lyricsFrame, spec.attributionFrame,
                           spec.immersiveButtonFrame, spec.routeButtonFrame};
        for (size_t p = 0; p < sizeof(pieces) / sizeof(pieces[0]); p++) {
            YTMU_ASSERT(!CGRectIsEmpty(pieces[p]) && PhoneInside(pieces[p], size, safe), "%@: piece %zu outside the safe area: %@", name, p, NSStringFromCGRect(pieces[p]));
        }
        YTMU_ASSERT(spec.artworkFrame.size.width >= 72, "%@: a cover: %.0f", name, spec.artworkFrame.size.width);
        YTMU_ASSERT(CGRectGetMaxY(spec.artworkFrame) < CGRectGetMinY(spec.titleFrame) && CGRectGetMaxY(spec.titleFrame) <= CGRectGetMinY(spec.controlsFrame),
                    "%@: cover, title, player down the left", name);
        YTMU_ASSERT(CGRectGetMaxX(spec.controlsFrame) < CGRectGetMinX(spec.lyricsFrame), "%@: lyrics right of the player", name);
        YTMU_ASSERT(spec.lyricsFrame.size.width >= 200, "%@: lyrics column %.0f wide", name, spec.lyricsFrame.size.width);
        YTMU_ASSERT(CGRectGetMinY(spec.lyricsFrame) >= CGRectGetMaxY(spec.grabberFrame) || !CGRectIntersectsRect(spec.lyricsFrame, spec.grabberFrame),
                    "%@: the grabber is not over the lyrics", name);
        NSMutableArray<NSValue *> *tools = [spec.toolButtonFrames mutableCopy];
        [tools insertObject:@(spec.routeButtonFrame) atIndex:3];
        [tools addObject:@(spec.immersiveButtonFrame)];
        for (NSUInteger a = 0; a < tools.count; a++) {
            CGRect frame = tools[a].CGRectValue;
            YTMU_ASSERT(PhoneInside(frame, size, safe), "%@: tool %lu outside", name, (unsigned long)a);
            YTMU_ASSERT(CGRectGetMinX(frame) >= CGRectGetMaxX(spec.lyricsFrame), "%@: tool %lu over the lyrics", name, (unsigned long)a);
            for (NSUInteger b = a + 1; b < tools.count; b++) {
                YTMU_ASSERT(PhoneApart(frame, tools[b].CGRectValue), "%@: tools %lu and %lu overlap", name, (unsigned long)a, (unsigned long)b);
            }
        }
        YTMULyricsWideLayoutSpec *only = PhoneSpec(size, safe, YTMULyricsPanelLayoutModePhoneWide, YES, YES);
        YTMU_ASSERT(CGRectIsEmpty(only.controlsFrame) && only.artworkFrame.size.width < 60, "%@: lyrics only shrinks the cover to a header", name);
        YTMU_ASSERT(PhoneInside(only.lyricsFrame, size, safe) && only.lyricsFrame.size.height >= 180, "%@: and the lyrics take the page", name);
    }
}

#pragma mark - The panel

@interface YTMUPhoneFakeNowPlaying : NSObject
@property (nonatomic) BOOL playingState;
@end

@implementation YTMUPhoneFakeNowPlaying
- (void)didTapPlayButton { self.playingState = !self.playingState; }
- (BOOL)isPlaying { return self.playingState; }
@end

static YTMULyricsPanelViewController *PhonePanel(CGSize size, id nowPlaying, UIWindow **outWindow) {
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, size.width, size.height)];
    YTMULyricsPanelViewController *vc = [[YTMULyricsPanelViewController alloc] init];
    vc.nowPlayingViewController = nowPlaying;
    window.rootViewController = vc;
    window.hidden = NO;
    vc.view.frame = window.bounds;
    [vc.view layoutIfNeeded];
    PhoneSpin(0.25);
    *outWindow = window;
    return vc;
}

static void PhoneInstallLyrics(void) {
    YTMUTestSetSettings(@{@"lyricsTranslationEnabled": @NO, @"lyricsRomanization": @NO, @"translationProvider": @"google"});
    YTMULyricsManager *manager = [YTMULyricsManager sharedManager];
    [manager setValue:@[] forKey:@"providers"];
    [manager setValue:YTMUTestSyncedResult(@"P", @"Phone Song", @"Artist", 30) forKey:@"currentResult"];
    [manager setValue:@(YTMULyricsFetchStateDone) forKey:@"state"];
    [[NSNotificationCenter defaultCenter] postNotificationName:YTMULyricsDidUpdateNotification object:manager];
}

static void PhonePostPlaying(id controller, BOOL playing) {
    [[NSNotificationCenter defaultCenter] postNotificationName:YTMULyricsAppPlayingDidChangeNotification
                                                        object:controller
                                                      userInfo:@{YTMULyricsAppPlayingKey: @(playing)}];
}

YTMU_TEST(LyricsPhone_player_goesAwayWhilePlaying_andComesBack) {
    PhoneInstallLyrics();
    YTMUPhoneFakeNowPlaying *nowPlaying = [[YTMUPhoneFakeNowPlaying alloc] init];
    nowPlaying.playingState = YES;
    UIWindow *window = nil;
    YTMULyricsPanelViewController *vc = PhonePanel(CGSizeMake(390, 844), nowPlaying, &window);
    YTMULyricsTabOverlayView *overlay = vc.lyricsOverlayView;
    YTMU_ASSERT_EQ_INT(overlay.layoutMode, YTMULyricsPanelLayoutModePhone);
    CGRect shownLyrics = overlay.syncedLyricsView.frame;
    YTMU_ASSERT(!overlay.playerHidden && overlay.controlsView.alpha > 0.99 && overlay.translateButton.alpha > 0.99, "the player shows first");

    // Left alone while a song plays, it goes.
    overlay.playerIdleSeconds = 0.2;
    [overlay ytmu_setPlayerHidden:NO animated:NO];   // restart the wait at the short interval
    YTMU_ASSERT(YTMUTestWaitUntil(2.0, ^BOOL{ return overlay.playerHidden; }), "put away after the idle time");
    PhoneSpin(0.7);
    YTMU_ASSERT(overlay.controlsView.alpha < 0.01 && overlay.translateButton.alpha < 0.01 && overlay.sourceChipButton.alpha < 0.01,
                "player and tools faded out");
    YTMU_ASSERT(!overlay.controlsView.userInteractionEnabled && !overlay.translateButton.userInteractionEnabled, "and untouchable");
    YTMU_ASSERT(CGRectGetMaxY(overlay.syncedLyricsView.frame) > CGRectGetMaxY(shownLyrics) + 100, "the lyrics take the room: %@ was %@",
                NSStringFromCGRect(overlay.syncedLyricsView.frame), NSStringFromCGRect(shownLyrics));
    YTMU_ASSERT(CGRectGetMinY(overlay.syncedLyricsView.frame) == CGRectGetMinY(shownLyrics), "from the same top");
    YTMU_ASSERT(overlay.syncedLyricsView.fontScale == YTMULyricsPanelFontScale(YTMULyricsPanelLayoutModePhone, NO), "at the same size");

    // Paused from anywhere: it comes back and stays.
    nowPlaying.playingState = NO;
    PhonePostPlaying(nowPlaying, NO);
    YTMU_ASSERT(!overlay.playerHidden, "a pause brings the player back");
    PhoneSpin(0.8);
    YTMU_ASSERT(!overlay.playerHidden && overlay.controlsView.alpha > 0.99, "and it stays while paused");
    YTMU_ASSERT(CGRectEqualToRect(overlay.syncedLyricsView.frame, shownLyrics), "the lyrics make room again");

    // Playing again: it goes again.
    nowPlaying.playingState = YES;
    PhonePostPlaying(nowPlaying, YES);
    YTMU_ASSERT(YTMUTestWaitUntil(2.0, ^BOOL{ return overlay.playerHidden; }), "playing again puts it away again");

    // Never while a menu is open.
    [overlay ytmu_setPlayerHidden:NO animated:NO];
    [overlay ytmu_presentLyricsMenu:overlay.menuButton];
    PhoneSpin(0.6);
    YTMU_ASSERT(!overlay.playerHidden, "the player stays while the menu is open");
    [overlay ytmu_dismissSheet];
    PhoneSpin(0.3);
    [overlay ytmu_playerIdleTimerFired:nil];
    YTMU_ASSERT(overlay.playerHidden, "and goes once it is closed");

    // On its side there is room: nothing goes away.
    CGRect frame = CGRectMake(0, 0, 844, 390);
    window.frame = frame;
    vc.view.frame = frame;
    [vc.view layoutIfNeeded];
    PhoneSpin(0.2);
    YTMU_ASSERT_EQ_INT(overlay.layoutMode, YTMULyricsPanelLayoutModePhoneWide);
    YTMU_ASSERT(!overlay.playerHidden && overlay.controlsView.alpha > 0.99, "a phone on its side shows its player");
    [overlay ytmu_playerIdleTimerFired:nil];
    PhoneSpin(0.6);
    YTMU_ASSERT(!overlay.playerHidden, "and keeps it");
    [overlay ytmu_setPlayerHidden:YES animated:NO];
    YTMU_ASSERT(!overlay.playerHidden, "putting it away is only for an upright phone");

    window.rootViewController = nil;
    window.hidden = YES;
}

YTMU_TEST(LyricsPhone_menu_isABottomSheet_withThePlayerSwitch_andNoLyricsOnly) {
    PhoneInstallLyrics();
    UIWindow *window = nil;
    YTMULyricsPanelViewController *vc = PhonePanel(CGSizeMake(390, 844), nil, &window);
    YTMULyricsTabOverlayView *overlay = vc.lyricsOverlayView;
    [overlay ytmu_presentLyricsMenu:overlay.menuButton];
    PhoneSpin(0.3);
    YTMU_ASSERT(!overlay.sheetIsCard, "a bottom sheet");
    NSMutableSet *tags = [NSMutableSet set];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:overlay.sheetContentView];
    while (queue.count) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([view isKindOfClass:[UISwitch class]]) [tags addObject:@(view.tag)];
        [queue addObjectsFromArray:view.subviews];
    }
    YTMU_ASSERT([tags containsObject:@5], "the player switch");
    YTMU_ASSERT(![tags containsObject:@6], "no lyrics-only switch upright");
    [overlay ytmu_dismissSheet];
    PhoneSpin(0.3);

    // Switching the player off leaves the tools.
    YTMULyricsPageSetSetting(YTMULyricsWideControlsKey, @NO);
    PhoneSpin(0.6);
    YTMU_ASSERT(overlay.controlsView.hidden && !overlay.translateButton.hidden, "player off, tools on");
    YTMU_ASSERT(CGRectGetMaxY(overlay.attributionLabel.frame) <= CGRectGetMinY(overlay.translateButton.frame), "attribution over the tools");
    YTMULyricsPageSetSetting(YTMULyricsWideControlsKey, @YES);
    PhoneSpin(0.6);
    YTMU_ASSERT(!overlay.controlsView.hidden && overlay.controlsView.alpha > 0.99, "and back");

    window.rootViewController = nil;
    window.hidden = YES;
}
