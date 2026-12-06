#import "YTMULyricsQueue.h"
#import "YTMULyricsTypes.h"
#import "YTMULyricsPanelSupport.h"
#import "YTMULyricsArtwork.h"
#import "YTMULyricsWideLayout.h"
#import "../Utils/YTMUKVC.h"
#import "../Utils/YTMUWeakProxy.h"
#import <objc/runtime.h>

#pragma mark - Runtime calls

// The type code of an integer argument or return value, without the
// qualifiers (const, in, out, …) an encoding may start with; 0 otherwise.
static char YTMULyricsQueueIntegerCode(const char *type) {
    if (!type) return 0;
    while (*type && strchr("rnNoORV", *type)) type++;
    if (!type[0] || type[1]) return 0;
    return strchr("qQiIlL", type[0]) ? type[0] : 0;
}

static BOOL YTMULyricsQueueTypeIs(const char *type, char code) {
    if (!type) return NO;
    while (*type && strchr("rnNoORV", *type)) type++;
    return type[0] == code && !type[1];
}

static BOOL YTMULyricsQueueReadInteger(id target, SEL selector, NSInteger *value) {
    if (!target || ![target respondsToSelector:selector]) return NO;
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    if (signature.numberOfArguments != 2) return NO;
    char code = YTMULyricsQueueIntegerCode(signature.methodReturnType);
    IMP imp = [target methodForSelector:selector];
    if (!code || !imp) return NO;
    switch (code) {
        case 'q': *value = (NSInteger)((long long (*)(id, SEL))imp)(target, selector); break;
        case 'Q': *value = (NSInteger)((unsigned long long (*)(id, SEL))imp)(target, selector); break;
        case 'i': case 'l': *value = (NSInteger)((int (*)(id, SEL))imp)(target, selector); break;
        default: *value = (NSInteger)((unsigned int (*)(id, SEL))imp)(target, selector); break;
    }
    return YES;
}

// YES when `selector` takes one integer and returns `returnCode`.
static BOOL YTMULyricsQueueTakesIndex(id target, SEL selector, char returnCode, char *argumentCode) {
    if (!target || ![target respondsToSelector:selector]) return NO;
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    if (signature.numberOfArguments != 3 || !YTMULyricsQueueTypeIs(signature.methodReturnType, returnCode)) return NO;
    char code = YTMULyricsQueueIntegerCode([signature getArgumentTypeAtIndex:2]);
    if (!code) return NO;
    if (argumentCode) *argumentCode = code;
    return YES;
}

static id YTMULyricsQueueItemAtIndex(id controller, NSInteger index) {
    SEL selector = NSSelectorFromString(@"queueItemAtIndex:");
    char code = 0;
    if (!YTMULyricsQueueTakesIndex(controller, selector, '@', &code)) return nil;
    IMP imp = [controller methodForSelector:selector];
    if (code == 'q' || code == 'Q') return ((id (*)(id, SEL, long long))imp)(controller, selector, (long long)index);
    return ((id (*)(id, SEL, int))imp)(controller, selector, (int)index);
}

BOOL YTMULyricsQueueControllerIsUsable(id controller) {
    if (!controller) return NO;
    NSInteger ignored = 0;
    return YTMULyricsQueueReadInteger(controller, NSSelectorFromString(@"queueCount"), &ignored) &&
           YTMULyricsQueueReadInteger(controller, NSSelectorFromString(@"nowPlayingIndex"), &ignored) &&
           YTMULyricsQueueTakesIndex(controller, NSSelectorFromString(@"queueItemAtIndex:"), '@', NULL) &&
           YTMULyricsQueueTakesIndex(controller, NSSelectorFromString(@"playItemAtIndex:"), 'v', NULL);
}

BOOL YTMULyricsQueuePlayItem(id controller, NSInteger index) {
    SEL selector = NSSelectorFromString(@"playItemAtIndex:");
    char code = 0;
    if (index < 0 || !YTMULyricsQueueControllerIsUsable(controller) || !YTMULyricsQueueTakesIndex(controller, selector, 'v', &code)) return NO;
    NSInteger count = 0;
    YTMULyricsQueueReadInteger(controller, NSSelectorFromString(@"queueCount"), &count);
    if (index >= count) return NO;
    IMP imp = [controller methodForSelector:selector];
    if (code == 'q' || code == 'Q') ((void (*)(id, SEL, long long))imp)(controller, selector, (long long)index);
    else ((void (*)(id, SEL, int))imp)(controller, selector, (int)index);
    return YES;
}

#pragma mark - Reordering

static BOOL YTMULyricsQueueIsBoolCode(const char *type) {
    return YTMULyricsQueueTypeIs(type, 'B') || YTMULyricsQueueTypeIs(type, 'c');
}

// -queueItemAtIndexPath:, -canMoveItemAtIndexPath:toIndexPath: and
// -moveItemAtIndexPath:toIndexPath:userTriggered: with the expected types.
static BOOL YTMULyricsQueueHasMoveCalls(id controller) {
    SEL atPath = NSSelectorFromString(@"queueItemAtIndexPath:");
    SEL canMove = NSSelectorFromString(@"canMoveItemAtIndexPath:toIndexPath:");
    SEL move = NSSelectorFromString(@"moveItemAtIndexPath:toIndexPath:userTriggered:");
    if (![controller respondsToSelector:atPath] || ![controller respondsToSelector:canMove] || ![controller respondsToSelector:move]) return NO;
    NSMethodSignature *signature = [controller methodSignatureForSelector:atPath];
    if (signature.numberOfArguments != 3 || !YTMULyricsQueueTypeIs(signature.methodReturnType, '@') ||
        !YTMULyricsQueueTypeIs([signature getArgumentTypeAtIndex:2], '@')) return NO;
    signature = [controller methodSignatureForSelector:canMove];
    if (signature.numberOfArguments != 4 || !YTMULyricsQueueIsBoolCode(signature.methodReturnType) ||
        !YTMULyricsQueueTypeIs([signature getArgumentTypeAtIndex:2], '@') ||
        !YTMULyricsQueueTypeIs([signature getArgumentTypeAtIndex:3], '@')) return NO;
    signature = [controller methodSignatureForSelector:move];
    return signature.numberOfArguments == 5 && YTMULyricsQueueTypeIs(signature.methodReturnType, 'v') &&
           YTMULyricsQueueTypeIs([signature getArgumentTypeAtIndex:2], '@') &&
           YTMULyricsQueueTypeIs([signature getArgumentTypeAtIndex:3], '@') &&
           YTMULyricsQueueIsBoolCode([signature getArgumentTypeAtIndex:4]);
}

BOOL YTMULyricsQueueControllerCanReorder(id controller) {
    return YTMULyricsQueueControllerIsUsable(controller) && YTMULyricsQueueHasMoveCalls(controller);
}

// The app's queue UI has the songs in section 0 and, after a header, the
// autoplay songs in section 1; -queueItemAtIndex: counts through both. An
// index is placed in the section whose item is that very object, so a
// guess that does not hold moves nothing.
static NSIndexPath *YTMULyricsQueueIndexPathForIndex(id controller, NSInteger index) {
    NSInteger count = 0;
    if (index < 0 || !YTMULyricsQueueReadInteger(controller, NSSelectorFromString(@"queueCount"), &count) || index >= count) return nil;
    id item = YTMULyricsQueueItemAtIndex(controller, index);
    if (!item) return nil;
    NSInteger mainCount = -1;
    NSInteger header = -1;
    BOOL knowsMain = YTMULyricsQueueReadInteger(controller, NSSelectorFromString(@"queueItemsCountWithoutAdditionalContents"), &mainCount) && mainCount >= 0;
    BOOL knowsHeader = YTMULyricsQueueReadInteger(controller, NSSelectorFromString(@"indexOfAdditionalContentHeader"), &header) && header >= 0;
    NSMutableArray<NSIndexPath *> *guesses = [NSMutableArray array];
    if (!knowsMain || index < mainCount) [guesses addObject:[NSIndexPath indexPathForRow:index inSection:0]];
    if (knowsHeader && index > header) [guesses addObject:[NSIndexPath indexPathForRow:index - header - 1 inSection:1]];
    SEL atPath = NSSelectorFromString(@"queueItemAtIndexPath:");
    IMP imp = [controller methodForSelector:atPath];
    for (NSIndexPath *path in guesses) {
        id found = nil;
        // A private call that may index an array: an index path it does not
        // expect must not take the app down.
        @try {
            found = ((id (*)(id, SEL, id))imp)(controller, atPath, path);
        } @catch (NSException *exception) {
            YTMULyricsLog(@"panel queue indexPath %ld-%ld refused: %@", (long)path.section, (long)path.row, exception.name);
            found = nil;
        }
        if (found == item) return path;
    }
    return nil;
}

BOOL YTMULyricsQueueMoveItem(id controller, NSInteger from, NSInteger to, BOOL commit) {
    if (from == to || !YTMULyricsQueueControllerCanReorder(controller)) return NO;
    NSIndexPath *source = YTMULyricsQueueIndexPathForIndex(controller, from);
    NSIndexPath *destination = YTMULyricsQueueIndexPathForIndex(controller, to);
    if (!source || !destination) return NO;
    SEL canMove = NSSelectorFromString(@"canMoveItemAtIndexPath:toIndexPath:");
    BOOL allowed = NO;
    @try {
        allowed = ((BOOL (*)(id, SEL, id, id))[controller methodForSelector:canMove])(controller, canMove, source, destination);
    } @catch (NSException *exception) {
        allowed = NO;
    }
    if (!allowed || !commit) return allowed;
    SEL move = NSSelectorFromString(@"moveItemAtIndexPath:toIndexPath:userTriggered:");
    ((void (*)(id, SEL, id, id, BOOL))[controller methodForSelector:move])(controller, move, source, destination, YES);
    return YES;
}

#pragma mark - Loading more

// The answer of a no-argument BOOL method; NO when there is no such method.
static BOOL YTMULyricsQueueAsk(id target, NSString *name, BOOL *answer) {
    SEL selector = NSSelectorFromString(name);
    if (!target || ![target respondsToSelector:selector]) return NO;
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    if (signature.numberOfArguments != 2 || !YTMULyricsQueueIsBoolCode(signature.methodReturnType)) return NO;
    *answer = ((signed char (*)(id, SEL))[target methodForSelector:selector])(target, selector) != 0;
    return YES;
}

// Calls a no-argument void method; NO when there is no such method.
static BOOL YTMULyricsQueueSend(id target, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (!target || ![target respondsToSelector:selector]) return NO;
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    if (signature.numberOfArguments != 2 || !YTMULyricsQueueTypeIs(signature.methodReturnType, 'v')) return NO;
    ((void (*)(id, SEL))[target methodForSelector:selector])(target, selector);
    return YES;
}

// What the app's own list does when its last (or first) rows come on
// screen: the next page of a playlist or radio, or, once there is none, the
// autoplay section it holds back until then. -fetchNextItems and
// -fetchPreviousItems return at once while a request is out.
BOOL YTMULyricsQueueRequestMore(id controller, BOOL earlier) {
    if (!YTMULyricsQueueControllerIsUsable(controller)) return NO;
    BOOL more = NO;
    if (earlier) {
        return YTMULyricsQueueAsk(controller, @"hasPreviousContinuation", &more) && more &&
               YTMULyricsQueueSend(controller, @"fetchPreviousItems");
    }
    if (YTMULyricsQueueAsk(controller, @"hasNextContinuation", &more) && more) {
        return YTMULyricsQueueSend(controller, @"fetchNextItems");
    }
    BOOL pending = NO;
    return YTMULyricsQueueAsk(controller, @"hasPendingAutomixPreviewRenderer", &pending) && pending &&
           YTMULyricsQueueSend(controller, @"fetchAutoplaySectionIfNeeded");
}

#pragma mark - Finding the queue

static id YTMULyricsQueueControllerOf(id object) {
    if (!object) return nil;
    if (YTMULyricsQueueControllerIsUsable(object)) return object;
    if (![object respondsToSelector:NSSelectorFromString(@"queueController")]) return nil;
    id controller = YTMUSafeValueForKey(object, @"queueController");
    return YTMULyricsQueueControllerIsUsable(controller) ? controller : nil;
}

static id YTMULyricsQueueControllerInWindow(UIWindow *window) {
    UIViewController *root = window.rootViewController;
    if (!root) return nil;
    NSMutableArray<UIViewController *> *pending = [NSMutableArray arrayWithObject:root];
    NSHashTable *seen = [NSHashTable weakObjectsHashTable];
    id fallback = nil;
    NSUInteger visited = 0;
    Class watchClass = NSClassFromString(@"YTMWatchViewController");
    while (pending.count && visited < 400) {
        UIViewController *controller = pending.firstObject;
        [pending removeObjectAtIndex:0];
        if ([seen containsObject:controller]) continue;
        [seen addObject:controller];
        visited++;
        id queue = YTMULyricsQueueControllerOf(controller);
        if (queue) {
            // The watch page owns the queue the player plays; anything else
            // (a mini player, a carousel) only shares it.
            if (watchClass && [controller isKindOfClass:watchClass]) return queue;
            if (!fallback) fallback = queue;
        }
        [pending addObjectsFromArray:controller.childViewControllers];
        if (controller.presentedViewController) [pending addObject:controller.presentedViewController];
    }
    return fallback;
}

id YTMULyricsFindQueueController(NSArray *candidates, UIWindow *searchWindow) {
    for (id candidate in candidates) {
        id found = YTMULyricsQueueControllerOf(candidate);
        if (found) return found;
        if ([candidate respondsToSelector:@selector(delegate)]) {
            found = YTMULyricsQueueControllerOf(YTMUSafeValueForKey(candidate, @"delegate"));
            if (found) return found;
        }
        if ([candidate isKindOfClass:[UIViewController class]]) {
            for (UIViewController *parent = [(UIViewController *)candidate parentViewController]; parent; parent = parent.parentViewController) {
                found = YTMULyricsQueueControllerOf(parent);
                if (found) return found;
            }
            for (UIViewController *presenter = [(UIViewController *)candidate presentingViewController]; presenter; presenter = presenter.presentingViewController) {
                found = YTMULyricsQueueControllerOf(presenter);
                if (found) return found;
            }
        }
    }
    return searchWindow ? YTMULyricsQueueControllerInWindow(searchWindow) : nil;
}

#pragma mark - Reading songs

static NSString *YTMULyricsQueueTrimmed(NSString *text) {
    return [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

// Text of a YTIFormattedString (or a plain string).
static NSString *YTMULyricsQueueText(id value) {
    if (!value) return @"";
    if ([value isKindOfClass:[NSString class]]) return YTMULyricsQueueTrimmed(value);
    SEL plain = NSSelectorFromString(@"stringWithFormattingRemoved");
    if ([value respondsToSelector:plain]) {
        NSMethodSignature *signature = [value methodSignatureForSelector:plain];
        if (signature.numberOfArguments == 2 && YTMULyricsQueueTypeIs(signature.methodReturnType, '@')) {
            id text = ((id (*)(id, SEL))[value methodForSelector:plain])(value, plain);
            if ([text isKindOfClass:[NSString class]] && [(NSString *)text length]) return YTMULyricsQueueTrimmed(text);
        }
    }
    id runs = YTMUSafeValueForKey(value, @"runsArray");
    if ([runs isKindOfClass:[NSArray class]]) {
        NSMutableString *joined = [NSMutableString string];
        for (id run in (NSArray *)runs) {
            id text = YTMUSafeValueForKey(run, @"text");
            if ([text isKindOfClass:[NSString class]]) [joined appendString:text];
        }
        if (joined.length) return YTMULyricsQueueTrimmed(joined);
    }
    id simple = YTMUSafeValueForKey(value, @"simpleText");
    return [simple isKindOfClass:[NSString class]] ? YTMULyricsQueueTrimmed(simple) : @"";
}

static NSString *YTMULyricsQueueThumbnailURL(id renderer) {
    id thumbnails = YTMUSafeValueForKeyPath(renderer, @"thumbnail.thumbnailsArray");
    if (![thumbnails isKindOfClass:[NSArray class]]) return nil;
    NSString *best = nil;
    double bestWidth = -1;
    NSString *smallEnough = nil;
    double smallEnoughWidth = DBL_MAX;
    for (id thumbnail in (NSArray *)thumbnails) {
        id url = YTMUSafeValueForKey(thumbnail, @"URL") ?: YTMUSafeValueForKey(thumbnail, @"url");
        if (![url isKindOfClass:[NSString class]] || ![(NSString *)url length]) continue;
        id widthValue = YTMUSafeValueForKey(thumbnail, @"width");
        double width = [widthValue respondsToSelector:@selector(doubleValue)] ? [widthValue doubleValue] : 0;
        if (width >= bestWidth) { bestWidth = width; best = url; }
        // A row shows the cover at 44 pt: the smallest one that is sharp at 3×.
        if (width >= 120 && width < smallEnoughWidth) { smallEnoughWidth = width; smallEnough = url; }
    }
    NSString *chosen = smallEnough ?: best;
    if ([chosen hasPrefix:@"//"]) chosen = [@"https:" stringByAppendingString:chosen];
    NSURL *resized = YTMULyricsArtworkResizedURL(chosen, 160);
    return resized.absoluteString ?: chosen;
}

@interface YTMULyricsQueueEntry ()
@property (nonatomic, readwrite) NSInteger index;
@property (nonatomic, readwrite, copy) NSString *videoId;
@property (nonatomic, readwrite, copy) NSString *title;
@property (nonatomic, readwrite, copy) NSString *artist;
@property (nonatomic, readwrite, copy) NSString *duration;
@property (nonatomic, readwrite, copy) NSString *thumbnailURL;
@end

@implementation YTMULyricsQueueEntry
@end

@interface YTMULyricsQueueSnapshot ()
@property (nonatomic, readwrite, copy) NSArray<YTMULyricsQueueEntry *> *entries;
@property (nonatomic, readwrite) NSInteger nowPlayingIndex;
@property (nonatomic, readwrite, copy) NSString *signature;
@property (nonatomic, readwrite) NSUInteger nowPlayingRow;
@property (nonatomic, readwrite) NSInteger queueCount;
@property (nonatomic, readwrite) NSInteger windowStart;
@property (nonatomic, readwrite) NSInteger windowEnd;
@end

@implementation YTMULyricsQueueSnapshot
@end

YTMULyricsQueueSnapshot *YTMULyricsQueueSnapshotFromController(id controller, NSUInteger limit) {
    return YTMULyricsQueueSnapshotAround(controller, limit / 5, limit - limit / 5);
}

YTMULyricsQueueSnapshot *YTMULyricsQueueSnapshotAround(id controller, NSUInteger before, NSUInteger after) {
    NSUInteger limit = before + after;
    if (!YTMULyricsQueueControllerIsUsable(controller) || limit == 0) return nil;
    NSInteger count = 0;
    NSInteger nowPlaying = -1;
    YTMULyricsQueueReadInteger(controller, NSSelectorFromString(@"queueCount"), &count);
    if (!YTMULyricsQueueReadInteger(controller, NSSelectorFromString(@"nowPlayingIndex"), &nowPlaying) || nowPlaying >= count) nowPlaying = -1;
    count = MAX((NSInteger)0, count);

    // A long queue: some of what was played, then what comes.
    NSInteger start = 0;
    NSInteger end = count;
    if ((NSUInteger)count > limit) {
        start = MAX((NSInteger)0, (nowPlaying < 0 ? 0 : nowPlaying) - (NSInteger)before);
        end = MIN(count, start + (NSInteger)limit);
        start = MAX((NSInteger)0, end - (NSInteger)limit);
    }

    NSMutableArray<YTMULyricsQueueEntry *> *entries = [NSMutableArray array];
    NSMutableString *signature = [NSMutableString stringWithFormat:@"%ld|%ld", (long)count, (long)nowPlaying];
    NSUInteger nowPlayingRow = NSNotFound;
    for (NSInteger idx = start; idx < end; idx++) {
        id item = YTMULyricsQueueItemAtIndex(controller, idx);
        id renderer = YTMUSafeValueForKey(item, @"videoRenderer");
        if (!renderer) continue;   // a section header ("Autoplay", …)
        id videoId = YTMUSafeValueForKey(renderer, @"videoId");
        NSString *title = YTMULyricsQueueText(YTMUSafeValueForKey(renderer, @"title"));
        if (!title.length && ![videoId isKindOfClass:[NSString class]]) continue;
        NSString *artist = YTMULyricsQueueText(YTMUSafeValueForKey(renderer, @"shortBylineText"));
        if (!artist.length) {
            NSString *longByline = YTMULyricsQueueText(YTMUSafeValueForKey(renderer, @"longBylineText"));
            artist = YTMULyricsQueueTrimmed([longByline componentsSeparatedByString:@" • "].firstObject ?: @"");
        }
        YTMULyricsQueueEntry *entry = [[YTMULyricsQueueEntry alloc] init];
        entry.index = idx;
        entry.videoId = [videoId isKindOfClass:[NSString class]] ? videoId : @"";
        entry.title = title;
        entry.artist = artist;
        entry.duration = YTMULyricsQueueText(YTMUSafeValueForKey(renderer, @"lengthText"));
        entry.thumbnailURL = YTMULyricsQueueThumbnailURL(renderer);
        if (idx == nowPlaying) nowPlayingRow = entries.count;
        [entries addObject:entry];
        [signature appendFormat:@"|%ld:%@:%@:%@", (long)idx, entry.videoId, entry.title, entry.artist];
    }

    YTMULyricsQueueSnapshot *snapshot = [[YTMULyricsQueueSnapshot alloc] init];
    snapshot.entries = entries;
    snapshot.nowPlayingIndex = nowPlaying;
    snapshot.nowPlayingRow = nowPlayingRow;
    snapshot.signature = signature;
    snapshot.queueCount = count;
    snapshot.windowStart = start;
    snapshot.windowEnd = end;
    return snapshot;
}

#pragma mark - The list

static const CGFloat YTMULyricsQueueRowHeight = 62.0;
static const CGFloat YTMULyricsQueueHeaderHeight = 40.0;
// The list reads this many songs around the playing one, and 100 more on
// the side the user scrolls to the end of, up to 1000 in all.
static const NSUInteger YTMULyricsQueueBefore = 40;
static const NSUInteger YTMULyricsQueueAfter = 160;
static const NSUInteger YTMULyricsQueueGrowBy = 100;
static const NSUInteger YTMULyricsQueueMaxRows = 1000;
// The handle is drawn 36 pt wide at the right of a row; a touch this far
// from the right edge picks it up.
static const CGFloat YTMULyricsQueueHandleWidth = 36.0;
static const CGFloat YTMULyricsQueueHandleHitWidth = 56.0;

static YTMULyricsArtworkLoader *YTMULyricsQueueThumbnailLoader(void) {
    static YTMULyricsArtworkLoader *loader;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ loader = [[YTMULyricsArtworkLoader alloc] initWithCacheLimit:160 maxPixelSize:180.0]; });
    return loader;
}

@interface YTMULyricsQueueCell : UITableViewCell
@property (strong, nonatomic) UIImageView *thumbnailView;
@property (strong, nonatomic) UILabel *songLabel;
@property (strong, nonatomic) UILabel *bylineLabel;
@property (strong, nonatomic) UILabel *durationLabel;
@property (strong, nonatomic) UIImageView *playingView;
@property (strong, nonatomic) UIImageView *handleView;
@property (strong, nonatomic) UIView *highlightView;
@property (copy, nonatomic) NSString *imageKey;
@property (assign, nonatomic) BOOL showsHandle;
@end

@implementation YTMULyricsQueueCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];
        UIView *selected = [[UIView alloc] init];
        selected.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.08];
        selected.layer.cornerRadius = 10.0;
        if (@available(iOS 13.0, *)) selected.layer.cornerCurve = kCACornerCurveContinuous;
        self.selectedBackgroundView = selected;

        self.highlightView = [[UIView alloc] init];
        self.highlightView.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.13];
        self.highlightView.layer.cornerRadius = 10.0;
        if (@available(iOS 13.0, *)) self.highlightView.layer.cornerCurve = kCACornerCurveContinuous;
        self.highlightView.hidden = YES;
        [self.contentView addSubview:self.highlightView];

        self.thumbnailView = [[UIImageView alloc] init];
        self.thumbnailView.contentMode = UIViewContentModeScaleAspectFill;
        self.thumbnailView.clipsToBounds = YES;
        self.thumbnailView.layer.cornerRadius = 5.0;
        self.thumbnailView.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.10];
        [self.contentView addSubview:self.thumbnailView];

        self.songLabel = [[UILabel alloc] init];
        self.songLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
        self.songLabel.textColor = [UIColor whiteColor];
        [self.contentView addSubview:self.songLabel];

        self.bylineLabel = [[UILabel alloc] init];
        self.bylineLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightRegular];
        self.bylineLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.6];
        [self.contentView addSubview:self.bylineLabel];

        self.durationLabel = [[UILabel alloc] init];
        self.durationLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightMedium];
        self.durationLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.5];
        self.durationLabel.textAlignment = NSTextAlignmentRight;
        [self.contentView addSubview:self.durationLabel];

        self.playingView = [[UIImageView alloc] init];
        self.playingView.tintColor = [UIColor whiteColor];
        self.playingView.contentMode = UIViewContentModeCenter;
        self.handleView = [[UIImageView alloc] init];
        self.handleView.tintColor = [[UIColor whiteColor] colorWithAlphaComponent:0.55];
        self.handleView.contentMode = UIViewContentModeCenter;
        if (@available(iOS 13.0, *)) {
            self.playingView.image = [UIImage systemImageNamed:@"speaker.wave.2.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13.0 weight:UIImageSymbolWeightSemibold]];
            UIImageSymbolConfiguration *handle = [UIImageSymbolConfiguration configurationWithPointSize:15.0 weight:UIImageSymbolWeightMedium];
            self.handleView.image = [UIImage systemImageNamed:@"line.3.horizontal" withConfiguration:handle] ?:
                                    [UIImage systemImageNamed:@"line.horizontal.3" withConfiguration:handle];
        }
        self.playingView.hidden = YES;
        self.handleView.hidden = YES;
        [self.contentView addSubview:self.playingView];
        [self.contentView addSubview:self.handleView];
    }
    return self;
}

- (void)setShowsHandle:(BOOL)showsHandle {
    _showsHandle = showsHandle;
    self.handleView.hidden = !showsHandle;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.contentView.bounds;
    CGFloat h = bounds.size.height;
    self.highlightView.frame = CGRectInset(bounds, 0.0, 3.0);
    self.selectedBackgroundView.frame = CGRectInset(self.bounds, 0.0, 3.0);
    CGFloat thumb = 44.0;
    self.thumbnailView.frame = CGRectMake(9.0, floor((h - thumb) / 2.0), thumb, thumb);
    CGFloat right = bounds.size.width - 12.0;
    if (self.showsHandle) {
        self.handleView.frame = CGRectMake(bounds.size.width - YTMULyricsQueueHandleWidth - 4.0, 0.0, YTMULyricsQueueHandleWidth, h);
        right = CGRectGetMinX(self.handleView.frame) - 4.0;
    }
    CGFloat durationW = 54.0;
    self.durationLabel.frame = CGRectMake(right - durationW, 0.0, durationW, h);
    self.playingView.frame = CGRectMake(right - 22.0, floor((h - 22.0) / 2.0), 22.0, 22.0);
    CGFloat textX = CGRectGetMaxX(self.thumbnailView.frame) + 12.0;
    CGFloat textW = MAX(40.0, right - durationW - 8.0 - textX);
    self.songLabel.frame = CGRectMake(textX, floor(h / 2.0) - 20.0, textW, 21.0);
    self.bylineLabel.frame = CGRectMake(textX, floor(h / 2.0) + 2.0, textW, 18.0);
}

@end

@interface YTMULyricsQueueView () <UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate>
@property (readwrite, nonatomic) UITableView *tableView;
@property (readwrite, nonatomic) UIView *listContainer;
@property (readwrite, nonatomic) UILabel *headerLabel;
@property (readwrite, nonatomic) YTMULyricsQueueSnapshot *snapshot;
@property (readwrite, nonatomic) BOOL queueAvailable;
@property (readwrite, nonatomic) BOOL reorderAvailable;
// What the table shows: the snapshot's songs, in the order a drag left them.
@property (strong, nonatomic) NSMutableArray<YTMULyricsQueueEntry *> *rows;
@property (weak, nonatomic) id cachedController;
@property (assign, nonatomic) NSTimeInterval lastWindowSearch;
@property (assign, nonatomic) NSTimeInterval lastUserScroll;
@property (strong, nonatomic) CAGradientLayer *fadeMask;
@property (strong, nonatomic) UILongPressGestureRecognizer *reorderGesture;
// The lifted row. It lives above the list (not in the table, whose cells
// would be laid over it) and the row it came from shows an empty slot.
@property (strong, nonatomic) UIView *dragSnapshot;
@property (strong, nonatomic) UIView *dragPlatter;
@property (assign, nonatomic) NSInteger dragFromRow;
@property (assign, nonatomic) NSInteger dragRow;
@property (assign, nonatomic) CGFloat dragTouchOffset;
@property (strong, nonatomic) CADisplayLink *autoScrollLink;
// The finger in the list's (non-scrolling) coordinates, where it started,
// whether each edge may scroll the list yet, and the auto-scroll clock.
@property (assign, nonatomic) CGFloat dragFingerY;
@property (assign, nonatomic) CGFloat dragStartFingerY;
@property (assign, nonatomic) BOOL topEdgeArmed;
@property (assign, nonatomic) BOOL bottomEdgeArmed;
@property (assign, nonatomic) CFTimeInterval edgeSince;
@property (assign, nonatomic) CFTimeInterval lastScrollTick;
@property (assign, nonatomic) CGFloat autoScrollCarry;   // what pixel rounding left of the last step
// How much of a long queue is read (see YTMULyricsQueueBefore), and when
// the app was last asked for more at either end.
@property (assign, nonatomic) NSUInteger rowsBefore;
@property (assign, nonatomic) NSUInteger rowsAfter;
@property (assign, nonatomic) NSTimeInterval lastMoreEarlier;
@property (assign, nonatomic) NSTimeInterval lastMoreLater;
@end

@implementation YTMULyricsQueueView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.lastWindowSearch = -DBL_MAX;
        self.lastUserScroll = -DBL_MAX;
        self.dragFromRow = -1;
        self.dragRow = -1;
        self.rows = [NSMutableArray array];
        self.rowsBefore = YTMULyricsQueueBefore;
        self.rowsAfter = YTMULyricsQueueAfter;
        self.lastMoreEarlier = -DBL_MAX;
        self.lastMoreLater = -DBL_MAX;

        self.headerLabel = [[UILabel alloc] init];
        self.headerLabel.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightBold];
        self.headerLabel.textColor = [UIColor whiteColor];
        self.headerLabel.text = YTMULyricsPageLocalized(@"LYRICS_UP_NEXT", @"Up next");
        self.headerLabel.accessibilityTraits = UIAccessibilityTraitHeader;
        [self addSubview:self.headerLabel];

        self.listContainer = [[UIView alloc] init];
        self.listContainer.backgroundColor = [UIColor clearColor];
        [self addSubview:self.listContainer];

        self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
        self.tableView.backgroundColor = [UIColor clearColor];
        self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
        self.tableView.rowHeight = YTMULyricsQueueRowHeight;
        // Every row is the same height, so no estimates: with them, the
        // table moves its content offset by a row whenever a row is moved
        // above the first one on screen, which sent a held row back and
        // forth (and the list flickering) at the top edge.
        self.tableView.estimatedRowHeight = 0.0;
        self.tableView.estimatedSectionHeaderHeight = 0.0;
        self.tableView.estimatedSectionFooterHeight = 0.0;
        self.tableView.indicatorStyle = UIScrollViewIndicatorStyleWhite;
        self.tableView.contentInset = UIEdgeInsetsMake(8.0, 0.0, 40.0, 0.0);
        self.tableView.dataSource = self;
        self.tableView.delegate = self;
        if (@available(iOS 15.0, *)) self.tableView.sectionHeaderTopPadding = 0.0;
        [self.tableView registerClass:[YTMULyricsQueueCell class] forCellReuseIdentifier:@"queue"];
        [self.listContainer addSubview:self.tableView];

        // Rows fade out at the top and bottom edges, like the lyrics. The
        // fade sits on the container: on the table it would be laid out in
        // content coordinates and scroll away with the rows, hiding the
        // ones that come into view.
        self.fadeMask = [CAGradientLayer layer];
        self.fadeMask.colors = @[(id)[UIColor clearColor].CGColor, (id)[UIColor blackColor].CGColor,
                                 (id)[UIColor blackColor].CGColor, (id)[UIColor clearColor].CGColor];
        self.listContainer.layer.mask = self.fadeMask;

        // A touch on a row's handle picks the row up at once; anywhere else
        // the list scrolls and a tap plays the song.
        self.reorderGesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(ytmu_reorderPan:)];
        self.reorderGesture.minimumPressDuration = 0.0;
        self.reorderGesture.delegate = self;
        [self.tableView addGestureRecognizer:self.reorderGesture];
    }
    return self;
}

- (void)dealloc {
    [_autoScrollLink invalidate];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    self.headerLabel.textAlignment = self.headerAlignment;
    self.headerLabel.frame = CGRectMake(9.0, 0.0, MAX(0.0, w - 18.0), YTMULyricsQueueHeaderHeight - 8.0);
    self.listContainer.frame = CGRectMake(0.0, YTMULyricsQueueHeaderHeight, w, MAX(0.0, self.bounds.size.height - YTMULyricsQueueHeaderHeight));
    self.tableView.frame = self.listContainer.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGFloat h = MAX(1.0, self.listContainer.bounds.size.height);
    self.fadeMask.frame = self.listContainer.bounds;
    self.fadeMask.locations = @[@0.0, @(MIN(0.2, 14.0 / h)), @(MAX(0.8, 1.0 - 48.0 / h)), @1.0];
    [CATransaction commit];
}

- (void)setHeaderAlignment:(NSTextAlignment)headerAlignment {
    _headerAlignment = headerAlignment;
    [self setNeedsLayout];
}

- (BOOL)isReordering {
    return self.dragSnapshot != nil;
}

#pragma mark Data

- (NSArray *)ytmu_candidates {
    NSMutableArray *candidates = [NSMutableArray array];
    if (self.nowPlayingViewController) [candidates addObject:self.nowPlayingViewController];
    if (self.playerViewController) [candidates addObject:self.playerViewController];
    return candidates;
}

- (BOOL)updateAvailability {
    // Near the now-playing controller first (a few calls). Otherwise walk
    // the window's controllers, at most every 3 s; in between keep what the
    // last walk found, so a queue the app swapped or dropped is let go of
    // within seconds.
    id found = YTMULyricsFindQueueController([self ytmu_candidates], nil);
    NSString *via = @"now playing";
    if (!found) {
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (self.window && now - self.lastWindowSearch > 3.0) {
            self.lastWindowSearch = now;
            found = YTMULyricsFindQueueController(@[], self.window);
            via = @"window";
        } else if (YTMULyricsQueueControllerIsUsable(self.cachedController)) {
            found = self.cachedController;
            via = @"cache";
        }
    }
    BOOL reorder = YTMULyricsQueueControllerCanReorder(found);
    if (found != self.cachedController || (found != nil) != self.queueAvailable) {
        if (found) YTMULyricsLog(@"panel queue controller=%@ via=%@ reorder=%d", NSStringFromClass([found class]), via, reorder ? 1 : 0);
        else YTMULyricsLog(@"panel queue controller not found (nowPlaying=%@ player=%@)",
                           self.nowPlayingViewController ? NSStringFromClass([self.nowPlayingViewController class]) : @"-",
                           self.playerViewController ? NSStringFromClass([self.playerViewController class]) : @"-");
    }
    self.cachedController = found;
    self.queueAvailable = found != nil;
    if (reorder != self.reorderAvailable) {
        self.reorderAvailable = reorder;
        for (YTMULyricsQueueCell *cell in self.tableView.visibleCells) {
            if ([cell isKindOfClass:[YTMULyricsQueueCell class]]) cell.showsHandle = reorder;
        }
    }
    return self.queueAvailable;
}

- (BOOL)refresh {
    [self updateAvailability];
    // Never under a finger that is moving a row.
    if (self.reordering) return NO;
    YTMULyricsQueueSnapshot *snapshot = YTMULyricsQueueSnapshotAround(self.cachedController, self.rowsBefore, self.rowsAfter);
    if ((!snapshot && !self.snapshot) || (snapshot && [snapshot.signature isEqualToString:self.snapshot.signature])) return NO;
    YTMULyricsQueueSnapshot *previous = self.snapshot;
    BOOL first = previous == nil;
    // The song at the top of what is on screen, to keep it there when songs
    // arrive above it (the app loading earlier ones, a wider window).
    NSUInteger anchorRow = NSNotFound;
    CGFloat anchorOffset = 0.0;
    YTMULyricsQueueEntry *anchor = first ? nil : [self ytmu_topVisibleEntryRow:&anchorRow offset:&anchorOffset];
    self.snapshot = snapshot;
    self.rows = [NSMutableArray arrayWithArray:snapshot.entries ?: @[]];
    [self.tableView reloadData];
    YTMULyricsLog(@"panel queue songs=%lu of=%ld window=%ld-%ld nowPlaying=%ld", (unsigned long)snapshot.entries.count,
                  (long)snapshot.queueCount, (long)snapshot.windowStart, (long)snapshot.windowEnd, (long)snapshot.nowPlayingIndex);
    if (anchor) [self ytmu_keepEntry:anchor atRow:anchorRow offset:anchorOffset previous:previous];
    // Follow the playing song unless the user is looking around the list.
    BOOL userBrowsing = self.tableView.isTracking || self.tableView.isDecelerating ||
                        [NSDate timeIntervalSinceReferenceDate] - self.lastUserScroll < 6.0;
    if (first || ([self ytmu_playingSongChangedFrom:previous] && !userBrowsing)) {
        [self scrollToNowPlayingAnimated:!first && self.window != nil];
    }
    return YES;
}

- (NSString *)ytmu_playingVideoIdIn:(YTMULyricsQueueSnapshot *)snapshot {
    NSUInteger row = snapshot.nowPlayingRow;
    return row < snapshot.entries.count ? snapshot.entries[row].videoId : nil;
}

// A new song, not the same one at a new index (songs loaded above it).
- (BOOL)ytmu_playingSongChangedFrom:(YTMULyricsQueueSnapshot *)previous {
    NSString *before = [self ytmu_playingVideoIdIn:previous];
    NSString *now = [self ytmu_playingVideoIdIn:self.snapshot];
    if (before.length && now.length) return ![before isEqualToString:now];
    return self.snapshot.nowPlayingIndex != previous.nowPlayingIndex;
}

- (YTMULyricsQueueEntry *)ytmu_topVisibleEntryRow:(NSUInteger *)row offset:(CGFloat *)offset {
    UITableView *table = self.tableView;
    CGFloat top = table.contentOffset.y + table.adjustedContentInset.top;
    NSArray<NSIndexPath *> *visible = [table.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)];
    for (NSIndexPath *path in visible) {
        CGRect rect = [table rectForRowAtIndexPath:path];
        if (CGRectGetMaxY(rect) <= top || (NSUInteger)path.row >= self.rows.count) continue;
        *row = (NSUInteger)path.row;
        *offset = table.contentOffset.y - rect.origin.y;
        return self.rows[(NSUInteger)path.row];
    }
    return nil;
}

// Puts `entry` back where it was on screen after a reload moved its row.
// It is found by video id near where its index is expected now (the app
// numbers every song again when it loads earlier ones).
- (void)ytmu_keepEntry:(YTMULyricsQueueEntry *)entry atRow:(NSUInteger)oldRow offset:(CGFloat)offset previous:(YTMULyricsQueueSnapshot *)previous {
    if (!entry.videoId.length) return;
    NSInteger shift = 0;
    NSString *playingBefore = [self ytmu_playingVideoIdIn:previous];
    if (playingBefore.length && [playingBefore isEqualToString:[self ytmu_playingVideoIdIn:self.snapshot]]) {
        shift = self.snapshot.nowPlayingIndex - previous.nowPlayingIndex;
    }
    NSInteger expected = entry.index + shift;
    NSUInteger best = NSNotFound;
    NSInteger bestDistance = NSIntegerMax;
    for (NSUInteger i = 0; i < self.rows.count; i++) {
        YTMULyricsQueueEntry *candidate = self.rows[i];
        if (![candidate.videoId isEqualToString:entry.videoId]) continue;
        NSInteger distance = labs(candidate.index - expected);
        if (distance < bestDistance) { best = i; bestDistance = distance; }
    }
    if (best == NSNotFound || best == oldRow) return;
    UITableView *table = self.tableView;
    [table layoutIfNeeded];
    UIEdgeInsets inset = table.adjustedContentInset;
    CGFloat minY = -inset.top;
    CGFloat maxY = MAX(minY, table.contentSize.height + inset.bottom - table.bounds.size.height);
    CGFloat y = [table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)best inSection:0]].origin.y + offset;
    table.contentOffset = CGPointMake(table.contentOffset.x, MIN(MAX(y, minY), maxY));
}

// The list's first or last rows came on screen: read more of a long queue
// if the app has more than is shown, otherwise ask the app to load more,
// as its own list does. At most once a second for each end; the songs show
// with the refresh that follows.
- (void)ytmu_loadMoreEarlier:(BOOL)earlier {
    if (self.reordering || !self.snapshot || !self.cachedController) return;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - (earlier ? self.lastMoreEarlier : self.lastMoreLater) < 1.0) return;
    if (earlier) self.lastMoreEarlier = now;
    else self.lastMoreLater = now;
    YTMULyricsQueueSnapshot *snapshot = self.snapshot;
    BOOL cut = earlier ? snapshot.windowStart > 0 : snapshot.windowEnd < snapshot.queueCount;
    BOOL room = self.rowsBefore + self.rowsAfter + YTMULyricsQueueGrowBy <= YTMULyricsQueueMaxRows;
    if (cut && room) {
        if (earlier) self.rowsBefore += YTMULyricsQueueGrowBy;
        else self.rowsAfter += YTMULyricsQueueGrowBy;
        YTMULyricsLog(@"panel queue window earlier=%d now=%lu+%lu of=%ld", earlier ? 1 : 0,
                      (unsigned long)self.rowsBefore, (unsigned long)self.rowsAfter, (long)snapshot.queueCount);
        [self refresh];
        return;
    }
    if (cut) return;   // as much as the list holds
    BOOL asked = YTMULyricsQueueRequestMore(self.cachedController, earlier);
    if (!asked) return;
    YTMULyricsLog(@"panel queue more earlier=%d count=%ld", earlier ? 1 : 0, (long)snapshot.queueCount);
    __weak YTMULyricsQueueView *weakSelf = self;
    for (NSNumber *delay in @[@0.6, @1.5]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf refresh];
        });
    }
}

- (void)scrollToNowPlayingAnimated:(BOOL)animated {
    NSUInteger row = self.snapshot.nowPlayingRow;
    if (row == NSNotFound || row >= (NSUInteger)[self.tableView numberOfRowsInSection:0]) return;
    [self.tableView layoutIfNeeded];
    [self.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)row inSection:0]
                          atScrollPosition:UITableViewScrollPositionTop
                                  animated:animated];
}

- (void)ytmu_refreshSoon {
    __weak YTMULyricsQueueView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf refresh];
    });
}

- (void)playEntryAtRow:(NSUInteger)row {
    if (row >= self.rows.count) return;
    YTMULyricsQueueEntry *entry = self.rows[row];
    if (entry.index == self.snapshot.nowPlayingIndex) return;
    id controller = self.cachedController;
    BOOL played = YTMULyricsQueuePlayItem(controller, entry.index);
    YTMULyricsLog(@"panel queue play index=%ld video=%@ ok=%d", (long)entry.index, entry.videoId, played ? 1 : 0);
    self.lastUserScroll = -DBL_MAX;   // follow the song that is about to start
    [self ytmu_refreshSoon];
}

- (BOOL)moveEntryFromRow:(NSUInteger)fromRow toRow:(NSUInteger)toRow {
    // Rows are numbered as the snapshot has them: a move is "the song at
    // fromRow goes where the song at toRow is", in the app's own indexes.
    NSArray<YTMULyricsQueueEntry *> *entries = self.snapshot.entries;
    if (fromRow >= entries.count || toRow >= entries.count || fromRow == toRow) return NO;
    YTMULyricsQueueEntry *moving = entries[fromRow];
    NSInteger from = moving.index;
    NSInteger to = entries[toRow].index;
    BOOL moved = YTMULyricsQueueMoveItem(self.cachedController, from, to, YES);
    YTMULyricsLog(@"panel queue move index=%ld to=%ld video=%@ ok=%d", (long)from, (long)to, moving.videoId, moved ? 1 : 0);
    NSMutableArray<YTMULyricsQueueEntry *> *rows = [NSMutableArray arrayWithArray:entries];
    if (moved) {
        [rows removeObjectAtIndex:fromRow];
        [rows insertObject:moving atIndex:toRow];
    }
    self.rows = rows;
    [self.tableView reloadData];
    // Stay where the user put the list; the app's new order arrives with
    // the next refresh.
    self.lastUserScroll = [NSDate timeIntervalSinceReferenceDate];
    [self ytmu_refreshSoon];
    return moved;
}

#pragma mark Dragging a row

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer != self.reorderGesture) return YES;
    if (!self.reorderAvailable || self.rows.count < 2 || self.reordering) return NO;
    CGPoint point = [gestureRecognizer locationInView:self.tableView];
    NSIndexPath *path = [self.tableView indexPathForRowAtPoint:point];
    UITableViewCell *cell = path ? [self.tableView cellForRowAtIndexPath:path] : nil;
    if (!cell) return NO;
    return point.x >= CGRectGetMaxX(cell.frame) - YTMULyricsQueueHandleHitWidth;
}

- (void)ytmu_reorderPan:(UILongPressGestureRecognizer *)gesture {
    CGPoint point = [gesture locationInView:self.tableView];
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan: [self ytmu_beginDragAtPoint:point]; break;
        case UIGestureRecognizerStateChanged: [self ytmu_dragToPoint:point]; break;
        case UIGestureRecognizerStateEnded: [self ytmu_endDrag:YES]; break;
        default: [self ytmu_endDrag:NO]; break;
    }
}

// The row's content as a picture at full strength (a played row is dimmed
// in the list; held up, it reads like the others).
static UIImage *YTMULyricsQueueRowImage(UITableViewCell *cell) {
    UIView *content = cell.contentView;
    CGSize size = content.bounds.size;
    if (size.width < 1.0 || size.height < 1.0) return nil;
    CGFloat alpha = content.alpha;
    content.alpha = 1.0;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [content.layer renderInContext:context.CGContext];
    }];
    content.alpha = alpha;
    return image;
}

// The dragged song's own row stays an empty slot while it is held: its
// content is hidden (UITableView resets a cell's alpha as it moves rows,
// which is how the row used to show twice).
- (void)ytmu_applyDragSlot {
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        NSIndexPath *path = [self.tableView indexPathForCell:cell];
        cell.contentView.hidden = self.reordering && path && path.row == self.dragRow;
    }
}

- (void)ytmu_beginDragAtPoint:(CGPoint)point {
    NSIndexPath *path = [self.tableView indexPathForRowAtPoint:point];
    UITableViewCell *cell = path ? [self.tableView cellForRowAtIndexPath:path] : nil;
    if (!cell || path.row >= (NSInteger)self.rows.count) return;
    [cell setHighlighted:NO animated:NO];
    CGRect frame = [self convertRect:cell.frame fromView:self.tableView];

    // A card held above the list: a solid material platter with a shadow,
    // the row's content on it. It sits outside the table so no row is
    // drawn over it, and outside the edge fade.
    UIView *lifted = [[UIView alloc] initWithFrame:frame];
    lifted.userInteractionEnabled = NO;
    lifted.layer.shadowColor = [UIColor blackColor].CGColor;
    lifted.layer.shadowOpacity = 0.0;
    lifted.layer.shadowRadius = 16.0;
    lifted.layer.shadowOffset = CGSizeMake(0.0, 8.0);
    CGRect platterFrame = CGRectInset(lifted.bounds, 0.0, 1.0);
    lifted.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:platterFrame cornerRadius:12.0].CGPath;
    UIBlurEffect *blur = nil;
    if (@available(iOS 13.0, *)) blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark];
    else blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
    UIVisualEffectView *platter = [[UIVisualEffectView alloc] initWithEffect:blur];
    platter.frame = platterFrame;
    platter.layer.cornerRadius = 12.0;
    if (@available(iOS 13.0, *)) platter.layer.cornerCurve = kCACornerCurveContinuous;
    platter.clipsToBounds = YES;
    platter.contentView.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.10];
    platter.alpha = 0.0;
    [lifted addSubview:platter];
    UIImageView *content = [[UIImageView alloc] initWithImage:YTMULyricsQueueRowImage(cell)];
    content.frame = cell.contentView.frame;
    [lifted addSubview:content];
    [self addSubview:lifted];

    self.dragSnapshot = lifted;
    self.dragPlatter = platter;
    self.dragFromRow = path.row;
    self.dragRow = path.row;
    self.dragTouchOffset = [self convertPoint:point fromView:self.tableView].y - CGRectGetMidY(frame);
    self.dragStartFingerY = [self.listContainer convertPoint:point fromView:self.tableView].y;
    self.dragFingerY = self.dragStartFingerY;
    self.topEdgeArmed = NO;
    self.bottomEdgeArmed = NO;
    self.edgeSince = 0.0;
    self.lastScrollTick = 0.0;
    self.autoScrollCarry = 0.0;
    [self ytmu_armEdges];
    [self ytmu_applyDragSlot];
    self.lastUserScroll = [NSDate timeIntervalSinceReferenceDate];

    CABasicAnimation *shadow = [CABasicAnimation animationWithKeyPath:@"shadowOpacity"];
    shadow.fromValue = @0.0;
    shadow.toValue = @0.45;
    shadow.duration = 0.18;
    lifted.layer.shadowOpacity = 0.45;
    [lifted.layer addAnimation:shadow forKey:@"lift"];
    [UIView animateWithDuration:0.18 animations:^{
        lifted.transform = CGAffineTransformMakeScale(1.03, 1.03);
        platter.alpha = 1.0;
    }];
    if (@available(iOS 10.0, *)) [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    self.autoScrollLink = [CADisplayLink displayLinkWithTarget:[YTMUWeakProxy proxyWithTarget:self] selector:@selector(ytmu_autoScrollTick:)];
    [self.autoScrollLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

// `point` is the finger in the table's coordinates.
- (void)ytmu_dragToPoint:(CGPoint)point {
    UIView *lifted = self.dragSnapshot;
    if (!lifted) return;
    self.dragFingerY = [self.listContainer convertPoint:point fromView:self.tableView].y;
    [self ytmu_armEdges];
    // The card follows the finger within the list's area.
    CGRect area = self.listContainer.frame;
    CGFloat half = lifted.bounds.size.height / 2.0;
    CGFloat fingerY = [self convertPoint:point fromView:self.tableView].y;
    CGFloat centerY = MIN(MAX(fingerY - self.dragTouchOffset, CGRectGetMinY(area) + half), MAX(CGRectGetMinY(area) + half, CGRectGetMaxY(area) - half));
    lifted.center = CGPointMake(lifted.center.x, centerY);

    // The row under the card's middle, in the table (past the last row:
    // the last row).
    CGFloat inTable = [self.tableView convertPoint:CGPointMake(0.0, centerY) fromView:self].y;
    inTable = MIN(MAX(inTable, 0.0), MAX(0.0, self.tableView.contentSize.height - 1.0));
    NSIndexPath *target = [self.tableView indexPathForRowAtPoint:CGPointMake(CGRectGetMidX(self.tableView.bounds), inTable)];
    if (!target || target.row == self.dragRow || target.row >= (NSInteger)self.rows.count) return;
    // Only where the app will take it (its own queue refuses some places).
    NSArray<YTMULyricsQueueEntry *> *entries = self.snapshot.entries;
    if ((NSUInteger)self.dragFromRow >= entries.count || (NSUInteger)target.row >= entries.count) return;
    if (target.row != self.dragFromRow &&
        !YTMULyricsQueueMoveItem(self.cachedController, entries[(NSUInteger)self.dragFromRow].index, entries[(NSUInteger)target.row].index, NO)) return;
    YTMULyricsQueueEntry *moving = self.rows[(NSUInteger)self.dragRow];
    [self.rows removeObjectAtIndex:(NSUInteger)self.dragRow];
    [self.rows insertObject:moving atIndex:(NSUInteger)target.row];
    [self.tableView moveRowAtIndexPath:[NSIndexPath indexPathForRow:self.dragRow inSection:0] toIndexPath:target];
    self.dragRow = target.row;
    [self ytmu_applyDragSlot];
    if (@available(iOS 10.0, *)) [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
}

// The edge zones, where a held row scrolls the list.
- (CGFloat)ytmu_edgeZone {
    return MIN(56.0, self.listContainer.bounds.size.height / 5.0);
}

// An edge scrolls the list only once the finger has headed for it: out of
// its zone first, or 8 pt on toward it. A row picked up where it already
// sits near an edge (the playing song is usually at the top) stays put
// until the finger means to go further.
- (void)ytmu_armEdges {
    CGFloat zone = [self ytmu_edgeZone];
    CGFloat h = self.listContainer.bounds.size.height;
    CGFloat y = self.dragFingerY;
    if (y >= zone || y < self.dragStartFingerY - 8.0) self.topEdgeArmed = YES;
    if (y <= h - zone || y > self.dragStartFingerY + 8.0) self.bottomEdgeArmed = YES;
}

// Near the top or bottom of the list, the list scrolls under the held row:
// slowly at the zone's inner edge, faster toward the list's edge, easing in
// over a third of a second, measured in time rather than per frame (a
// 120 Hz screen used to scroll at twice the speed, ~1700 pt/s, too fast to
// stop on the row above the playing song).
- (void)ytmu_autoScrollTick:(CADisplayLink *)link {
    if (!self.dragSnapshot) return;
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval dt = self.lastScrollTick > 0.0 ? MIN(MAX(now - self.lastScrollTick, 1.0 / 240.0), 1.0 / 20.0) : 1.0 / 60.0;
    self.lastScrollTick = now;
    CGFloat h = self.listContainer.bounds.size.height;
    CGFloat zone = [self ytmu_edgeZone];
    CGFloat y = self.dragFingerY;
    CGFloat depth = 0.0;
    CGFloat direction = 0.0;
    if (y < zone && self.topEdgeArmed) {
        depth = (zone - y) / zone;
        direction = -1.0;
    } else if (y > h - zone && self.bottomEdgeArmed) {
        depth = (y - (h - zone)) / zone;
        direction = 1.0;
    }
    if (direction == 0.0 || zone < 1.0) {
        self.edgeSince = 0.0;
        self.autoScrollCarry = 0.0;
        return;
    }
    if (self.edgeSince == 0.0) self.edgeSince = now;
    depth = MIN(MAX(depth, 0.0), 1.0);
    CGFloat ease = MIN(1.0, (now - self.edgeSince) / 0.35);
    CGFloat speed = (80.0 + 820.0 * depth * depth) * ease;   // points a second
    UIEdgeInsets inset = self.tableView.adjustedContentInset;
    CGFloat minY = -inset.top;
    CGFloat maxY = MAX(minY, self.tableView.contentSize.height + inset.bottom - self.tableView.bounds.size.height);
    CGFloat offset = MIN(MAX(self.tableView.contentOffset.y + self.autoScrollCarry + direction * speed * dt, minY), maxY);
    if (fabs(offset - self.tableView.contentOffset.y) < 0.01) {
        self.autoScrollCarry = 0.0;
        return;
    }
    self.tableView.contentOffset = CGPointMake(self.tableView.contentOffset.x, offset);
    self.autoScrollCarry = MAX(-1.0, MIN(1.0, offset - self.tableView.contentOffset.y));
    // The finger has not moved, the rows have: the row under the card changes.
    [self ytmu_dragToPoint:[self.tableView convertPoint:CGPointMake(CGRectGetMidX(self.listContainer.bounds), y) fromView:self.listContainer]];
}

- (void)ytmu_endDrag:(BOOL)commit {
    [self.autoScrollLink invalidate];
    self.autoScrollLink = nil;
    UIView *lifted = self.dragSnapshot;
    UIView *platter = self.dragPlatter;
    if (!lifted) return;
    NSInteger fromRow = self.dragFromRow;
    NSInteger toRow = self.dragRow;
    NSIndexPath *path = [NSIndexPath indexPathForRow:toRow inSection:0];
    CGRect slot = toRow < [self.tableView numberOfRowsInSection:0] ? [self convertRect:[self.tableView rectForRowAtIndexPath:path] fromView:self.tableView] : lifted.frame;
    // The card settles into the slot and its platter and shadow fade, so
    // the row it becomes is the row that was held.
    CABasicAnimation *shadow = [CABasicAnimation animationWithKeyPath:@"shadowOpacity"];
    shadow.fromValue = @(lifted.layer.shadowOpacity);
    shadow.toValue = @0.0;
    shadow.duration = 0.2;
    lifted.layer.shadowOpacity = 0.0;
    [lifted.layer addAnimation:shadow forKey:@"drop"];
    __weak YTMULyricsQueueView *weakSelf = self;
    [UIView animateWithDuration:0.2 animations:^{
        lifted.transform = CGAffineTransformIdentity;
        lifted.center = CGPointMake(CGRectGetMidX(slot), CGRectGetMidY(slot));
        platter.alpha = 0.0;
    } completion:^(BOOL finished) {
        [lifted removeFromSuperview];
        YTMULyricsQueueView *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.dragSnapshot != lifted) return;
        strongSelf.dragSnapshot = nil;
        strongSelf.dragPlatter = nil;
        strongSelf.dragFromRow = -1;
        strongSelf.dragRow = -1;
        [strongSelf ytmu_applyDragSlot];
        if (commit && fromRow != toRow) {
            [strongSelf moveEntryFromRow:(NSUInteger)fromRow toRow:(NSUInteger)toRow];
        } else {
            strongSelf.rows = [NSMutableArray arrayWithArray:strongSelf.snapshot.entries ?: @[]];
            [strongSelf.tableView reloadData];
        }
    }];
}

#pragma mark Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.rows.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    YTMULyricsQueueCell *cell = [tableView dequeueReusableCellWithIdentifier:@"queue" forIndexPath:indexPath];
    YTMULyricsQueueEntry *entry = self.rows[(NSUInteger)indexPath.row];
    BOOL playing = entry.index == self.snapshot.nowPlayingIndex;
    BOOL played = self.snapshot.nowPlayingIndex >= 0 && entry.index < self.snapshot.nowPlayingIndex;
    cell.songLabel.text = entry.title.length ? entry.title : entry.videoId;
    cell.bylineLabel.text = entry.artist;
    cell.durationLabel.text = entry.duration;
    cell.durationLabel.hidden = playing;
    cell.playingView.hidden = !playing;
    cell.highlightView.hidden = !playing;
    cell.showsHandle = self.reorderAvailable;
    cell.contentView.alpha = played ? 0.45 : 1.0;
    cell.contentView.hidden = self.reordering && indexPath.row == self.dragRow;
    cell.alpha = 1.0;
    cell.accessibilityLabel = entry.artist.length ? [NSString stringWithFormat:@"%@, %@", cell.songLabel.text, entry.artist] : cell.songLabel.text;
    cell.accessibilityValue = entry.duration;
    cell.accessibilityTraits = UIAccessibilityTraitButton | (playing ? UIAccessibilityTraitSelected : UIAccessibilityTraitNone);

    NSString *key = entry.thumbnailURL;
    cell.imageKey = key;
    YTMULyricsArtworkLoader *loader = YTMULyricsQueueThumbnailLoader();
    UIImage *cached = key.length ? [loader cachedImageForKey:key] : nil;
    cell.thumbnailView.image = cached;
    if (key.length && !cached) {
        NSURL *url = [NSURL URLWithString:key];
        __weak YTMULyricsQueueCell *weakCell = cell;
        [loader loadImageForKey:key url:url completion:^(UIImage *image) {
            YTMULyricsQueueCell *strongCell = weakCell;
            if (image && [strongCell.imageKey isEqualToString:key]) strongCell.thumbnailView.image = image;
        }];
    }
    YTMULyricsAddPointerHover(cell.contentView);
    return cell;
}

// As in the app's own list: its last rows coming on screen load the next
// songs, its first rows the earlier ones. After the table is done laying
// out, since that may reload it.
- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    NSInteger count = (NSInteger)self.rows.count;
    BOOL later = indexPath.row >= count - 6;
    BOOL earlier = indexPath.row <= 2;
    if (!later && !earlier) return;
    __weak YTMULyricsQueueView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (later) [weakSelf ytmu_loadMoreEarlier:NO];
        if (earlier) [weakSelf ytmu_loadMoreEarlier:YES];
    });
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self playEntryAtRow:(NSUInteger)indexPath.row];
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    self.lastUserScroll = [NSDate timeIntervalSinceReferenceDate];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    self.lastUserScroll = [NSDate timeIntervalSinceReferenceDate];
}

@end
