#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Which arrangement the lyrics panel uses. The choice is made from the
// panel's own size, never from the device model: an iPad in landscape is
// wide, an iPad in portrait is tall, and anything narrow or short (every
// iPhone, an iPhone in landscape) keeps the original compact layout.
typedef NS_ENUM(NSInteger, YTMULyricsPanelLayoutMode) {
    YTMULyricsPanelLayoutModeCompact = 0,
    YTMULyricsPanelLayoutModeWide,   // cover + player on the left, lyrics on the right
    YTMULyricsPanelLayoutModeTall,   // cover + player in a band on top, lyrics below
};

// Smallest panel that gets a wide or tall layout. 700 × 600 points admits
// every iPad (the mini is 744 wide in portrait, 744 tall in landscape) and
// keeps every iPhone, in either orientation, compact.
extern const CGFloat YTMULyricsPanelRegularMinWidth;
extern const CGFloat YTMULyricsPanelRegularMinHeight;

YTMULyricsPanelLayoutMode YTMULyricsPanelLayoutModeForSize(CGSize size, BOOL wideLayoutEnabled);
BOOL YTMULyricsPanelSizeIsRegular(CGSize size);

// Settings keys (seeded in YTMUSettingsBuiltInDefaults).
extern NSString *const YTMULyricsWideLayoutKey;        // BOOL, default YES
extern NSString *const YTMULyricsWideAlignmentKey;     // "left" | "center", default "left"
extern NSString *const YTMULyricsWideBackgroundKey;    // "artwork" | "animated" | "solid", default "artwork"
extern NSString *const YTMULyricsWideControlsKey;      // BOOL, default YES
extern NSString *const YTMULyricsWideImmersiveKey;     // BOOL, default NO
extern NSString *const YTMULyricsKeepScreenOnKey;      // BOOL, default NO

// How much the lyrics grow over the user's font size in each layout.
CGFloat YTMULyricsPanelFontScale(YTMULyricsPanelLayoutMode mode, BOOL immersive);

// Where the active lyric line sits in the lyrics view (0 top … 1 bottom).
// Large layouts read from higher up the page, as Apple Music does.
CGFloat YTMULyricsPanelFollowAnchor(YTMULyricsPanelLayoutMode mode, BOOL immersive);

// The square tool buttons stacked at the top right of the lyrics: lyrics
// source, text size, translation, up next.
extern const NSUInteger YTMULyricsWideToolButtonCount;

// Frames for every element of a wide or tall layout, in the panel's
// coordinate space. Pure geometry so the host tests can check it without
// building any views. Frames of elements a layout does not show are
// CGRectZero.
//
// Wide: the cover, a title row (title and artist on the left, the ⋯ menu
// on the right) and the player sit in one column on
// the left, vertically centred; the lyrics fill the right half, left
// aligned. Tall: the same pieces in a band across the top, lyrics below.
// Lyrics only: a small header row, the lyrics take the page. In every
// large layout a grabber at the top centre closes the panel, the tool
// buttons sit at the top right of the lyrics and the lyrics-only toggle at
// the bottom right.
@interface YTMULyricsWideLayoutSpec : NSObject
@property (nonatomic, readonly) YTMULyricsPanelLayoutMode mode;
@property (nonatomic, readonly) BOOL immersive;
@property (nonatomic, readonly) CGRect artworkFrame;
@property (nonatomic, readonly) CGRect titleFrame;
@property (nonatomic, readonly) CGRect artistFrame;
@property (nonatomic, readonly) CGRect menuButtonFrame;
@property (nonatomic, readonly) CGRect controlsFrame;
@property (nonatomic, readonly) CGRect lyricsFrame;
@property (nonatomic, readonly) CGRect attributionFrame;
@property (nonatomic, readonly) CGRect grabberFrame;
@property (nonatomic, readonly) CGRect immersiveButtonFrame;
@property (nonatomic, readonly, copy) NSArray<NSValue *> *toolButtonFrames;   // YTMULyricsWideToolButtonCount CGRects
@property (nonatomic, readonly) NSTextAlignment titleAlignment;
@property (nonatomic, readonly) CGFloat titleFontSize;
@property (nonatomic, readonly) CGFloat artistFontSize;

+ (instancetype)specForBounds:(CGSize)bounds
                   safeInsets:(UIEdgeInsets)safe
                         mode:(YTMULyricsPanelLayoutMode)mode
                    immersive:(BOOL)immersive
                showsControls:(BOOL)showsControls
              controlsHeight:(CGFloat)controlsHeight
               centeredLyrics:(BOOL)centered;
@end

// The lyrics text-view content restyled for a wide panel: every font scaled,
// every paragraph aligned. Returns the input unchanged for scale 1 and
// natural alignment.
NSAttributedString *YTMULyricsScaledAttributedText(NSAttributedString *text, CGFloat scale, NSTextAlignment alignment);

// Trackpad / mouse pointer feedback on iPadOS 13.4+; no-ops elsewhere.
// Buttons get the system highlight; a plain view (a lyric line) gets a
// hover highlight. Adding twice to the same view is harmless.
void YTMULyricsEnablePointerEffect(UIButton *button);
void YTMULyricsAddPointerHover(UIView *view);

NS_ASSUME_NONNULL_END
