#import <UIKit/UIKit.h>
#import "YTMULyricsTabOverlayView.h"
#import "../Headers/YTPlayerViewController.h"


// Full-screen modal host for YTMULyricsTabOverlayView, presented from the
// Lyrics chip in the Now Playing action bar. Lets the overlay use its large
// layout on an iPad, and adds hardware-keyboard shortcuts and the optional
// keep-screen-on while it is visible.
@interface YTMULyricsPanelViewController : UIViewController
@property (retain, nonatomic) YTMULyricsTabOverlayView *lyricsOverlayView;
@property (retain, nonatomic) UIButton *closeButton;
@property (assign, nonatomic) YTPlayerViewController *playerViewController;
// YouTube Music's YTMNowPlayingViewController, for play / pause / skip.
// When nil the controller looks for one among its presenter's children.
@property (weak, nonatomic) id nowPlayingViewController;
// The idle-timer state found when the panel appeared, put back when it goes.
@property (readonly, nonatomic) BOOL savedIdleTimerDisabled;

// Drag-to-close (large layouts): the overlay's dismissPan drives these; the
// panel slides down with the finger over YouTube Music's own screen and
// closes when let go past a third of the way or with a downward flick, else
// springs back. Exposed for the host tests, which cannot fake a pan.
@property (readonly, nonatomic) BOOL interactivelyDismissing;
- (void)ytmu_beginInteractiveDismiss;
- (void)ytmu_updateInteractiveDismiss:(CGFloat)progress;
- (void)ytmu_endInteractiveDismissClosing:(BOOL)close;
@end
