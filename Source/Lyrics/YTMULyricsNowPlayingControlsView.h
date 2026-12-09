#import <UIKit/UIKit.h>

@class YTPlayerViewController;

NS_ASSUME_NONNULL_BEGIN

// What the controls ask of YouTube Music's own now-playing screen
// (YTMNowPlayingViewController). Every method is optional and checked with
// -respondsToSelector: before use, and the BOOL getters additionally by
// their runtime return type, so an app update that renames one disables
// that button instead of crashing.
@protocol YTMULyricsTransportTarget <NSObject>
@optional
- (void)didTapPlayButton;
- (void)didTapNextButton;
- (void)didTapPrevButton;
- (BOOL)isPlaying;
- (BOOL)isNextButtonHidden;
- (BOOL)isPrevButtonHidden;
- (BOOL)isNextButtonInactive;
- (BOOL)isPrevButtonInactive;
@end

// "1:05", "12:00", "1:02:03". Negative and non-finite inputs read as 0.
NSString *YTMULyricsFormatPlaybackTime(NSTimeInterval seconds);

// The player reports seconds; a few builds and the lock-screen fallback
// have been seen in milliseconds. Converts both values to seconds,
// guessing the unit from the duration's magnitude.
void YTMULyricsNormalizePlaybackSeconds(NSTimeInterval rawTime, NSTimeInterval rawDuration,
                                        NSTimeInterval *outTime, NSTimeInterval *outDuration);

// One of YouTube Music's own player buttons ("shuffleButton", "loopButton"),
// found under its now-playing controller's view (YTMNowPlayingView, then
// its YTMPlayerControlsView). nil when the app has no such button.
UIButton *_Nullable YTMULyricsAppPlayerButton(id _Nullable nowPlayingController, NSString *key);

// Whether the app shows that button as on. YouTube Music marks an active
// shuffle / repeat with a dot under the icon rather than a different
// image, so the image alone does not say. Read from, in order: the
// shuffle button's own dot (YTMShuffleButton -selectedIndicatorDot), the
// player controls' -shuffleEnabled / -loopEnabled, the button's selected
// state.
BOOL YTMULyricsAppToggleIsOn(id _Nullable nowPlayingController, NSString *key, UIButton *_Nullable source);

// Makes `mirror` look like the app's `source` button: same image (so the
// app's own on / off / repeat-one glyphs), tint, dimming, enabled state and
// accessibility label. Hides `mirror` when there is no source or the app
// hides it. Returns whether the mirror is visible.
BOOL YTMULyricsMirrorAppButton(UIButton *mirror, UIButton *_Nullable source, NSString *fallbackLabel);

// Presses the app's button: its own target-action when it has one, else
// `fallback` (a one-argument now-playing selector such as
// didTapShuffleButton:) with the button. Returns whether anything ran.
BOOL YTMULyricsPressAppButton(UIButton *_Nullable source, id _Nullable nowPlayingController, SEL _Nullable fallback);

// Apple Music-style bar: no thumb, a thin rounded track that thickens while
// held, dragged from anywhere (relative to where the finger went down).
// Sends ValueChanged while dragging and PrimaryActionTriggered once the
// finger lifts or VoiceOver adjusts it.
@interface YTMULyricsScrubber : UIControl
@property (nonatomic) float minimumValue;   // default 0
@property (nonatomic) float maximumValue;   // default 1
@property (nonatomic) float value;
@property (nonatomic, strong) UIColor *fillColor;
@property (nonatomic, strong) UIColor *trackColor;
@property (nonatomic) CGFloat barHeight;            // default 6
@property (nonatomic) CGFloat expandedBarHeight;    // default 11
@property (nonatomic, readonly) CGRect fillFrame;   // for tests
@end

// Progress bar with elapsed / remaining time; shuffle, previous,
// play-pause, next and repeat; the system volume; and the AirPlay route.
// The player strip of the wide lyrics panel. Refreshes itself twice a
// second while on screen.
@interface YTMULyricsNowPlayingControlsView : UIView
@property (nonatomic, weak, nullable) id transportTarget;
@property (nonatomic, weak, nullable) YTPlayerViewController *playerViewController;
@property (nonatomic) BOOL showsVolume;   // default YES
// The AirPlay row under the player (default YES). The phone layouts show
// AirPlay among their tool buttons instead.
@property (nonatomic) BOOL showsRoute;

@property (nonatomic, strong, readonly) YTMULyricsScrubber *progressSlider;
@property (nonatomic, strong, readonly) UILabel *elapsedLabel;
@property (nonatomic, strong, readonly) UILabel *remainingLabel;
@property (nonatomic, strong, readonly) UIButton *shuffleButton;
@property (nonatomic, strong, readonly) UIButton *previousButton;
@property (nonatomic, strong, readonly) UIButton *playButton;
@property (nonatomic, strong, readonly) UIButton *nextButton;
@property (nonatomic, strong, readonly) UIButton *repeatButton;
// The dots under shuffle and repeat while they are on, as in the app.
@property (nonatomic, strong, readonly) UIView *shuffleIndicator;
@property (nonatomic, strong, readonly) UIView *repeatIndicator;
// The system volume, created only while the controls are on screen.
// volumeSlider is the visible bar; volumeView is the MPVolumeView that
// carries the change to the system (shown itself only if its slider can't
// be found).
@property (nonatomic, strong, readonly, nullable) UIView *volumeView;
@property (nonatomic, strong, readonly) YTMULyricsScrubber *volumeSlider;
// AirPlay picker and the name of the current output, when AVKit has one.
// The name opens the picker too: a second, invisible picker lies over it.
@property (nonatomic, strong, readonly, nullable) UIView *routePickerView;
@property (nonatomic, strong, readonly, nullable) UIView *routeNamePickerView;
@property (nonatomic, strong, readonly) UILabel *routeLabel;

// State as of the last -refresh, for tests and the keyboard shortcuts.
@property (nonatomic, readonly) NSTimeInterval currentTimeSeconds;
@property (nonatomic, readonly) NSTimeInterval durationSeconds;
@property (nonatomic, readonly) BOOL displayedPlaying;

// Height the controls need with their current options.
@property (nonatomic, readonly) CGFloat preferredHeight;
+ (CGFloat)preferredHeightShowingVolume:(BOOL)showsVolume showingRoute:(BOOL)showsRoute;
- (void)refresh;
- (void)togglePlayPause;
- (void)skipToNext;
- (void)skipToPrevious;
- (void)toggleShuffle;
- (void)cycleRepeat;
- (void)seekBySeconds:(NSTimeInterval)delta;
- (void)seekToSeconds:(NSTimeInterval)seconds;
@end

// YouTube Music's now-playing controller has a new playing state: its
// -setPlaying:, which the app calls whenever the player starts or stops,
// however that came about (its own button, the space bar here, a keyboard's
// media key, Control Center, headphones). Hooked in SelectableLyrics.x; the
// panel's play button follows at once instead of at its next poll.
FOUNDATION_EXPORT NSNotificationName const YTMULyricsAppPlayingDidChangeNotification;
FOUNDATION_EXPORT NSString *const YTMULyricsAppPlayingKey;   // NSNumber BOOL in the userInfo
void YTMULyricsNoteAppPlaying(id controller, BOOL playing);

// A play / pause command reached the app from outside the panel: a
// keyboard's media key, Control Center, headphones, a car. They all go
// through -[YTMWatchViewController handleRemoteControlEvent:] (hooked in
// SelectableLyrics.x). The panel shows the asked-for state at once, as for a
// press of its own button; the app's -setPlaying: report confirms it a
// moment later, once the player has actually stopped or started.
typedef NS_ENUM(NSInteger, YTMULyricsPlayCommand) {
    YTMULyricsPlayCommandToggle,
    YTMULyricsPlayCommandPlay,
    YTMULyricsPlayCommandPause,
};
FOUNDATION_EXPORT NSNotificationName const YTMULyricsAppPlayCommandNotification;
FOUNDATION_EXPORT NSString *const YTMULyricsAppPlayCommandKey;   // NSNumber YTMULyricsPlayCommand
void YTMULyricsNotePlayCommand(YTMULyricsPlayCommand command);

// The system's own volume-change notifications (what MPVolumeView's slider
// updates from), with the new volume in their userInfo: "SystemVolumeDidChange"
// on iOS 15 and later, "AVSystemController_SystemVolumeDidChangeNotification"
// before. -1 when `userInfo` carries no media volume (the ringer's, say).
float YTMULyricsMediaVolumeFromSystemNotification(NSDictionary *_Nullable userInfo);

NS_ASSUME_NONNULL_END
