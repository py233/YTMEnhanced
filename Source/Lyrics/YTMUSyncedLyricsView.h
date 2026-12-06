#import <UIKit/UIKit.h>
#import "YTMULyricsTypes.h"

@class YTPlayerViewController;

NS_ASSUME_NONNULL_BEGIN

@interface YTMUSyncedLyricsView : UIView
@property (nonatomic, weak, nullable) YTPlayerViewController *playerViewController;
// While the user is dragging (or the scroll is still decelerating) the view
// never auto-follows the active line; once the interaction ends it waits
// this long — every new interaction resets the wait — before smoothly
// scrolling back. The karaoke highlight keeps updating throughout.
@property (nonatomic) NSTimeInterval followResumeDelay;   // default 3.0
// Large-screen styling, set by the lyrics panel; the defaults are the phone
// look. Call -reloadFromManager after changing them.
@property (nonatomic) CGFloat fontScale;                 // × the user's font size, default 1
@property (nonatomic) NSTextAlignment lineAlignment;     // default NSTextAlignmentNatural
@property (nonatomic) CGFloat followAnchor;              // active line's height in the view, 0…1, default 0.48
// Soft fade at the top and bottom edges, plus enough inset that the first
// and last lines can reach the follow anchor.
@property (nonatomic) BOOL fadesEdges;
// Every line bold, not just the current one (Apple Music's look).
@property (nonatomic) BOOL boldLines;
// Effective point size of the main line text (user size × fontScale).
@property (nonatomic, readonly) CGFloat effectiveFontSize;
- (void)reloadFromManager;
- (void)updatePlaybackTimeMs:(NSTimeInterval)timeMs;
@end

NS_ASSUME_NONNULL_END
