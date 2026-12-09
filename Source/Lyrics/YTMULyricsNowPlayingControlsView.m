#import "YTMULyricsNowPlayingControlsView.h"
#import "YTMULyricsPanelSupport.h"
#import "YTMULyricsPlaybackState.h"
#import "YTMULyricsWideLayout.h"
#import "../Utils/YTMUKVC.h"
#import "../Utils/YTMUWeakProxy.h"
#import "../Headers/YTPlayerViewController.h"
#import <MediaPlayer/MediaPlayer.h>

NSString *YTMULyricsFormatPlaybackTime(NSTimeInterval seconds) {
    if (!isfinite(seconds) || seconds < 0) seconds = 0;
    long total = (long)floor(seconds);
    long hours = total / 3600;
    long minutes = (total % 3600) / 60;
    long secs = total % 60;
    if (hours > 0) return [NSString stringWithFormat:@"%ld:%02ld:%02ld", hours, minutes, secs];
    return [NSString stringWithFormat:@"%ld:%02ld", minutes, secs];
}

void YTMULyricsNormalizePlaybackSeconds(NSTimeInterval rawTime, NSTimeInterval rawDuration,
                                        NSTimeInterval *outTime, NSTimeInterval *outDuration) {
    NSTimeInterval time = isfinite(rawTime) && rawTime > 0 ? rawTime : 0;
    NSTimeInterval duration = isfinite(rawDuration) && rawDuration > 0 ? rawDuration : 0;
    // No song runs 5.5 hours: a duration that large is milliseconds.
    if (duration > 20000.0) {
        duration /= 1000.0;
        if (time > duration * 1.5) time /= 1000.0;
    } else if (duration > 0 && time > duration * 1.5 && time / 1000.0 <= duration * 1.05) {
        time /= 1000.0;
    }
    if (duration > 0) time = MIN(time, duration);
    if (outTime) *outTime = time;
    if (outDuration) *outDuration = duration;
}

#pragma mark - YouTube Music's own player buttons

UIButton *YTMULyricsAppPlayerButton(id nowPlayingController, NSString *key) {
    if (!key.length || ![nowPlayingController isKindOfClass:[UIViewController class]]) return nil;
    UIViewController *controller = nowPlayingController;
    // Never load the view just to look: an unloaded now-playing screen has
    // no state worth mirroring.
    if (!controller.isViewLoaded) return nil;
    UIView *view = controller.view;
    id controls = YTMUSafeValueForKey(view, @"playerControlsView");
    id button = YTMUSafeValueForKey(controls, key);
    if (![button isKindOfClass:[UIButton class]]) button = YTMUSafeValueForKey(view, key);
    return [button isKindOfClass:[UIButton class]] ? button : nil;
}

static BOOL YTMULyricsReadBool(id target, SEL selector, BOOL *value) {
    if (!target || ![target respondsToSelector:selector]) return NO;
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    const char *type = signature.methodReturnType;
    if (!type || signature.numberOfArguments != 2 || !(strcmp(type, "B") == 0 || strcmp(type, "c") == 0)) return NO;
    BOOL (*getter)(id, SEL) = (BOOL (*)(id, SEL))[target methodForSelector:selector];
    if (!getter) return NO;
    *value = getter(target, selector);
    return YES;
}

BOOL YTMULyricsAppToggleIsOn(id nowPlayingController, NSString *key, UIButton *source) {
    if (!source) return NO;
    // The shuffle button draws its own "on" dot; what the user sees there is
    // the truth.
    SEL dotSelector = NSSelectorFromString(@"selectedIndicatorDot");
    if ([source respondsToSelector:dotSelector]) {
        UIView *dot = YTMUSafeValueForKey(source, @"selectedIndicatorDot");
        if ([dot isKindOfClass:[UIView class]]) return dot.superview != nil && !dot.hidden && dot.alpha > 0.01;
    }
    NSString *stateKey = [key isEqualToString:@"shuffleButton"] ? @"shuffleEnabled" : ([key isEqualToString:@"loopButton"] ? @"loopEnabled" : nil);
    if (stateKey && [nowPlayingController isKindOfClass:[UIViewController class]] && [(UIViewController *)nowPlayingController isViewLoaded]) {
        id controls = YTMUSafeValueForKey([(UIViewController *)nowPlayingController view], @"playerControlsView");
        BOOL on = NO;
        if (YTMULyricsReadBool(controls, NSSelectorFromString(stateKey), &on)) return on;
    }
    return source.selected;
}

static UIColor *YTMULyricsAppButtonTint(UIButton *source) {
    // MDCButton keeps a tint per state; plain buttons use their tintColor.
    SEL tintForState = NSSelectorFromString(@"imageTintColorForState:");
    if ([source respondsToSelector:tintForState]) {
        NSMethodSignature *signature = [source methodSignatureForSelector:tintForState];
        if (signature.numberOfArguments == 3 && signature.methodReturnType[0] == '@') {
            UIColor *(*getter)(id, SEL, UIControlState) = (UIColor *(*)(id, SEL, UIControlState))[source methodForSelector:tintForState];
            UIColor *tint = getter ? getter(source, tintForState, source.state) : nil;
            if ([tint isKindOfClass:[UIColor class]]) return tint;
        }
    }
    return source.imageView.tintColor ?: source.tintColor;
}

BOOL YTMULyricsMirrorAppButton(UIButton *mirror, UIButton *source, NSString *fallbackLabel) {
    if (!mirror) return NO;
    BOOL visible = source != nil && !source.hidden && source.alpha > 0.01;
    UIImage *image = visible ? (source.currentImage ?: [source imageForState:UIControlStateNormal]) : nil;
    if (!image) visible = NO;
    mirror.hidden = !visible;
    if (!visible) return NO;
    if ([mirror imageForState:UIControlStateNormal] != image) [mirror setImage:image forState:UIControlStateNormal];
    UIColor *tint = YTMULyricsAppButtonTint(source) ?: [UIColor whiteColor];
    if (![mirror.tintColor isEqual:tint]) mirror.tintColor = tint;
    mirror.enabled = source.enabled;
    mirror.selected = source.selected;
    mirror.alpha = source.enabled ? MAX(0.35, MIN(1.0, source.alpha)) : 0.35;
    mirror.accessibilityLabel = source.accessibilityLabel.length ? source.accessibilityLabel : fallbackLabel;
    mirror.accessibilityValue = source.accessibilityValue;
    return YES;
}

BOOL YTMULyricsPressAppButton(UIButton *source, id nowPlayingController, SEL fallback) {
    if (source && source.enabled) {
        UIControlEvents events = source.allControlEvents;
        if (events & UIControlEventTouchUpInside) {
            [source sendActionsForControlEvents:UIControlEventTouchUpInside];
            return YES;
        }
        if (events & UIControlEventPrimaryActionTriggered) {
            [source sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
            return YES;
        }
    }
    if (!nowPlayingController || !fallback || ![nowPlayingController respondsToSelector:fallback]) return NO;
    NSMethodSignature *signature = [nowPlayingController methodSignatureForSelector:fallback];
    if (signature.methodReturnType[0] != 'v') return NO;
    if (signature.numberOfArguments == 2) {
        void (*action)(id, SEL) = (void (*)(id, SEL))[nowPlayingController methodForSelector:fallback];
        if (!action) return NO;
        action(nowPlayingController, fallback);
        return YES;
    }
    if (signature.numberOfArguments == 3 && [signature getArgumentTypeAtIndex:2][0] == '@') {
        void (*action)(id, SEL, id) = (void (*)(id, SEL, id))[nowPlayingController methodForSelector:fallback];
        if (!action) return NO;
        action(nowPlayingController, fallback, source);
        return YES;
    }
    return NO;
}

#pragma mark - Scrubber

@interface YTMULyricsScrubber ()
@property (nonatomic, strong) UIView *trackView;
@property (nonatomic, strong) UIView *fillView;
@property (nonatomic) CGFloat currentBarHeight;
@property (nonatomic) CGFloat touchStartX;
@property (nonatomic) float valueAtTouchStart;
@end

@implementation YTMULyricsScrubber

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _maximumValue = 1.0f;
        _barHeight = 6.0;
        _expandedBarHeight = 11.0;
        _currentBarHeight = _barHeight;
        _fillColor = [[UIColor whiteColor] colorWithAlphaComponent:0.78];
        _trackColor = [[UIColor whiteColor] colorWithAlphaComponent:0.22];
        self.backgroundColor = [UIColor clearColor];

        _trackView = [[UIView alloc] initWithFrame:CGRectZero];
        _trackView.userInteractionEnabled = NO;
        _trackView.clipsToBounds = YES;
        _trackView.backgroundColor = _trackColor;
        if (@available(iOS 13.0, *)) _trackView.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_trackView];

        _fillView = [[UIView alloc] initWithFrame:CGRectZero];
        _fillView.userInteractionEnabled = NO;
        _fillView.backgroundColor = _fillColor;
        [_trackView addSubview:_fillView];

        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitAdjustable;
    }
    return self;
}

- (void)setFillColor:(UIColor *)fillColor {
    _fillColor = fillColor;
    self.fillView.backgroundColor = fillColor;
}

- (void)setTrackColor:(UIColor *)trackColor {
    _trackColor = trackColor;
    self.trackView.backgroundColor = trackColor;
}

- (void)setBarHeight:(CGFloat)barHeight {
    _barHeight = barHeight;
    if (!self.isTracking) self.currentBarHeight = barHeight;
    [self setNeedsLayout];
}

- (float)ytmu_clamped:(float)value {
    if (!isfinite(value)) value = self.minimumValue;
    return MIN(MAX(value, self.minimumValue), MAX(self.minimumValue, self.maximumValue));
}

- (void)setMinimumValue:(float)minimumValue {
    _minimumValue = minimumValue;
    _value = [self ytmu_clamped:_value];
    [self setNeedsLayout];
}

- (void)setMaximumValue:(float)maximumValue {
    _maximumValue = maximumValue;
    _value = [self ytmu_clamped:_value];
    [self setNeedsLayout];
}

- (void)setValue:(float)value {
    float clamped = [self ytmu_clamped:value];
    if (clamped == _value) return;
    _value = clamped;
    [self setNeedsLayout];
}

- (CGFloat)ytmu_fraction {
    float range = self.maximumValue - self.minimumValue;
    if (!(range > 0)) return 0.0;
    return MIN(1.0, MAX(0.0, (self.value - self.minimumValue) / range));
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat height = MIN(self.currentBarHeight, self.bounds.size.height);
    CGFloat width = self.bounds.size.width;
    self.trackView.frame = CGRectMake(0.0, floor((self.bounds.size.height - height) / 2.0), width, height);
    self.trackView.layer.cornerRadius = height / 2.0;
    self.fillView.frame = CGRectMake(0.0, 0.0, round(width * [self ytmu_fraction]), height);
}

- (CGRect)fillFrame {
    [self layoutIfNeeded];
    return [self.trackView convertRect:self.fillView.frame toView:self];
}

- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    self.fillView.alpha = enabled ? 1.0 : 0.4;
}

- (void)ytmu_setExpanded:(BOOL)expanded {
    CGFloat target = expanded ? self.expandedBarHeight : self.barHeight;
    if (self.currentBarHeight == target) return;
    self.currentBarHeight = target;
    if (self.window) {
        [UIView animateWithDuration:0.18
                              delay:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{ [self layoutIfNeeded]; }
                         completion:nil];
    }
    [self setNeedsLayout];
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    if (!self.enabled) return NO;
    self.touchStartX = [touch locationInView:self].x;
    self.valueAtTouchStart = self.value;
    [self ytmu_setExpanded:YES];
    return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    CGFloat width = MAX(1.0, self.bounds.size.width);
    CGFloat dx = [touch locationInView:self].x - self.touchStartX;
    float target = [self ytmu_clamped:self.valueAtTouchStart + (float)(dx / width) * (self.maximumValue - self.minimumValue)];
    if (target != self.value) {
        _value = target;
        [self setNeedsLayout];
        [self layoutIfNeeded];
        [self sendActionsForControlEvents:UIControlEventValueChanged];
    }
    return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    [self ytmu_setExpanded:NO];
    [self sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event {
    [self ytmu_setExpanded:NO];
}

- (void)ytmu_stepBy:(float)direction {
    float step = (self.maximumValue - self.minimumValue) / 20.0f;
    self.value = self.value + direction * step;
    [self sendActionsForControlEvents:UIControlEventValueChanged];
    [self sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
}

- (void)accessibilityIncrement {
    [self ytmu_stepBy:1.0f];
}

- (void)accessibilityDecrement {
    [self ytmu_stepBy:-1.0f];
}

@end

#pragma mark - Controls

static UIImage *YTMULyricsControlSymbol(NSString *name, CGFloat pointSize, UIImageSymbolWeight weight) {
    if (@available(iOS 13.0, *)) {
        UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:weight];
        return [UIImage systemImageNamed:name withConfiguration:configuration];
    }
    return nil;
}

static UIImage *YTMULyricsSliderThumb(CGFloat diameter) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = NO;
    CGFloat side = diameter + 8.0;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side) format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextSetShadowWithColor(context.CGContext, CGSizeMake(0, 1), 3.0, [[UIColor blackColor] colorWithAlphaComponent:0.35].CGColor);
        [[UIColor whiteColor] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(4.0, 4.0, diameter, diameter)] fill];
    }];
}

// AVAudioSession, looked up at runtime: the host tests do not link
// AVFoundation, and YouTube Music always has it loaded.
static id YTMULyricsAudioSession(void) {
    Class sessionClass = NSClassFromString(@"AVAudioSession");
    SEL shared = NSSelectorFromString(@"sharedInstance");
    if (!sessionClass || ![sessionClass respondsToSelector:shared]) return nil;
    id (*getter)(id, SEL) = (id (*)(id, SEL))[sessionClass methodForSelector:shared];
    return getter ? getter(sessionClass, shared) : nil;
}

static NSString *const YTMULyricsAudioRouteChangeNotification = @"AVAudioSessionRouteChangeNotification";
static void *YTMULyricsOutputVolumeContext = &YTMULyricsOutputVolumeContext;

// Layout rows, top to bottom.
static const CGFloat kProgressHeight = 22.0;
static const CGFloat kTimeHeight = 14.0;
static const CGFloat kTransportTop = 44.0;
static const CGFloat kTransportHeight = 64.0;
static const CGFloat kVolumeGap = 10.0;
static const CGFloat kVolumeHeight = 24.0;
static const CGFloat kRouteGap = 12.0;
static const CGFloat kRouteHeight = 28.0;

@interface YTMULyricsNowPlayingControlsView ()
@property (nonatomic, strong, readwrite) YTMULyricsScrubber *progressSlider;
@property (nonatomic, strong, readwrite) UILabel *elapsedLabel;
@property (nonatomic, strong, readwrite) UILabel *remainingLabel;
@property (nonatomic, strong, readwrite) UIButton *shuffleButton;
@property (nonatomic, strong, readwrite) UIButton *previousButton;
@property (nonatomic, strong, readwrite) UIButton *playButton;
@property (nonatomic, strong, readwrite) UIButton *nextButton;
@property (nonatomic, strong, readwrite) UIButton *repeatButton;
@property (nonatomic, strong, readwrite) UIView *shuffleIndicator;
@property (nonatomic, strong, readwrite) UIView *repeatIndicator;
@property (nonatomic, strong, readwrite) UIView *routeNamePickerView;
@property (nonatomic) CFTimeInterval volumeViewCreatedAt;
@property (nonatomic, copy) NSString *lastToggleLog;
@property (nonatomic, strong, readwrite) UIView *volumeView;
@property (nonatomic, strong, readwrite) YTMULyricsScrubber *volumeSlider;
@property (nonatomic, strong, readwrite) UIView *routePickerView;
@property (nonatomic, strong, readwrite) UILabel *routeLabel;
@property (nonatomic, strong) UIImageView *volumeLowIcon;
@property (nonatomic, strong) UIImageView *volumeHighIcon;
@property (nonatomic, weak) UISlider *systemVolumeSlider;
// The last readings of each volume source (-1: not read yet).
@property (nonatomic) float lastSessionVolume;
@property (nonatomic) float lastSliderVolume;
@property (nonatomic, strong) id observedAudioSession;
@property (nonatomic, strong) NSTimer *refreshTimer;
@property (nonatomic, readwrite) NSTimeInterval currentTimeSeconds;
@property (nonatomic, readwrite) NSTimeInterval durationSeconds;
@property (nonatomic, readwrite) BOOL displayedPlaying;
// After a tap the app takes a moment to report the new state; until this
// CACurrentMediaTime() the icon shows what the tap asked for.
@property (nonatomic) CFTimeInterval optimisticUntil;
@property (nonatomic) BOOL optimisticPlaying;
// YES while this view's own press is being sent, so the app routing it
// through its command handler is not taken for a second press.
@property (nonatomic) BOOL sendingToggle;
// The bar shows a volume from the system's notification; until this
// CACurrentMediaTime() the slower readings do not move it back. The last
// reading that moved meanwhile is kept (-1 when none) and shown when the
// hold ends, so a change made elsewhere in that time is not lost.
@property (nonatomic) CFTimeInterval volumeHeldUntil;
@property (nonatomic) float heldVolume;
@end

NSNotificationName const YTMULyricsAppPlayingDidChangeNotification = @"YTMULyricsAppPlayingDidChangeNotification";
NSString *const YTMULyricsAppPlayingKey = @"playing";

void YTMULyricsNoteAppPlaying(id controller, BOOL playing) {
    if (!controller) return;
    void (^post)(void) = ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:YTMULyricsAppPlayingDidChangeNotification
                                                            object:controller
                                                          userInfo:@{YTMULyricsAppPlayingKey: @(playing)}];
    };
    if ([NSThread isMainThread]) post();
    else dispatch_async(dispatch_get_main_queue(), post);
}

NSNotificationName const YTMULyricsAppPlayCommandNotification = @"YTMULyricsAppPlayCommandNotification";
NSString *const YTMULyricsAppPlayCommandKey = @"command";

void YTMULyricsNotePlayCommand(YTMULyricsPlayCommand command) {
    void (^post)(void) = ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:YTMULyricsAppPlayCommandNotification
                                                            object:nil
                                                          userInfo:@{YTMULyricsAppPlayCommandKey: @(command)}];
    };
    if ([NSThread isMainThread]) post();
    else dispatch_async(dispatch_get_main_queue(), post);
}

static NSString *const YTMULyricsSystemVolumeNotification = @"SystemVolumeDidChange";
static NSString *const YTMULyricsLegacySystemVolumeNotification = @"AVSystemController_SystemVolumeDidChangeNotification";

float YTMULyricsMediaVolumeFromSystemNotification(NSDictionary *userInfo) {
    if (![userInfo isKindOfClass:[NSDictionary class]]) return -1.0f;
    id category = userInfo[@"AudioCategory"] ?: userInfo[@"AVSystemController_AudioCategoryNotificationParameter"];
    if ([category isKindOfClass:[NSString class]] && ![category isEqualToString:@"Audio/Video"]) return -1.0f;
    id volume = userInfo[@"Volume"] ?: userInfo[@"AVSystemController_AudioVolumeNotificationParameter"];
    if (![volume isKindOfClass:[NSNumber class]]) return -1.0f;
    float value = [volume floatValue];
    return value >= 0.0f && value <= 1.0f ? value : -1.0f;
}

@implementation YTMULyricsNowPlayingControlsView

+ (CGFloat)preferredHeightShowingVolume:(BOOL)showsVolume showingRoute:(BOOL)showsRoute {
    CGFloat height = kTransportTop + kTransportHeight;
    if (showsVolume) height += kVolumeGap + kVolumeHeight;
    if (showsRoute) height += kRouteGap + kRouteHeight;
    return height;
}

- (CGFloat)preferredHeight {
    return [[self class] preferredHeightShowingVolume:self.showsVolume showingRoute:self.showsRoute && self.routePickerView != nil];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _showsVolume = YES;
        _showsRoute = YES;
        _lastSessionVolume = -1.0f;
        _lastSliderVolume = -1.0f;
        _heldVolume = -1.0f;
        self.backgroundColor = [UIColor clearColor];

        _progressSlider = [[YTMULyricsScrubber alloc] initWithFrame:CGRectZero];
        _progressSlider.fillColor = [[UIColor whiteColor] colorWithAlphaComponent:0.72];
        [_progressSlider addTarget:self action:@selector(ytmu_progressChanged:) forControlEvents:UIControlEventValueChanged];
        [_progressSlider addTarget:self action:@selector(ytmu_progressCommitted:) forControlEvents:UIControlEventPrimaryActionTriggered];
        _progressSlider.accessibilityIdentifier = @"lyricsProgress";
        _progressSlider.accessibilityLabel = YTMULyricsPageLocalized(@"LYRICS_PROGRESS", @"Playback position");
        [self addSubview:_progressSlider];

        _elapsedLabel = [self ytmu_timeLabelWithAlignment:NSTextAlignmentLeft];
        _remainingLabel = [self ytmu_timeLabelWithAlignment:NSTextAlignmentRight];

        _shuffleButton = [self ytmu_mirrorButtonWithAction:@selector(toggleShuffle)];
        _previousButton = [self ytmu_transportButtonWithSymbol:@"backward.fill" size:26.0 fallback:@"⏮" action:@selector(skipToPrevious)];
        _previousButton.accessibilityLabel = YTMULyricsPageLocalized(@"LYRICS_KEY_PREVIOUS", @"Previous track");
        _playButton = [self ytmu_transportButtonWithSymbol:@"play.fill" size:38.0 fallback:@"▶" action:@selector(togglePlayPause)];
        _playButton.accessibilityLabel = YTMULyricsPageLocalized(@"LYRICS_KEY_PLAY_PAUSE", @"Play / Pause");
        _nextButton = [self ytmu_transportButtonWithSymbol:@"forward.fill" size:26.0 fallback:@"⏭" action:@selector(skipToNext)];
        _nextButton.accessibilityLabel = YTMULyricsPageLocalized(@"LYRICS_KEY_NEXT", @"Next track");
        _repeatButton = [self ytmu_mirrorButtonWithAction:@selector(cycleRepeat)];
        _shuffleIndicator = [self ytmu_indicatorDot];
        _repeatIndicator = [self ytmu_indicatorDot];

        _volumeSlider = [[YTMULyricsScrubber alloc] initWithFrame:CGRectZero];
        _volumeSlider.barHeight = 5.0;
        _volumeSlider.expandedBarHeight = 10.0;
        _volumeSlider.hidden = YES;
        _volumeSlider.accessibilityLabel = YTMULyricsPageLocalized(@"LYRICS_VOLUME", @"Volume");
        [_volumeSlider addTarget:self action:@selector(ytmu_volumeChanged:) forControlEvents:UIControlEventValueChanged];
        [self addSubview:_volumeSlider];
        _volumeLowIcon = [[UIImageView alloc] initWithImage:YTMULyricsControlSymbol(@"speaker.fill", 11.0, UIImageSymbolWeightSemibold)];
        _volumeHighIcon = [[UIImageView alloc] initWithImage:YTMULyricsControlSymbol(@"speaker.wave.3.fill", 11.0, UIImageSymbolWeightSemibold)];
        for (UIImageView *icon in @[_volumeLowIcon, _volumeHighIcon]) {
            icon.tintColor = [[UIColor whiteColor] colorWithAlphaComponent:0.55];
            icon.contentMode = UIViewContentModeCenter;
            icon.hidden = YES;
            [self addSubview:icon];
        }

        // AirPlay: AVKit's picker opens the system route menu itself.
        Class pickerClass = NSClassFromString(@"AVRoutePickerView");
        if (pickerClass && [pickerClass isSubclassOfClass:[UIView class]]) {
            _routePickerView = [[pickerClass alloc] initWithFrame:CGRectZero];
            _routePickerView.tintColor = [[UIColor whiteColor] colorWithAlphaComponent:0.62];
            YTMUSafeSetValueForKey(_routePickerView, @"activeTintColor", [UIColor whiteColor]);
            [self addSubview:_routePickerView];
        }
        _routeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _routeLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        _routeLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.62];
        _routeLabel.hidden = _routePickerView == nil;
        [self addSubview:_routeLabel];
        if (_routePickerView) {
            // The icon alone is a small target; the device name opens the
            // same menu. A picker can only be opened by touching it, so an
            // all-but-transparent one lies over the name (a view this faint
            // still receives touches).
            _routeNamePickerView = [[pickerClass alloc] initWithFrame:CGRectZero];
            _routeNamePickerView.alpha = 0.02;
            _routeNamePickerView.isAccessibilityElement = NO;
            _routeNamePickerView.accessibilityElementsHidden = YES;
            [self addSubview:_routeNamePickerView];
        }
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(ytmu_appPlayingChanged:)
                                                     name:YTMULyricsAppPlayingDidChangeNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(ytmu_appPlayCommand:)
                                                     name:YTMULyricsAppPlayCommandNotification
                                                   object:nil];
        if (_routePickerView) {
            [[NSNotificationCenter defaultCenter] addObserver:self
                                                     selector:@selector(ytmu_audioRouteChanged:)
                                                         name:YTMULyricsAudioRouteChangeNotification
                                                       object:nil];
        }

        [self refresh];
    }
    return self;
}

- (void)dealloc {
    [_refreshTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self ytmu_stopObservingVolume];
}

- (UILabel *)ytmu_timeLabelWithAlignment:(NSTextAlignment)alignment {
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightSemibold];
    label.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.5];
    label.textAlignment = alignment;
    label.text = @"0:00";
    [self addSubview:label];
    return label;
}

- (UIButton *)ytmu_transportButtonWithSymbol:(NSString *)symbol size:(CGFloat)size fallback:(NSString *)fallback action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImage *image = YTMULyricsControlSymbol(symbol, size, UIImageSymbolWeightBold);
    if (image) {
        [button setImage:image forState:UIControlStateNormal];
    } else {
        [button setTitle:fallback forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:size];
    }
    button.tintColor = [UIColor whiteColor];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    YTMULyricsEnablePointerEffect(button);
    [self addSubview:button];
    return button;
}

// Shuffle and repeat show YouTube Music's own button images, so the app's
// on / off / repeat-one states read exactly as they do in the player.
- (UIButton *)ytmu_mirrorButtonWithAction:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.imageView.contentMode = UIViewContentModeScaleAspectFit;
    button.hidden = YES;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    YTMULyricsEnablePointerEffect(button);
    [self addSubview:button];
    return button;
}

- (UIView *)ytmu_indicatorDot {
    UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 4.0, 4.0)];
    dot.backgroundColor = [UIColor whiteColor];
    dot.layer.cornerRadius = 2.0;
    dot.userInteractionEnabled = NO;
    dot.hidden = YES;
    [self addSubview:dot];
    return dot;
}

- (void)setShowsVolume:(BOOL)showsVolume {
    _showsVolume = showsVolume;
    [self ytmu_updateActivity];
    [self setNeedsLayout];
}

- (void)setShowsRoute:(BOOL)showsRoute {
    if (_showsRoute == showsRoute) return;
    _showsRoute = showsRoute;
    [self setNeedsLayout];
}

#pragma mark - System volume

// The system volume view exists only while the controls are on screen: an
// MPVolumeView anywhere in the window stops iOS from showing its own volume
// overlay (fine while this bar shows the change, wrong once it is gone),
// and the lyrics view in the player tab carries a hidden copy of these
// controls. The visible bar is a scrubber; it moves the volume through the
// MPVolumeView's own slider, which is the supported way to change it.
// Looked up at runtime because not every SDK the host tests build against
// has it.
- (void)ytmu_updateVolumeViewActive:(BOOL)active {
    BOOL wanted = active && self.showsVolume;
    if (wanted && !self.volumeView) {
        Class volumeClass = NSClassFromString(@"MPVolumeView");
        if (!volumeClass || ![volumeClass isSubclassOfClass:[UIView class]]) return;
        self.volumeView = [[volumeClass alloc] initWithFrame:CGRectMake(0.0, 0.0, 200.0, 24.0)];
        self.volumeView.tintColor = [UIColor whiteColor];
        SEL thumbSetter = NSSelectorFromString(@"setVolumeThumbImage:forState:");
        if ([self.volumeView respondsToSelector:thumbSetter]) {
            void (*setThumb)(id, SEL, UIImage *, UIControlState) = (void (*)(id, SEL, UIImage *, UIControlState))[self.volumeView methodForSelector:thumbSetter];
            setThumb(self.volumeView, thumbSetter, YTMULyricsSliderThumb(12.0), UIControlStateNormal);
            setThumb(self.volumeView, thumbSetter, YTMULyricsSliderThumb(18.0), UIControlStateHighlighted);
        }
        [self insertSubview:self.volumeView belowSubview:self.volumeSlider];
        self.volumeViewCreatedAt = CACurrentMediaTime();
        [self ytmu_startObservingVolume];
        [self setNeedsLayout];
    } else if (!wanted && self.volumeView) {
        [self ytmu_stopObservingVolume];
        [self.volumeView removeFromSuperview];
        self.volumeView = nil;
        self.systemVolumeSlider = nil;
        self.lastSessionVolume = -1.0f;
        self.lastSliderVolume = -1.0f;
        self.volumeHeldUntil = 0.0;
        self.heldVolume = -1.0f;
        [self setNeedsLayout];
    }
}

- (UISlider *)ytmu_findSystemVolumeSlider {
    if (self.systemVolumeSlider.superview) return self.systemVolumeSlider;
    if (!self.volumeView) return nil;
    [self.volumeView layoutIfNeeded];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:self.volumeView.subviews];
    NSUInteger visited = 0;
    while (queue.count && visited < 40) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if ([view isKindOfClass:[UISlider class]]) {
            self.systemVolumeSlider = (UISlider *)view;
            return self.systemVolumeSlider;
        }
        [queue addObjectsFromArray:view.subviews];
    }
    return nil;
}

// The system volume has two readings and neither is enough alone.
// AVAudioSession's outputVolume stops following the hardware while the
// app's audio session is inactive: paused, a change in Control Center or
// with the buttons leaves it where it was. MPVolumeView's own slider follows
// the system volume all the time, but only shows up a moment after the view
// is made. Whichever moved since the last look is the news; -1 when
// neither did.
- (float)ytmu_changedSystemVolume {
    id volume = YTMUSafeValueForKey(YTMULyricsAudioSession(), @"outputVolume");
    float session = [volume respondsToSelector:@selector(floatValue)] ? [volume floatValue] : -1.0f;
    UISlider *slider = self.systemVolumeSlider.superview ? self.systemVolumeSlider : nil;
    float system = slider ? slider.value : -1.0f;
    BOOL systemMoved = system >= 0.0f && fabsf(system - self.lastSliderVolume) > 0.001f;
    BOOL sessionMoved = session >= 0.0f && fabsf(session - self.lastSessionVolume) > 0.001f;
    if (system >= 0.0f) self.lastSliderVolume = system;
    if (session >= 0.0f) self.lastSessionVolume = session;
    if (systemMoved) return system;
    if (sessionMoved) return session;
    return -1.0f;
}

- (void)ytmu_updateVolumeSliderValue {
    if (!self.volumeView || self.volumeSlider.isTracking) return;
    float volume = [self ytmu_changedSystemVolume];
    if (self.volumeHeldUntil > 0.0) {
        if (volume >= 0.0f) self.heldVolume = volume;
        if (CACurrentMediaTime() < self.volumeHeldUntil) return;
        self.volumeHeldUntil = 0.0;
        if (volume < 0.0f) volume = self.heldVolume;
        self.heldVolume = -1.0f;
    }
    if (volume >= 0.0f) self.volumeSlider.value = volume;
}

// The volume buttons, a keyboard's volume keys, Control Center: the system
// says so at once, with the new volume. The two readings above can trail
// it by a second or more.
- (void)ytmu_systemVolumeChanged:(NSNotification *)notification {
    float volume = YTMULyricsMediaVolumeFromSystemNotification(notification.userInfo);
    __weak YTMULyricsNowPlayingControlsView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        YTMULyricsNowPlayingControlsView *strongSelf = weakSelf;
        if (!strongSelf.volumeView || strongSelf.volumeSlider.isTracking) return;
        if (volume < 0.0f) {
            [strongSelf ytmu_updateVolumeSliderValue];
            return;
        }
        strongSelf.volumeSlider.value = volume;
        strongSelf.volumeHeldUntil = CACurrentMediaTime() + 1.5;
        strongSelf.heldVolume = -1.0f;   // what was read before the key press is older than it
    });
}

- (void)ytmu_volumeChanged:(YTMULyricsScrubber *)scrubber {
    UISlider *slider = [self ytmu_findSystemVolumeSlider];
    if (!slider) return;
    self.volumeHeldUntil = 0.0;
    self.heldVolume = -1.0f;
    slider.value = scrubber.value;
    [slider sendActionsForControlEvents:UIControlEventValueChanged];
    // What the bar was set to is not news to read back.
    self.lastSliderVolume = slider.value;
}

- (void)ytmu_startObservingVolume {
    [[NSNotificationCenter defaultCenter] removeObserver:self name:YTMULyricsSystemVolumeNotification object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:YTMULyricsLegacySystemVolumeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(ytmu_systemVolumeChanged:) name:YTMULyricsSystemVolumeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(ytmu_systemVolumeChanged:) name:YTMULyricsLegacySystemVolumeNotification object:nil];
    if (self.observedAudioSession) return;
    id session = YTMULyricsAudioSession();
    if (!session || !YTMUKVCCanReadKey(session, @"outputVolume")) return;
    [session addObserver:self forKeyPath:@"outputVolume" options:0 context:YTMULyricsOutputVolumeContext];
    self.observedAudioSession = session;
}

- (void)ytmu_stopObservingVolume {
    [[NSNotificationCenter defaultCenter] removeObserver:self name:YTMULyricsSystemVolumeNotification object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:YTMULyricsLegacySystemVolumeNotification object:nil];
    if (!self.observedAudioSession) return;
    [self.observedAudioSession removeObserver:self forKeyPath:@"outputVolume" context:YTMULyricsOutputVolumeContext];
    self.observedAudioSession = nil;
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != YTMULyricsOutputVolumeContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    __weak YTMULyricsNowPlayingControlsView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf ytmu_updateVolumeSliderValue]; });
}

#pragma mark - AirPlay route

- (void)ytmu_audioRouteChanged:(NSNotification *)notification {
    __weak YTMULyricsNowPlayingControlsView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf ytmu_refreshRouteName]; });
}

- (void)ytmu_refreshRouteName {
    if (!self.routePickerView) return;
    NSArray *outputs = YTMUSafeValueForKeyPath(YTMULyricsAudioSession(), @"currentRoute.outputs");
    id output = [outputs isKindOfClass:[NSArray class]] ? outputs.firstObject : nil;
    NSString *name = YTMUSafeValueForKey(output, @"portName");
    NSString *text = [name isKindOfClass:[NSString class]] ? name : @"";
    if (![self.routeLabel.text isEqualToString:text]) {
        self.routeLabel.text = text;
        [self setNeedsLayout];   // the name's tap target follows its width
    }
}

#pragma mark - Layout

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width;
    self.progressSlider.frame = CGRectMake(0.0, 0.0, W, kProgressHeight);
    self.elapsedLabel.frame = CGRectMake(0.0, kProgressHeight, floor(W / 2.0), kTimeHeight);
    self.remainingLabel.frame = CGRectMake(floor(W / 2.0), kProgressHeight, W - floor(W / 2.0), kTimeHeight);

    // Shuffle and repeat at the edges, the three transport buttons centred,
    // as in Apple Music's iPad player.
    CGFloat midY = kTransportTop + kTransportHeight / 2.0;
    CGFloat centerX = floor(W / 2.0);
    CGFloat spacing = MIN(96.0, MAX(64.0, floor(W * 0.235)));
    self.playButton.frame = CGRectMake(centerX - 32.0, midY - 30.0, 64.0, 60.0);
    self.previousButton.frame = CGRectMake(centerX - spacing - 26.0, midY - 22.0, 52.0, 44.0);
    self.nextButton.frame = CGRectMake(centerX + spacing - 26.0, midY - 22.0, 52.0, 44.0);
    self.shuffleButton.frame = CGRectMake(-6.0, midY - 20.0, 40.0, 40.0);
    self.repeatButton.frame = CGRectMake(W - 34.0, midY - 20.0, 40.0, 40.0);
    self.shuffleIndicator.center = CGPointMake(CGRectGetMidX(self.shuffleButton.frame), midY + 15.0);
    self.repeatIndicator.center = CGPointMake(CGRectGetMidX(self.repeatButton.frame), midY + 15.0);

    CGFloat y = kTransportTop + kTransportHeight;
    BOOL volume = self.showsVolume && self.volumeView != nil;
    self.volumeLowIcon.hidden = !volume;
    self.volumeHighIcon.hidden = !volume;
    if (volume) {
        y += kVolumeGap;
        self.volumeLowIcon.frame = CGRectMake(0.0, y, 16.0, kVolumeHeight);
        self.volumeHighIcon.frame = CGRectMake(W - 22.0, y, 22.0, kVolumeHeight);
        CGFloat x = CGRectGetMaxX(self.volumeLowIcon.frame) + 10.0;
        CGRect bar = CGRectMake(x, y, MAX(40.0, CGRectGetMinX(self.volumeHighIcon.frame) - 10.0 - x), kVolumeHeight);
        self.volumeSlider.frame = bar;
        self.volumeView.frame = bar;
        BOOL found = [self ytmu_findSystemVolumeSlider] != nil;
        // MPVolumeView builds its slider some time after it reaches the
        // window (later in some layouts than others), so give it a few
        // seconds before falling back; the refresh tick keeps looking.
        BOOL waiting = !found && CACurrentMediaTime() - self.volumeViewCreatedAt < 3.0;
        BOOL custom = found || waiting;
        // With the system slider found, the MPVolumeView stays in the
        // window (nearly transparent, untouchable) only to carry changes;
        // otherwise it is shown as is.
        self.volumeSlider.hidden = !custom;
        self.volumeView.alpha = custom ? 0.02 : 1.0;
        self.volumeView.userInteractionEnabled = !custom;
        y += kVolumeHeight;
    } else {
        self.volumeSlider.hidden = YES;
    }

    BOOL route = self.routePickerView != nil && self.showsRoute;
    self.routePickerView.hidden = !route;
    self.routeNamePickerView.hidden = !route;
    self.routeLabel.hidden = !route;
    if (route) {
        y += kRouteGap;
        self.routePickerView.frame = CGRectMake(-4.0, y, kRouteHeight + 4.0, kRouteHeight);
        self.routeLabel.frame = CGRectMake(CGRectGetMaxX(self.routePickerView.frame) + 4.0, y, MAX(40.0, W - kRouteHeight - 8.0), kRouteHeight);
        CGFloat nameWidth = ceil([self.routeLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, kRouteHeight)].width);
        self.routeNamePickerView.frame = CGRectMake(CGRectGetMinX(self.routeLabel.frame) - 4.0, y,
                                                    MIN(self.routeLabel.frame.size.width, MAX(60.0, nameWidth)) + 12.0, kRouteHeight);
    }
}

#pragma mark - Visibility and the refresh timer

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self ytmu_updateActivity];
}

- (void)setHidden:(BOOL)hidden {
    [super setHidden:hidden];
    [self ytmu_updateActivity];
}

- (void)ytmu_updateActivity {
    BOOL wanted = self.window != nil && !self.hidden;
    [self ytmu_updateVolumeViewActive:wanted];
    if (wanted && !self.refreshTimer) {
        self.refreshTimer = [NSTimer timerWithTimeInterval:0.5
                                                    target:[YTMUWeakProxy proxyWithTarget:self]
                                                  selector:@selector(ytmu_timerTick:)
                                                  userInfo:nil
                                                   repeats:YES];
        self.refreshTimer.tolerance = 0.1;
        [[NSRunLoop mainRunLoop] addTimer:self.refreshTimer forMode:NSRunLoopCommonModes];
        [self refresh];
        [self ytmu_refreshRouteName];
    } else if (!wanted && self.refreshTimer) {
        [self.refreshTimer invalidate];
        self.refreshTimer = nil;
    }
}

- (void)ytmu_timerTick:(NSTimer *)timer {
    if (!self.window || self.hidden) {
        [self ytmu_updateActivity];
        return;
    }
    [self refresh];
}

#pragma mark - Reading the player

- (YTPlayerViewController *)ytmu_player {
    return self.playerViewController ?: [YTMULyricsPlaybackState sharedState].playerViewController;
}

- (BOOL)ytmu_readTime:(NSTimeInterval *)time duration:(NSTimeInterval *)duration {
    YTPlayerViewController *player = [self ytmu_player];
    NSTimeInterval rawTime = -1, rawDuration = 0;
    if (player) {
        if ([player respondsToSelector:@selector(currentVideoMediaTime)]) rawTime = player.currentVideoMediaTime;
        if ([player respondsToSelector:@selector(currentVideoTotalMediaTime)]) rawDuration = player.currentVideoTotalMediaTime;
    }
    NSDictionary *info = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
    if (!(isfinite(rawDuration) && rawDuration > 0)) {
        id value = info[MPMediaItemPropertyPlaybackDuration];
        if ([value respondsToSelector:@selector(doubleValue)]) rawDuration = [value doubleValue];
    }
    if (!(isfinite(rawTime) && rawTime >= 0)) {
        NSTimeInterval ms = [[YTMULyricsPlaybackState sharedState] currentPlaybackTimeMs];
        if (isfinite(ms) && ms > 0) {
            rawTime = ms / 1000.0;
        } else {
            id value = info[MPNowPlayingInfoPropertyElapsedPlaybackTime];
            rawTime = [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : -1;
        }
    }
    YTMULyricsNormalizePlaybackSeconds(rawTime, rawDuration, time, duration);
    return rawTime >= 0 && *duration > 0;
}

- (BOOL)ytmu_target:(id)target boolForSelector:(SEL)selector value:(BOOL *)value {
    return YTMULyricsReadBool(target, selector, value);
}

- (BOOL)ytmu_sendToTarget:(SEL)selector {
    id target = self.transportTarget;
    if (!target || ![target respondsToSelector:selector]) return NO;
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    if (signature.numberOfArguments != 2) return NO;
    void (*action)(id, SEL) = (void (*)(id, SEL))[target methodForSelector:selector];
    if (!action) return NO;
    action(target, selector);
    return YES;
}

- (BOOL)ytmu_isPlaying {
    BOOL playing = NO;
    if ([self ytmu_target:self.transportTarget boolForSelector:@selector(isPlaying) value:&playing]) return playing;
    id rate = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate];
    return [rate respondsToSelector:@selector(doubleValue)] && [rate doubleValue] > 0.0;
}

- (BOOL)ytmu_canSkipWithHidden:(SEL)hidden inactive:(SEL)inactive action:(SEL)action {
    id target = self.transportTarget;
    if (!target || ![target respondsToSelector:action]) return NO;
    BOOL flag = NO;
    if ([self ytmu_target:target boolForSelector:hidden value:&flag] && flag) return NO;
    if ([self ytmu_target:target boolForSelector:inactive value:&flag] && flag) return NO;
    return YES;
}

- (void)ytmu_refreshAppButtons {
    id target = self.transportTarget;
    BOOL flag = NO;
    BOOL shuffleHidden = [self ytmu_target:target boolForSelector:NSSelectorFromString(@"isShuffleButtonHidden") value:&flag] && flag;
    UIButton *shuffle = shuffleHidden ? nil : YTMULyricsAppPlayerButton(target, @"shuffleButton");
    BOOL shuffleShown = YTMULyricsMirrorAppButton(self.shuffleButton, shuffle, YTMULyricsPageLocalized(@"LYRICS_SHUFFLE", @"Shuffle"));
    flag = NO;
    BOOL loopHidden = [self ytmu_target:target boolForSelector:NSSelectorFromString(@"isLoopButtonHidden") value:&flag] && flag;
    UIButton *loop = loopHidden ? nil : YTMULyricsAppPlayerButton(target, @"loopButton");
    BOOL loopShown = YTMULyricsMirrorAppButton(self.repeatButton, loop, YTMULyricsPageLocalized(@"LYRICS_REPEAT", @"Repeat"));

    BOOL shuffleOn = shuffleShown && YTMULyricsAppToggleIsOn(target, @"shuffleButton", shuffle);
    BOOL repeatOn = loopShown && YTMULyricsAppToggleIsOn(target, @"loopButton", loop);
    self.shuffleButton.selected = shuffleOn;
    self.repeatButton.selected = repeatOn;
    self.shuffleIndicator.hidden = !shuffleOn;
    self.repeatIndicator.hidden = !repeatOn;
    self.shuffleIndicator.alpha = self.shuffleButton.alpha;
    self.repeatIndicator.alpha = self.repeatButton.alpha;
    NSString *log = [NSString stringWithFormat:@"shuffle=%d/%d repeat=%d/%d", shuffleShown, shuffleOn, loopShown, repeatOn];
    if (![log isEqualToString:self.lastToggleLog]) {
        self.lastToggleLog = log;
        YTMULyricsLog(@"panel app toggles %@ (shown/on)", log);
    }
}

- (void)refresh {
    NSTimeInterval time = 0, duration = 0;
    BOOL known = [self ytmu_readTime:&time duration:&duration];
    self.currentTimeSeconds = time;
    self.durationSeconds = duration;
    if (!self.progressSlider.isTracking) {
        self.progressSlider.maximumValue = (float)MAX(1.0, duration);
        self.progressSlider.value = (float)MIN(time, MAX(1.0, duration));
        [self ytmu_updateTimeLabelsForTime:time duration:duration];
    }
    self.progressSlider.enabled = known && [self ytmu_player] != nil;

    BOOL playing = CACurrentMediaTime() < self.optimisticUntil ? self.optimisticPlaying : [self ytmu_isPlaying];
    [self ytmu_showPlaying:playing];
    BOOL canToggle = self.transportTarget && [self.transportTarget respondsToSelector:@selector(didTapPlayButton)];
    self.playButton.enabled = canToggle;
    self.previousButton.enabled = [self ytmu_canSkipWithHidden:@selector(isPrevButtonHidden) inactive:@selector(isPrevButtonInactive) action:@selector(didTapPrevButton)];
    self.nextButton.enabled = [self ytmu_canSkipWithHidden:@selector(isNextButtonHidden) inactive:@selector(isNextButtonInactive) action:@selector(didTapNextButton)];
    for (UIButton *button in @[self.previousButton, self.playButton, self.nextButton]) {
        button.alpha = button.enabled ? 1.0 : 0.35;
    }
    [self ytmu_refreshAppButtons];
    [self ytmu_updateVolumeSliderValue];
    // Still waiting for MPVolumeView's slider (or past the wait, showing the
    // system one): look again.
    if (self.volumeView && !self.systemVolumeSlider.superview) [self setNeedsLayout];
}

- (void)ytmu_updateTimeLabelsForTime:(NSTimeInterval)time duration:(NSTimeInterval)duration {
    self.elapsedLabel.text = YTMULyricsFormatPlaybackTime(time);
    self.remainingLabel.text = duration > 0 ? [@"-" stringByAppendingString:YTMULyricsFormatPlaybackTime(MAX(0.0, duration - time))] : @"--:--";
    self.progressSlider.accessibilityValue = duration > 0
        ? [NSString stringWithFormat:@"%@ / %@", YTMULyricsFormatPlaybackTime(time), YTMULyricsFormatPlaybackTime(duration)]
        : YTMULyricsFormatPlaybackTime(time);
}

- (void)ytmu_showPlaying:(BOOL)playing {
    if (self.displayedPlaying == playing && [self.playButton imageForState:UIControlStateNormal]) return;
    self.displayedPlaying = playing;
    UIImage *image = YTMULyricsControlSymbol(playing ? @"pause.fill" : @"play.fill", 38.0, UIImageSymbolWeightBold);
    if (image) {
        [self.playButton setImage:image forState:UIControlStateNormal];
    } else {
        [self.playButton setTitle:playing ? @"❚❚" : @"▶" forState:UIControlStateNormal];
    }
}

#pragma mark - Actions

// What the button shows comes from the app: its -setPlaying: (see
// YTMULyricsAppPlayingDidChangeNotification) the moment the player starts or
// stops, whatever did it, and the once-a-second refresh as a fallback. The
// one exception is a press here, which shows the asked-for state at once:
// the app reports it a moment later (longer while the player fades out or
// buffers). A press goes from what the button shows, so quick presses
// alternate; reading -isPlaying at each press made them all ask for the
// same state. A report that matches the presses ends the wait; one that
// does not is an earlier press still settling, and the shown state stands
// until the wait runs out.
- (void)ytmu_appPlayingChanged:(NSNotification *)notification {
    id target = self.transportTarget;
    if (!target || notification.object != target) return;
    BOOL playing = [notification.userInfo[YTMULyricsAppPlayingKey] boolValue];
    if (CACurrentMediaTime() < self.optimisticUntil) {
        if (playing != self.optimisticPlaying) return;
        self.optimisticUntil = 0.0;
    }
    [self ytmu_showPlaying:playing];
}

// A command from outside the panel (see YTMULyricsAppPlayCommandNotification):
// shown at once, the same way as a press here.
- (void)ytmu_appPlayCommand:(NSNotification *)notification {
    if (!self.transportTarget || self.sendingToggle) return;
    NSInteger command = [notification.userInfo[YTMULyricsAppPlayCommandKey] integerValue];
    BOOL shownPlaying = CACurrentMediaTime() < self.optimisticUntil ? self.optimisticPlaying : [self ytmu_isPlaying];
    BOOL playing = command == YTMULyricsPlayCommandPlay ? YES : command == YTMULyricsPlayCommandPause ? NO : !shownPlaying;
    self.optimisticPlaying = playing;
    self.optimisticUntil = CACurrentMediaTime() + 1.6;
    [self ytmu_showPlaying:playing];
    YTMULyricsLog(@"panel play command=%ld to=%d", (long)command, playing ? 1 : 0);
}

- (void)togglePlayPause {
    BOOL shownPlaying = CACurrentMediaTime() < self.optimisticUntil ? self.optimisticPlaying : [self ytmu_isPlaying];
    self.sendingToggle = YES;
    BOOL sent = [self ytmu_sendToTarget:@selector(didTapPlayButton)];
    self.sendingToggle = NO;
    if (!sent) return;
    self.optimisticPlaying = !shownPlaying;
    self.optimisticUntil = CACurrentMediaTime() + 1.6;
    [self ytmu_showPlaying:!shownPlaying];
    YTMULyricsLog(@"panel play toggle to=%d app=%d", shownPlaying ? 0 : 1, [self ytmu_isPlaying] ? 1 : 0);
}

- (void)skipToNext {
    if ([self ytmu_canSkipWithHidden:@selector(isNextButtonHidden) inactive:@selector(isNextButtonInactive) action:@selector(didTapNextButton)]) {
        [self ytmu_sendToTarget:@selector(didTapNextButton)];
    }
}

- (void)skipToPrevious {
    if ([self ytmu_canSkipWithHidden:@selector(isPrevButtonHidden) inactive:@selector(isPrevButtonInactive) action:@selector(didTapPrevButton)]) {
        [self ytmu_sendToTarget:@selector(didTapPrevButton)];
    }
}

// The app changes the button's image when it has applied the new mode
// (shuffling can wait for the server); look again shortly after.
- (void)ytmu_refreshAppButtonsSoon {
    __weak YTMULyricsNowPlayingControlsView *weakSelf = self;
    for (NSNumber *delay in @[@0.15, @0.8]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf ytmu_refreshAppButtons];
        });
    }
}

- (void)toggleShuffle {
    UIButton *source = YTMULyricsAppPlayerButton(self.transportTarget, @"shuffleButton");
    if (YTMULyricsPressAppButton(source, self.transportTarget, NSSelectorFromString(@"didTapShuffleButton:"))) {
        [self ytmu_refreshAppButtons];
        [self ytmu_refreshAppButtonsSoon];
    }
}

- (void)cycleRepeat {
    UIButton *source = YTMULyricsAppPlayerButton(self.transportTarget, @"loopButton");
    if (YTMULyricsPressAppButton(source, self.transportTarget, NSSelectorFromString(@"didTapMDCLoopButton:"))) {
        [self ytmu_refreshAppButtons];
        [self ytmu_refreshAppButtonsSoon];
    }
}

- (void)seekToSeconds:(NSTimeInterval)seconds {
    YTPlayerViewController *player = [self ytmu_player];
    if (!player || ![player respondsToSelector:@selector(seekToTime:)]) return;
    NSTimeInterval time = 0, duration = 0;
    [self ytmu_readTime:&time duration:&duration];
    NSTimeInterval target = MAX(0.0, seconds);
    if (duration > 1.0) target = MIN(target, duration - 1.0);
    [player seekToTime:(CGFloat)target];
    self.currentTimeSeconds = target;
    if (!self.progressSlider.isTracking) {
        self.progressSlider.value = (float)target;
        [self ytmu_updateTimeLabelsForTime:target duration:duration];
    }
}

- (void)seekBySeconds:(NSTimeInterval)delta {
    NSTimeInterval time = 0, duration = 0;
    [self ytmu_readTime:&time duration:&duration];
    [self seekToSeconds:time + delta];
}

- (void)ytmu_progressChanged:(YTMULyricsScrubber *)scrubber {
    // While dragging, the labels follow the bar; the seek happens once, on
    // release, so the player is not flooded with seeks.
    [self ytmu_updateTimeLabelsForTime:scrubber.value duration:self.durationSeconds];
}

- (void)ytmu_progressCommitted:(YTMULyricsScrubber *)scrubber {
    [self seekToSeconds:scrubber.value];
}

@end
