#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// "Up next" beside the lyrics: YouTube Music's own play queue
// (YTQueueController), read at runtime and shown as a list in the large
// lyrics panel. Nothing here is hooked; every selector is checked before it
// is called, so an app build that renames the queue leaves the queue button
// hidden instead of crashing.
//
// Runtime surface (check by hand after an app update — hook_drift.py does
// not cover runtime lookups):
//   -queueController on the now-playing controller, its delegate, a parent
//     view controller, or any view controller in the window (YTMWatchViewController)
//   YTQueueController -queueCount, -nowPlayingIndex, -queueItemAtIndex:, -playItemAtIndex:
//   reordering: -queueItemAtIndexPath:, -canMoveItemAtIndexPath:toIndexPath:,
//     -moveItemAtIndexPath:toIndexPath:userTriggered: (-indexOfAdditionalContentHeader,
//     -queueItemsCountWithoutAdditionalContents to place an index in a section)
//   loading more (what the app's own queue list does as its last or first
//     rows come on screen): -hasNextContinuation / -fetchNextItems,
//     -hasPreviousContinuation / -fetchPreviousItems,
//     -hasPendingAutomixPreviewRenderer / -fetchAutoplaySectionIfNeeded
//   YTQueueItem -videoRenderer (YTIPlaylistPanelVideoRenderer: title,
//     shortBylineText, longBylineText, lengthText, thumbnail.thumbnailsArray, videoId)

@interface YTMULyricsQueueEntry : NSObject
@property (nonatomic, readonly) NSInteger index;   // in the app's queue: what -playItemAtIndex: takes
@property (nonatomic, readonly, copy) NSString *videoId;
@property (nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, copy) NSString *artist;
@property (nonatomic, readonly, copy) NSString *duration;
@property (nonatomic, readonly, copy, nullable) NSString *thumbnailURL;
@end

@interface YTMULyricsQueueSnapshot : NSObject
@property (nonatomic, readonly, copy) NSArray<YTMULyricsQueueEntry *> *entries;
@property (nonatomic, readonly) NSInteger nowPlayingIndex;   // app index, -1 when unknown
@property (nonatomic, readonly, copy) NSString *signature;   // changes whenever what the list shows changes
// Position in `entries` of the playing song, or NSNotFound.
@property (nonatomic, readonly) NSUInteger nowPlayingRow;
// How many items the app's queue holds, and the part of it read here
// (app indexes, end exclusive): less than all of it for a long queue.
@property (nonatomic, readonly) NSInteger queueCount;
@property (nonatomic, readonly) NSInteger windowStart;
@property (nonatomic, readonly) NSInteger windowEnd;
@end

// YES when `controller` answers the four queue calls with the expected
// argument and return types.
BOOL YTMULyricsQueueControllerIsUsable(id _Nullable controller);

// The app's queue controller reachable from `candidates` (the now-playing
// controller, the player view controller, …): each candidate itself, its
// -queueController, its delegate's, its parent and presenting view
// controllers'. With `searchWindow`, falls back to a walk of that window's
// view controllers. nil when none answers.
id _Nullable YTMULyricsFindQueueController(NSArray *candidates, UIWindow *_Nullable searchWindow);

// The queue as it stands, at most `limit` songs (the ones around the
// playing song when the queue is longer). Items without a song (section
// headers) are left out. nil for an unusable controller.
YTMULyricsQueueSnapshot *_Nullable YTMULyricsQueueSnapshotFromController(id _Nullable controller, NSUInteger limit);

// The same with the window given as how many items may come before the
// playing song; `before + after` items in all (fewer at either end of the
// queue, where the rest goes to the other side).
YTMULyricsQueueSnapshot *_Nullable YTMULyricsQueueSnapshotAround(id _Nullable controller, NSUInteger before, NSUInteger after);

// Asks the app to load more of the queue: the songs after the loaded ones
// (or the autoplay section still to come), or with `earlier` the ones
// before. YES when the app had more and was asked; the songs arrive when
// its request finishes. The app ignores a second ask while one is out.
BOOL YTMULyricsQueueRequestMore(id _Nullable controller, BOOL earlier);

// Plays the song at the app's queue index. NO when the controller cannot.
BOOL YTMULyricsQueuePlayItem(id _Nullable controller, NSInteger index);

// YES when the controller moves songs the way the app's own queue does.
BOOL YTMULyricsQueueControllerCanReorder(id _Nullable controller);

// Asks the app whether the song at queue index `from` may go where the song
// at `to` is now, and with `commit` moves it there (as a drag in the app's
// own queue does). NO when an index cannot be placed or the app refuses.
BOOL YTMULyricsQueueMoveItem(id _Nullable controller, NSInteger from, NSInteger to, BOOL commit);

// The list. The overlay sets the two controllers, calls -refresh while it
// is on screen (once a second) and shows it in place of the lyrics. Each
// row has a handle on the right: drag it to move the song.
@interface YTMULyricsQueueView : UIView
@property (weak, nonatomic, nullable) id nowPlayingViewController;
@property (weak, nonatomic, nullable) id playerViewController;
@property (readonly, nonatomic) UITableView *tableView;
// Holds the table and carries the edge fade. It does not scroll, so the
// fade stays at the edges of what is on screen.
@property (readonly, nonatomic) UIView *listContainer;
// YES when the app's queue can be reordered (the handles show).
@property (readonly, nonatomic) BOOL reorderAvailable;
@property (readonly, nonatomic) UILabel *headerLabel;
@property (readonly, nonatomic, nullable) YTMULyricsQueueSnapshot *snapshot;
@property (nonatomic) NSTextAlignment headerAlignment;
// YES when a queue controller was found the last time anyone asked.
@property (readonly, nonatomic) BOOL queueAvailable;
// Looks for the queue controller (cheap once found). Returns queueAvailable.
- (BOOL)updateAvailability;
// Re-reads the queue and reloads the list when it changed. Returns YES
// when the list was reloaded.
- (BOOL)refresh;
- (void)scrollToNowPlayingAnimated:(BOOL)animated;
// What a tap on a row does; exposed for the host tests.
- (void)playEntryAtRow:(NSUInteger)row;
// What dropping a dragged row does; exposed for the host tests. NO (and the
// list put back) when the app refuses the move.
- (BOOL)moveEntryFromRow:(NSUInteger)fromRow toRow:(NSUInteger)toRow;
// YES while a row is being dragged.
@property (readonly, nonatomic, getter=isReordering) BOOL reordering;
@end

NS_ASSUME_NONNULL_END
