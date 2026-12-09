#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Which arrangement the lyrics panel uses. The choice is made from the
// panel's own size, never from the device model: an iPad in landscape is
// wide, an iPad in portrait is tall, a phone-sized panel gets the phone
// layouts (an iPad's narrow split view too). Compact is the original
// layout: the player tab's overlay, and every panel while the large layout
// is switched off.
typedef NS_ENUM(NSInteger, YTMULyricsPanelLayoutMode) {
    YTMULyricsPanelLayoutModeCompact = 0,
    YTMULyricsPanelLayoutModeWide,        // cover + player on the left, lyrics on the right
    YTMULyricsPanelLayoutModeTall,        // cover + player in a band on top, lyrics below
    YTMULyricsPanelLayoutModePhone,       // header row on top, lyrics, player and tools at the bottom
    YTMULyricsPanelLayoutModePhoneWide,   // a phone on its side: Wide, smaller
};

// Smallest panel that gets a wide or tall layout. 700 × 600 points admits
// every iPad (the mini is 744 wide in portrait, 744 tall in landscape) and
// keeps every iPhone, in either orientation, compact.
extern const CGFloat YTMULyricsPanelRegularMinWidth;
extern const CGFloat YTMULyricsPanelRegularMinHeight;

YTMULyricsPanelLayoutMode YTMULyricsPanelLayoutModeForSize(CGSize size, BOOL wideLayoutEnabled);
BOOL YTMULyricsPanelSizeIsRegular(CGSize size);
// Wide or Tall: the iPad layouts, whose menus open as cards.
BOOL YTMULyricsPanelLayoutModeIsLarge(YTMULyricsPanelLayoutMode mode);
// Phone or PhoneWide.
BOOL YTMULyricsPanelLayoutModeIsPhone(YTMULyricsPanelLayoutMode mode);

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
// Every layout but Compact reads from higher up the page, as Apple Music
// does.
CGFloat YTMULyricsPanelFollowAnchor(YTMULyricsPanelLayoutMode mode, BOOL immersive);

// The square tool buttons stacked at the top right of the lyrics: lyrics
// source, text size, translation, up next. The phone layouts add AirPlay
// (routeButtonFrame).
extern const NSUInteger YTMULyricsWideToolButtonCount;

// `count` squares of side `side` spread across `row`, the first at its left
// edge and the last at its right, centred in its height.
NSArray<NSValue *> *YTMULyricsSpreadFrames(CGRect row, NSUInteger count, CGFloat side);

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
//
// Phone: the grabber, a header row (small cover, title and artist, ⋯), the
// lyrics, and at the bottom the player over a row of tool buttons (source,
// text size, translation, AirPlay, up next). `immersive` here means the
// player has been put away (it hides itself while a song plays): the
// lyrics and their attribution reach down to the bottom, and the player's
// frames stay where they were so it fades in place. PhoneWide: Wide's
// arrangement in a phone's height, AirPlay under the tool buttons.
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
// AirPlay among the tool buttons (phone layouts; CGRectZero otherwise).
@property (nonatomic, readonly) CGRect routeButtonFrame;
// The bottom row the phone's tool buttons are spread across (Phone only):
// toolButtonFrames and routeButtonFrame are those spots with every button
// shown; the panel spreads the ones it shows over the row.
@property (nonatomic, readonly) CGRect toolRowFrame;
@property (nonatomic, readonly) CGFloat toolButtonSide;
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
