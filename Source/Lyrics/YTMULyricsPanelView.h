#import <UIKit/UIKit.h>
#import "../Headers/YTPlayerViewController.h"
#import "YTMUSyncedLyricsView.h"
#import "YTMULyricsWideLayout.h"
#import "YTMULyricsNowPlayingControlsView.h"
#import "YTMULyricsQueue.h"


// The lyrics page shown by YTMULyricsPanelViewController: now-playing
// header, plain or synced lyrics, the player, tool buttons and a menu.
//
// It lays itself out from its own size (see YTMULyricsWideLayout.h). A
// large panel (an iPad) is wide in landscape — cover, title and player on
// the left, lyrics on the right, after Apple Music's iPad player — and tall
// in portrait. A phone-sized panel takes Apple Music's iPhone lyrics screen:
// a header row, the lyrics, and the player with the tool buttons at the
// bottom, put away while a song plays and brought back by a tap; on its
// side, a smaller wide layout.

@interface YTMULyricsPanelView : UIView
@property (retain, nonatomic) UIImageView *artworkImageView;
@property (retain, nonatomic) UILabel *nowPlayingTitleLabel;
@property (retain, nonatomic) UILabel *nowPlayingArtistLabel;
@property (retain, nonatomic) UIButton *menuButton;
@property (retain, nonatomic) UITextView *lyricsTextView;
@property (retain, nonatomic) YTMUSyncedLyricsView *syncedLyricsView;
@property (retain, nonatomic) UILabel *attributionLabel;
@property (retain, nonatomic) UIView *sheetBackdropView;
@property (retain, nonatomic) UIView *sheetContentView;
@property (retain, nonatomic) UILabel *sheetValueLabel;
@property (weak, nonatomic) UISlider *pendingFontSlider;
@property (assign, nonatomic) NSTimeInterval lastFontCommitTime;
@property (copy, nonatomic) NSString *lastRenderSignature;
@property (assign, nonatomic) YTPlayerViewController *playerViewController;

// Set by the first layout pass.
@property (readonly, nonatomic) YTMULyricsPanelLayoutMode layoutMode;
@property (readonly, nonatomic) YTMULyricsWideLayoutSpec *currentSpec;   // nil before the first layout
// YouTube Music's YTMNowPlayingViewController: play / pause / skip go through it.
@property (weak, nonatomic) id nowPlayingViewController;
@property (retain, nonatomic) YTMULyricsNowPlayingControlsView *controlsView;
@property (retain, nonatomic) UIImageView *backgroundImageView;
@property (retain, nonatomic) UIView *backgroundDimView;
// The animated backdrop's drifting patches of cover colour (hidden unless
// the background is Animated).
@property (readonly, copy, nonatomic) NSArray<UIImageView *> *backdropBlobViews;
// The Plain backdrop's colour for the current cover (nil before one).
@property (readonly, strong, nonatomic) UIColor *plainBackdropColor;
@property (retain, nonatomic) UIView *artworkShadowView;
// Square tool buttons at the top right of the lyrics.
@property (retain, nonatomic) UIButton *sourceChipButton;
@property (retain, nonatomic) UIButton *textSizeChipButton;
@property (retain, nonatomic) UIButton *translateButton;
// Up next: swaps the lyrics for YouTube Music's queue. Shown only when the
// app's queue controller can be found (see YTMULyricsQueue.h).
@property (retain, nonatomic) UIButton *queueButton;
@property (retain, nonatomic) YTMULyricsQueueView *queueView;
@property (readonly, nonatomic) BOOL showingQueue;
// Lyrics-only toggle, bottom right.
@property (retain, nonatomic) UIButton *immersiveButton;
// AirPlay among the tool buttons in the phone layouts (nil when AVKit has
// no route picker).
@property (readonly, nonatomic) UIView *routeButtonView;
// The phone's player and tool buttons are put away (portrait only): they
// go after playerIdleSeconds without a touch while a song plays, and come
// back on a tap, a pause, or a tap on the cover. Never while VoiceOver
// runs, a menu or up next is open, or a finger is down.
@property (readonly, nonatomic) BOOL playerHidden;
@property (assign, nonatomic) NSTimeInterval playerIdleSeconds;   // default 4
- (void)ytmu_setPlayerHidden:(BOOL)hidden animated:(BOOL)animated;
// What the idle timer runs (host tests call it instead of waiting).
- (void)ytmu_playerIdleTimerFired:(NSTimer *)timer;
// Top-centre grabber. The panel follows a downward drag that starts on it
// (or anywhere outside the lyrics, the queue and the controls) and closes
// when let go far or fast enough; see dismissPan.
@property (retain, nonatomic) UIButton *grabberButton;
// The drag-to-close gesture. The view decides where it may start; the panel
// controller adds itself as a target and drives the dismissal.
@property (readonly, nonatomic) UIPanGestureRecognizer *dismissPan;
// Called to close the panel (VoiceOver on the grabber, Escape). Set by the
// panel.
@property (copy, nonatomic) void (^closeHandler)(void);
// Called when the grabber is tapped (the panel nudges to say "drag me").
@property (copy, nonatomic) void (^grabberTapHandler)(void);
@property (copy, nonatomic) NSString *highResArtworkURL;
@property (retain, nonatomic) UIImage *highResArtwork;
@property (readonly, nonatomic) BOOL sheetIsCard;
// The sheet's title bar: it stays put while the rows scroll. On a card it
// has a grabber and moves the card when dragged; a sheet opened from the
// menu has a back button that returns to it.
@property (readonly, weak, nonatomic) UIView *sheetHeaderView;
@property (readonly, weak, nonatomic) UIButton *sheetBackButton;
// Moves the open card by `delta`, kept on screen; with `finished`, cards
// open there from then on (while the window keeps its size). What dragging
// the title bar does; exposed for the host tests.
- (void)ytmu_moveCardBy:(CGPoint)delta finished:(BOOL)finished;
// Cards open next to their button again (host tests).
+ (void)ytmu_forgetCardPosition;
- (void)ytmu_sheetBack;
- (void)ytmu_togglePlayPause;
- (void)ytmu_skipToNext;
- (void)ytmu_skipToPrevious;
- (void)ytmu_seekBySeconds:(NSTimeInterval)delta;
- (void)ytmu_adjustFontSizeBy:(CGFloat)delta;
- (void)ytmu_toggleImmersive;
- (void)ytmu_toggleTranslation;
- (void)ytmu_toggleQueue;
- (void)ytmu_closePanel;

- (void)ytmu_renderLyrics;
- (void)ytmu_updateNowPlayingHeader;
- (void)ytmu_presentLyricsMenu:(UIButton *)sender;
- (void)ytmu_presentSourceMenuFromView:(UIView *)sourceView;
- (void)ytmu_presentSourceMenuFromCurrentSheet;
- (void)ytmu_presentFontSheet;
- (void)ytmu_presentTimingSheet;
- (UIButton *)ytmu_sheetDoneButtonAtY:(CGFloat)y title:(NSString *)title;
- (void)ytmu_sheetSwitchChanged:(UISwitch *)sender;
- (void)ytmu_sheetSourceSelected:(UIButton *)sender;
- (void)ytmu_fontSliderChanged:(UISlider *)sender;
- (void)ytmu_timingButtonTapped:(UIButton *)sender;
- (void)ytmu_dismissSheet;
- (void)ytmu_handleLyricsSettingsDidChange:(NSNotification *)notification;
- (void)ytmu_applyTimingOffsetChange;
@end
