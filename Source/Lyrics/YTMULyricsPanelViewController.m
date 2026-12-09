#import "YTMULyricsPanelViewController.h"
#import "YTMULyricsPanelSupport.h"
#import "YTMULyricsWideLayout.h"

// Slides the panel down over the screen it was presented from. Used only
// for the drag-to-close, which drives it through a percent-driven
// interaction; a plain dismissal keeps UIKit's own animation.
@interface YTMULyricsPanelDismissAnimator : NSObject <UIViewControllerAnimatedTransitioning>
@end

// UIKit starts the dismissal a run-loop turn after it is asked to, and a
// percent-driven transition drops updates (and a release) that arrive
// before its animation is set up: a quick flick then did nothing, and the
// panel stood still for the first moment of a drag. Held and replayed.
@interface YTMULyricsPanelDismissInteraction : UIPercentDrivenInteractiveTransition
@property (nonatomic) BOOL started;
@property (nonatomic) CGFloat pendingPercent;
@property (nonatomic) NSInteger pendingEnd;   // 1 finish, -1 cancel
@end

@implementation YTMULyricsPanelDismissInteraction
- (void)startInteractiveTransition:(id<UIViewControllerContextTransitioning>)context {
    [super startInteractiveTransition:context];
    // Even just started, an update is lost until the animation is set up a
    // turn later: replay then.
    dispatch_async(dispatch_get_main_queue(), ^{
        self.started = YES;
        if (self.pendingEnd > 0) {
            if (self.pendingPercent > 0.0) [super updateInteractiveTransition:self.pendingPercent];
            [super finishInteractiveTransition];
        } else if (self.pendingEnd < 0) {
            [super cancelInteractiveTransition];
        } else if (self.pendingPercent > 0.0) {
            [super updateInteractiveTransition:self.pendingPercent];
        }
    });
}
- (void)updateInteractiveTransition:(CGFloat)percentComplete {
    if (!self.started) { self.pendingPercent = percentComplete; return; }
    [super updateInteractiveTransition:percentComplete];
}
- (void)finishInteractiveTransition {
    if (!self.started) { self.pendingEnd = 1; return; }
    [super finishInteractiveTransition];
}
- (void)cancelInteractiveTransition {
    if (!self.started) { self.pendingEnd = -1; return; }
    [super cancelInteractiveTransition];
}
@end

@implementation YTMULyricsPanelDismissAnimator

- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)context {
    return 0.38;
}

- (void)animateTransition:(id<UIViewControllerContextTransitioning>)context {
    UIView *container = context.containerView;
    UIViewController *fromController = [context viewControllerForKey:UITransitionContextFromViewControllerKey];
    UIViewController *toController = [context viewControllerForKey:UITransitionContextToViewControllerKey];
    UIView *fromView = [context viewForKey:UITransitionContextFromViewKey] ?: fromController.view;
    UIView *toView = [context viewForKey:UITransitionContextToViewKey];
    // A full-screen presentation took the presenter's view out of the
    // window; put it back underneath for the panel to slide off.
    BOOL insertedToView = NO;
    if (toView && toView.superview != container) {
        toView.frame = [context finalFrameForViewController:toController];
        [container insertSubview:toView atIndex:0];
        insertedToView = YES;
    }
    UIView *shade = [[UIView alloc] initWithFrame:container.bounds];
    shade.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.35];
    shade.userInteractionEnabled = NO;
    [container insertSubview:shade belowSubview:fromView];

    CGRect start = fromView.frame;
    CGRect end = CGRectOffset(start, 0.0, MAX(container.bounds.size.height, start.size.height));
    CGFloat startRadius = fromView.layer.cornerRadius;
    BOOL startMasks = fromView.layer.masksToBounds;
    fromView.layer.masksToBounds = YES;
    if (@available(iOS 13.0, *)) fromView.layer.cornerCurve = kCACornerCurveContinuous;
    [UIView animateWithDuration:[self transitionDuration:context]
                          delay:0.0
                        options:UIViewAnimationOptionCurveLinear
                     animations:^{
        fromView.frame = end;
        fromView.layer.cornerRadius = 28.0;
        shade.alpha = 0.0;
    } completion:^(BOOL finished) {
        BOOL cancelled = context.transitionWasCancelled;
        [shade removeFromSuperview];
        if (cancelled) {
            fromView.frame = start;
            fromView.layer.cornerRadius = startRadius;
            fromView.layer.masksToBounds = startMasks;
            if (insertedToView) [toView removeFromSuperview];
        }
        [context completeTransition:!cancelled];
    }];
}

@end

@interface YTMULyricsPanelViewController () <UIViewControllerTransitioningDelegate>
@property (readwrite, nonatomic) BOOL savedIdleTimerDisabled;
@property (assign, nonatomic) BOOL managesIdleTimer;
@property (strong, nonatomic) UIPercentDrivenInteractiveTransition *dismissInteraction;
@property (readwrite, nonatomic) BOOL interactivelyDismissing;
@end

@implementation YTMULyricsPanelViewController

- (instancetype)initWithNibName:(NSString *)nibNameOrNil bundle:(NSBundle *)nibBundleOrNil {
    self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil];
    // Read by UIKit when the panel is presented, so set before that.
    if (self) self.transitioningDelegate = self;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.035 green:0.095 blue:0.135 alpha:1.0];

    self.closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImage *closeImage = nil;
    if (@available(iOS 13.0, *)) closeImage = [UIImage systemImageNamed:@"xmark"];
    if (closeImage) {
        [self.closeButton setImage:closeImage forState:UIControlStateNormal];
    } else {
        [self.closeButton setTitle:YTMULyricsPageLocalized(@"CLOSE", @"Close") forState:UIControlStateNormal];
        self.closeButton.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    }
    self.closeButton.tintColor = [UIColor whiteColor];
    [self.closeButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.closeButton.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.12];
    self.closeButton.layer.cornerRadius = 17.0;
    self.closeButton.clipsToBounds = YES;
    self.closeButton.accessibilityLabel = YTMULyricsPageLocalized(@"CLOSE", @"Close");
    [self.closeButton addTarget:self action:@selector(ytmu_closeLyricsPanel:) forControlEvents:UIControlEventTouchUpInside];
    YTMULyricsEnablePointerEffect(self.closeButton);
    [self.view addSubview:self.closeButton];

    self.lyricsOverlayView = [[YTMULyricsTabOverlayView alloc] initWithFrame:CGRectZero];
    self.lyricsOverlayView.playerViewController = self.playerViewController;
    self.lyricsOverlayView.wideLayoutAllowed = YES;
    self.lyricsOverlayView.nowPlayingViewController = self.nowPlayingViewController;
    __weak YTMULyricsPanelViewController *weakSelf = self;
    self.lyricsOverlayView.closeHandler = ^{
        [weakSelf ytmu_closeLyricsPanel:nil];
    };
    self.lyricsOverlayView.grabberTapHandler = ^{
        [weakSelf ytmu_nudge];
    };
    [self.lyricsOverlayView.dismissPan addTarget:self action:@selector(ytmu_handleDismissPan:)];
    [self.view addSubview:self.lyricsOverlayView];
    [self.view bringSubviewToFront:self.closeButton];
    [self.lyricsOverlayView ytmu_renderTabOverlay];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(ytmu_settingsDidChange:)
                                                 name:YTMULyricsSettingsDidChangeNotification
                                               object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets safe = UIEdgeInsetsZero;
    if (@available(iOS 11.0, *)) safe = self.view.safeAreaInsets;
    CGFloat top = safe.top + 15.0;
    CGFloat closeWidth = 34.0;
    self.closeButton.frame = CGRectMake(self.view.bounds.size.width - safe.right - closeWidth - 14.0,
                                        top,
                                        closeWidth,
                                        34.0);
    self.lyricsOverlayView.frame = self.view.bounds;
    // The large layouts are dragged closed by their grabber; the X belongs
    // to the phone layout.
    [self.lyricsOverlayView layoutIfNeeded];
    self.closeButton.hidden = self.lyricsOverlayView.layoutMode != YTMULyricsPanelLayoutModeCompact;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (!self.nowPlayingViewController) {
        self.nowPlayingViewController = [self ytmu_findNowPlayingController];
    }
    self.lyricsOverlayView.nowPlayingViewController = self.nowPlayingViewController;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self becomeFirstResponder];
    if (!self.managesIdleTimer) {
        self.savedIdleTimerDisabled = UIApplication.sharedApplication.idleTimerDisabled;
        self.managesIdleTimer = YES;
    }
    [self ytmu_applyKeepScreenOn];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self ytmu_restoreIdleTimer];
}

// Out of the way where the panel reads like a full-screen picture (an iPad,
// a phone on its side); a phone held upright keeps it, as Apple Music does.
- (BOOL)prefersHomeIndicatorAutoHidden {
    YTMULyricsPanelLayoutMode mode = self.lyricsOverlayView.layoutMode;
    return YTMULyricsPanelLayoutModeIsLarge(mode) || mode == YTMULyricsPanelLayoutModePhoneWide;
}

- (void)ytmu_closeLyricsPanel:(id)sender {
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - Drag to close

- (id<UIViewControllerAnimatedTransitioning>)animationControllerForDismissedController:(UIViewController *)dismissed {
    // Only the drag gets the custom slide; a button / Escape close keeps
    // UIKit's default.
    return self.dismissInteraction ? [[YTMULyricsPanelDismissAnimator alloc] init] : nil;
}

- (id<UIViewControllerInteractiveTransitioning>)interactionControllerForDismissal:(id<UIViewControllerAnimatedTransitioning>)animator {
    return self.dismissInteraction;
}

- (void)ytmu_beginInteractiveDismiss {
    if (self.dismissInteraction || !self.presentingViewController || self.isBeingDismissed) return;
    if (self.lyricsOverlayView.sheetContentView) [self.lyricsOverlayView ytmu_dismissSheet];
    UIPercentDrivenInteractiveTransition *interaction = [[YTMULyricsPanelDismissInteraction alloc] init];
    interaction.completionCurve = UIViewAnimationCurveEaseOut;
    self.dismissInteraction = interaction;
    self.interactivelyDismissing = YES;
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)ytmu_updateInteractiveDismiss:(CGFloat)progress {
    if (!self.dismissInteraction) return;
    [self.dismissInteraction updateInteractiveTransition:MIN(1.0, MAX(0.0, progress))];
}

- (void)ytmu_endInteractiveDismissClosing:(BOOL)close {
    UIPercentDrivenInteractiveTransition *interaction = self.dismissInteraction;
    if (!interaction) return;
    self.dismissInteraction = nil;
    self.interactivelyDismissing = NO;
    if (close) {
        interaction.completionSpeed = 1.0;
        [interaction finishInteractiveTransition];
    } else {
        interaction.completionSpeed = 1.4;   // spring back a little quicker than it closes
        [interaction cancelInteractiveTransition];
    }
}

- (void)ytmu_handleDismissPan:(UIPanGestureRecognizer *)pan {
    // Measured in the window: the panel itself moves under the finger.
    UIView *reference = self.view.window ?: self.view;
    CGFloat height = MAX(1.0, self.view.bounds.size.height);
    CGFloat progress = [pan translationInView:reference].y / height;
    switch (pan.state) {
        case UIGestureRecognizerStateBegan:
            [self ytmu_beginInteractiveDismiss];
            break;
        case UIGestureRecognizerStateChanged:
            [self ytmu_updateInteractiveDismiss:progress];
            break;
        case UIGestureRecognizerStateEnded: {
            CGFloat velocity = [pan velocityInView:reference].y;
            BOOL close = (progress > 0.3 && velocity > -150.0) || velocity > 1000.0;
            [self ytmu_endInteractiveDismissClosing:close];
            break;
        }
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            [self ytmu_endInteractiveDismissClosing:NO];
            break;
        default:
            break;
    }
}

// A tap on the grabber: a small dip and back, the hint that it is pulled,
// not pressed.
- (void)ytmu_nudge {
    if (self.dismissInteraction || !self.view.window) return;
    UIView *view = self.view;
    [UIView animateWithDuration:0.14 delay:0.0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^{
        view.transform = CGAffineTransformMakeTranslation(0.0, 18.0);
    } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.45 delay:0.0 usingSpringWithDamping:0.55 initialSpringVelocity:0.0
                            options:UIViewAnimationOptionAllowUserInteraction animations:^{
            view.transform = CGAffineTransformIdentity;
        } completion:nil];
    }];
}

#pragma mark - Keep screen on

- (void)ytmu_applyKeepScreenOn {
    if (!self.managesIdleTimer) return;
    BOOL keepOn = YTMULyricsPageBoolDefault(YTMULyricsKeepScreenOnKey, NO);
    UIApplication.sharedApplication.idleTimerDisabled = keepOn ? YES : self.savedIdleTimerDisabled;
}

- (void)ytmu_restoreIdleTimer {
    if (!self.managesIdleTimer) return;
    UIApplication.sharedApplication.idleTimerDisabled = self.savedIdleTimerDisabled;
    self.managesIdleTimer = NO;
}

- (void)ytmu_settingsDidChange:(NSNotification *)notification {
    if ([notification.userInfo[YTMULyricsSettingChangedKey] isEqualToString:YTMULyricsKeepScreenOnKey]) {
        [self ytmu_applyKeepScreenOn];
    }
}

#pragma mark - Finding the app's now-playing controller

- (UIViewController *)ytmu_findNowPlayingController {
    Class nowPlayingClass = NSClassFromString(@"YTMNowPlayingViewController");
    if (!nowPlayingClass) return nil;
    UIViewController *root = self.presentingViewController;
    while (root.parentViewController) root = root.parentViewController;
    if (!root) root = self.view.window.rootViewController;
    // Breadth-first over child and presented controllers; bounded so a
    // deep or cyclic hierarchy cannot stall the presentation.
    NSMutableArray<UIViewController *> *queue = root ? [NSMutableArray arrayWithObject:root] : [NSMutableArray array];
    NSUInteger visited = 0;
    while (queue.count && visited < 400) {
        UIViewController *controller = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if (controller == self) continue;
        if ([controller isKindOfClass:nowPlayingClass]) return controller;
        [queue addObjectsFromArray:controller.childViewControllers];
        if (controller.presentedViewController && controller.presentedViewController != self) {
            [queue addObject:controller.presentedViewController];
        }
    }
    return nil;
}

#pragma mark - Hardware keyboard

- (BOOL)canBecomeFirstResponder {
    return YES;
}

- (UIKeyCommand *)ytmu_command:(NSString *)input flags:(UIKeyModifierFlags)flags action:(SEL)action title:(NSString *)title {
    UIKeyCommand *command = [UIKeyCommand keyCommandWithInput:input modifierFlags:flags action:action];
    if (@available(iOS 13.0, *)) command.title = title;
    command.discoverabilityTitle = title;
    if (@available(iOS 15.0, *)) command.wantsPriorityOverSystemBehavior = YES;
    return command;
}

- (NSArray<UIKeyCommand *> *)keyCommands {
    // While a sheet is open the only shortcut is Escape, which closes it.
    if (self.lyricsOverlayView.sheetContentView) {
        return @[[self ytmu_command:UIKeyInputEscape flags:0 action:@selector(ytmu_keyClose:) title:YTMULyricsPageLocalized(@"LYRICS_KEY_CLOSE", @"Close lyrics")]];
    }
    NSMutableArray<UIKeyCommand *> *commands = [NSMutableArray array];
    [commands addObject:[self ytmu_command:@" " flags:0 action:@selector(ytmu_keyPlayPause:) title:YTMULyricsPageLocalized(@"LYRICS_KEY_PLAY_PAUSE", @"Play / Pause")]];
    [commands addObject:[self ytmu_command:UIKeyInputLeftArrow flags:0 action:@selector(ytmu_keySeekBack:) title:YTMULyricsPageLocalized(@"LYRICS_KEY_SEEK_BACK", @"Back 5 seconds")]];
    [commands addObject:[self ytmu_command:UIKeyInputRightArrow flags:0 action:@selector(ytmu_keySeekForward:) title:YTMULyricsPageLocalized(@"LYRICS_KEY_SEEK_FORWARD", @"Forward 5 seconds")]];
    [commands addObject:[self ytmu_command:UIKeyInputLeftArrow flags:UIKeyModifierCommand action:@selector(ytmu_keyPrevious:) title:YTMULyricsPageLocalized(@"LYRICS_KEY_PREVIOUS", @"Previous track")]];
    [commands addObject:[self ytmu_command:UIKeyInputRightArrow flags:UIKeyModifierCommand action:@selector(ytmu_keyNext:) title:YTMULyricsPageLocalized(@"LYRICS_KEY_NEXT", @"Next track")]];
    [commands addObject:[self ytmu_command:@"=" flags:UIKeyModifierCommand action:@selector(ytmu_keyLarger:) title:YTMULyricsPageLocalized(@"LYRICS_KEY_LARGER", @"Larger lyrics")]];
    [commands addObject:[self ytmu_command:@"-" flags:UIKeyModifierCommand action:@selector(ytmu_keySmaller:) title:YTMULyricsPageLocalized(@"LYRICS_KEY_SMALLER", @"Smaller lyrics")]];
    YTMULyricsPanelLayoutMode mode = self.lyricsOverlayView.layoutMode;
    if (mode != YTMULyricsPanelLayoutModeCompact) {
        if (mode != YTMULyricsPanelLayoutModePhone) {
            [commands addObject:[self ytmu_command:@"i" flags:UIKeyModifierCommand action:@selector(ytmu_keyImmersive:) title:YTMULyricsPageLocalized(@"LYRICS_IMMERSIVE", @"Lyrics only")]];
        }
        if (!self.lyricsOverlayView.queueButton.hidden) {
            [commands addObject:[self ytmu_command:@"u" flags:UIKeyModifierCommand action:@selector(ytmu_keyQueue:) title:YTMULyricsPageLocalized(@"LYRICS_UP_NEXT", @"Up next")]];
        }
    }
    [commands addObject:[self ytmu_command:UIKeyInputEscape flags:0 action:@selector(ytmu_keyClose:) title:YTMULyricsPageLocalized(@"LYRICS_KEY_CLOSE", @"Close lyrics")]];
    return commands;
}

- (void)ytmu_keyPlayPause:(UIKeyCommand *)command { [self.lyricsOverlayView ytmu_togglePlayPause]; }
- (void)ytmu_keySeekBack:(UIKeyCommand *)command { [self.lyricsOverlayView ytmu_seekBySeconds:-5.0]; }
- (void)ytmu_keySeekForward:(UIKeyCommand *)command { [self.lyricsOverlayView ytmu_seekBySeconds:5.0]; }
- (void)ytmu_keyPrevious:(UIKeyCommand *)command { [self.lyricsOverlayView ytmu_skipToPrevious]; }
- (void)ytmu_keyNext:(UIKeyCommand *)command { [self.lyricsOverlayView ytmu_skipToNext]; }
- (void)ytmu_keyLarger:(UIKeyCommand *)command { [self.lyricsOverlayView ytmu_adjustFontSizeBy:2.0]; }
- (void)ytmu_keySmaller:(UIKeyCommand *)command { [self.lyricsOverlayView ytmu_adjustFontSizeBy:-2.0]; }
- (void)ytmu_keyImmersive:(UIKeyCommand *)command { [self.lyricsOverlayView ytmu_toggleImmersive]; }
- (void)ytmu_keyQueue:(UIKeyCommand *)command { [self.lyricsOverlayView ytmu_toggleQueue]; }

- (void)ytmu_keyClose:(UIKeyCommand *)command {
    if (self.lyricsOverlayView.sheetContentView) {
        [self.lyricsOverlayView ytmu_dismissSheet];
        return;
    }
    [self ytmu_closeLyricsPanel:command];
}

@end
