// SCOverlay — see SCOverlay.h.
//
// Everything is in a window of its own above the game's. That window lets every touch
// through that is not on the button or the menu, is not the key window (so the keyboard,
// the focus and what a game finds as "the" window stay the game's) except while something
// is typed into the menu, and repeats what the game's own view controller says about the
// orientation, the status bar, the home indicator and the screen edges.
//
// The settings are edited on the same model as in the test app: what the dylib was made
// with and SCTweak.conf are the base, and what differs from it is this app's own
// (SCConfigSetInGame).

#import "SCOverlay.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <stdatomic.h>

#import "SCConfig.h"
#import "SCCore.h"
#import "SCEditor.h"
#import "SCHaptics.h"
#import "SCLanguage.h"
#import "SCLayoutTitles.h"
#import "SCLog.h"

typedef NS_ENUM(int, SCOverlayMode) {
    SCOverlayOff,
    SCOverlayQAM,           // only a control of the controller opens the menu
    SCOverlayButton,        // the button on the screen as well
};

static const CGFloat kButtonSize = 44, kEdgeGap = 6, kPanelWidth = 400, kPanelGap = 8;
// How long the button stays after the controller is gone. A controller that drops out for
// a moment should not take the button away under the player's finger.
static const double kStaysAfterLinkSeconds = 30;
static const double kIdleSeconds = 4;
static const double kPillSeconds = 3.5;
static const double kSetNoticeSeconds = 0.4;        // at least so long between two about the action set
// The battery level comes a moment after the link; a greeting without it is of little use.
static const double kGreetingWaitSeconds = 3;
static const int kLowPercent = 15, kVeryLowPercent = 5;

// For the status line, which is asked for from other threads.
static _Atomic int gMode = SCOverlayOff;
static _Atomic BOOL gShown, gOpen;
static _Atomic int gOpened, gChanges;
static _Atomic int gSetNow;             // the action set to tell of
static _Atomic BOOL gSetWaits;          // that is going to happen

#pragma mark - The window

@interface SCTweakOverlayWindow : UIWindow
@property (nonatomic) BOOL typing;
@end

@implementation SCTweakOverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self || hit == self.rootViewController.view ? nil : hit;
}
- (BOOL)canBecomeKeyWindow { return _typing; }
// UIKit's own hooks for windows that are not part of the app's content. Where they do not
// exist these are methods nobody calls.
- (BOOL)_canAffectStatusBarAppearance { return self.isKeyWindow; }
- (BOOL)isInternalWindow { return YES; }
@end

static UIWindow *gameWindow(UIWindowScene *scene) {
    UIWindow *best = nil;
    for (UIWindow *window in scene.windows) {
        if ([window isKindOfClass:[SCTweakOverlayWindow class]] || window.hidden) continue;
        if (window.isKeyWindow) return window;
        if (!best && window.windowLevel == UIWindowLevelNormal) best = window;
    }
    return best;
}

// Answers like the game's front view controller.
@interface SCTweakOverlayRoot : UIViewController
@property (nonatomic, copy) void (^laidOut)(void);
- (void)followGame;
@end

@implementation SCTweakOverlayRoot {
    NSArray *_followed;
}

- (UIViewController *)game {
    UIViewController *controller = gameWindow(self.view.window.windowScene).rootViewController;
    while (controller.presentedViewController && !controller.presentedViewController.isBeingDismissed) controller = controller.presentedViewController;
    return controller;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController *game = [self game];
    return game ? game.supportedInterfaceOrientations : UIInterfaceOrientationMaskAll;
}

// What iOS 15 asks as well.
- (BOOL)shouldAutorotate {
    UIViewController *game = [self game];
    return game ? game.shouldAutorotate : YES;
}

// The controller that `game` leaves a decision to, asked down the line.
static UIViewController *decider(UIViewController *game, SEL child) {
    // One that names itself, or two that name each other, must not hold up the game.
    for (int depth = 0; depth < 20; depth++) {
        UIViewController *next = ((UIViewController *(*)(id, SEL))objc_msgSend)(game, child);
        if (!next || next == game) break;
        game = next;
    }
    return game;
}

- (BOOL)prefersStatusBarHidden { return decider([self game], @selector(childViewControllerForStatusBarHidden)).prefersStatusBarHidden; }

- (UIStatusBarStyle)preferredStatusBarStyle { return decider([self game], @selector(childViewControllerForStatusBarStyle)).preferredStatusBarStyle; }

- (BOOL)prefersHomeIndicatorAutoHidden {
    return decider([self game], @selector(childViewControllerForHomeIndicatorAutoHidden)).prefersHomeIndicatorAutoHidden;
}

- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return decider([self game], @selector(childViewControllerForScreenEdgesDeferringSystemGestures)).preferredScreenEdgesDeferringSystemGestures;
}

- (BOOL)prefersPointerLocked { return decider([self game], @selector(childViewControllerForPointerLock)).prefersPointerLocked; }

// The game changes its mind without telling this window.
- (void)followGame {
    NSArray *now = @[@(self.supportedInterfaceOrientations), @(self.prefersStatusBarHidden), @(self.preferredStatusBarStyle),
                     @(self.prefersHomeIndicatorAutoHidden), @(self.preferredScreenEdgesDeferringSystemGestures), @(self.prefersPointerLocked)];
    if ([now isEqualToArray:_followed]) return;
    BOOL turned = _followed && ![now[0] isEqual:_followed[0]];
    _followed = now;
    [self setNeedsStatusBarAppearanceUpdate];
    [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    [self setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
    [self setNeedsUpdateOfPrefersPointerLocked];
    if (turned) {
        if (@available(iOS 16.0, *)) [self setNeedsUpdateOfSupportedInterfaceOrientations];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (_laidOut) _laidOut();
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    if (_laidOut) _laidOut();
}

@end

#pragma mark - The battery, in words and as a ring

static NSString *batteryText(const SCCoreBattery *battery) {
    switch (battery->state) {
        // The controller is known to say 100 all the time while it is charging.
        case SCCoreBatteryCharging: return SCText(@"充电中", @"Charging");
        case SCCoreBatteryFull:     return SCText(@"已充满", @"Full");
        default:                    return [NSString stringWithFormat:@"%d%%", battery->percent];
    }
}

static UIColor *batteryColor(const SCCoreBattery *battery) {
    if (battery->state == SCCoreBatteryCharging || battery->state == SCCoreBatteryFull) return [UIColor systemGreenColor];
    return battery->percent <= kLowPercent ? [UIColor systemRedColor] : [UIColor whiteColor];
}

static NSString *batterySymbol(const SCCoreBattery *battery) {
    if (battery->state == SCCoreBatteryCharging) return @"battery.100.bolt";
    if (battery->state == SCCoreBatteryFull || battery->percent > 85) return @"battery.100";
    if (@available(iOS 16.0, *)) {
        if (battery->percent > 60) return @"battery.75";
        if (battery->percent > 35) return @"battery.50";
    }
    return battery->percent > 60 ? @"battery.100" : battery->percent > kLowPercent ? @"battery.25" : @"battery.0";
}

@interface SCTweakOverlayButton : UIButton
- (void)showBattery:(const SCCoreBattery *)battery ready:(BOOL)ready;
@end

@implementation SCTweakOverlayButton {
    CAShapeLayer *_track, *_ring;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    CGFloat size = frame.size.width;
    self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.78];
    self.layer.cornerRadius = size / 2;
    self.tintColor = [UIColor whiteColor];
    [self setImage:[UIImage systemImageNamed:@"gamecontroller.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17]]
          forState:UIControlStateNormal];
    UIBezierPath *circle = [UIBezierPath bezierPathWithArcCenter:CGPointMake(size / 2, size / 2) radius:size / 2 - 2.5
                                                      startAngle:(CGFloat)-M_PI_2 endAngle:(CGFloat)(1.5 * M_PI) clockwise:YES];
    _track = [CAShapeLayer layer];
    _ring = [CAShapeLayer layer];
    for (CAShapeLayer *layer in @[_track, _ring]) {
        layer.path = circle.CGPath;
        layer.fillColor = nil;
        layer.lineWidth = 2.5;
        layer.lineCap = kCALineCapRound;
        [self.layer addSublayer:layer];
    }
    _track.strokeColor = [UIColor colorWithWhite:1 alpha:0.2].CGColor;
    self.accessibilityIdentifier = @"sctweak.button";
    return self;
}

- (void)showBattery:(const SCCoreBattery *)battery ready:(BOOL)ready {
    self.imageView.alpha = ready ? 1 : 0.4;
    _ring.hidden = !battery;
    self.accessibilityLabel = SCText(@"手柄菜单", @"Controller menu");
    self.accessibilityValue = !ready ? SCText(@"手柄未连接", @"Not connected")
                            : battery ? [NSString stringWithFormat:SCText(@"电量 %@", @"Battery %@"), batteryText(battery)] : nil;
    if (!battery) return;
    BOOL plugged = battery->state == SCCoreBatteryCharging || battery->state == SCCoreBatteryFull;
    _ring.strokeEnd = plugged ? 1 : battery->percent / 100.0;
    _ring.strokeColor = batteryColor(battery).CGColor;
}

@end

// The first line of the menu.
@interface SCTweakOverlayStatusView : UIView
- (void)showBattery:(const SCCoreBattery *)battery ready:(BOOL)ready;
@end

@implementation SCTweakOverlayStatusView {
    UILabel *_name, *_battery;
    UIImageView *_symbol;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _name = [UILabel new];
    _name.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _battery = [UILabel new];
    _battery.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _symbol = [UIImageView new];
    _symbol.contentMode = UIViewContentModeCenter;
    UIView *space = [UIView new];
    UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:@[_name, space, _battery, _symbol]];
    line.spacing = 8;
    line.alignment = UIStackViewAlignmentCenter;
    line.frame = self.bounds;
    line.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self addSubview:line];
    self.isAccessibilityElement = YES;
    self.accessibilityIdentifier = @"sctweak.battery";
    return self;
}

- (void)showBattery:(const SCCoreBattery *)battery ready:(BOOL)ready {
    _name.text = ready ? SCText(@"手柄已连接", @"Controller Connected") : SCText(@"手柄未连接", @"Controller Not Connected");
    _name.textColor = ready ? [UIColor labelColor] : [UIColor secondaryLabelColor];
    _battery.text = battery ? batteryText(battery) : ready ? SCText(@"电量未知", @"Battery Unknown") : nil;
    _battery.textColor = battery ? batteryColor(battery) : [UIColor secondaryLabelColor];
    _symbol.image = battery ? [UIImage systemImageNamed:batterySymbol(battery)] : nil;
    _symbol.tintColor = _battery.textColor;
    _symbol.hidden = battery == NULL;
    self.accessibilityLabel = battery ? [NSString stringWithFormat:SCText(@"%@，电量 %@", @"%@, Battery %@"), _name.text, _battery.text]
                            : _battery.text ? [NSString stringWithFormat:SCText(@"%@，%@", @"%@, %@"), _name.text, _battery.text] : _name.text;
}

@end

#pragma mark - The menu

@interface SCTweakOverlay : NSObject <SCEditorHost, UINavigationControllerDelegate>
@end

@implementation SCTweakOverlay {
    SCOverlayMode _mode;

    SCTweakOverlayWindow *_window;
    SCTweakOverlayRoot *_root;
    SCTweakOverlayButton *_button;
    UIView *_panel;
    UINavigationController *_pages;
    SCTweakOverlayStatusView *_status;
    UIView *_pill;
    __weak UIWindow *_keyBefore;

    // Where the button is: an edge, and how far down it (0..1).
    BOOL _right, _moved;
    double _height;
    BOOL _dragging;

    SCEditor *_editor;
    SCTweakSettings *_base, *_own;
    NSArray<NSString *> *_kept;     // lines of this app's file that the editor does not know
    BOOL _applyWaits;
    NSString *_problem;             // why the settings could not be saved

    dispatch_source_t _timer;
    BOOL _wasReady, _everReady, _greeted, _saidLow, _saidVeryLow;
    double _readyAt, _lastReady, _pillUntil, _setTold;
}

#pragma mark Start

- (void)start {
    [self readMode];
    [self readPosition];
    [self readKept];
    SCLog(@"overlay: %@", _mode == SCOverlayOff ? @"the floating menu is switched off (overlay = off)"
          : _mode == SCOverlayQAM ? @"the floating menu opens with the \"…\" button only (overlay = qam)"
          : @"the floating menu has a button on the screen while the controller is connected, and opens with \"…\" too");
    // The option can be changed in SCTweak.conf only while the game is not running: without
    // the menu there is nothing left to do.
    if (_mode == SCOverlayOff) return;

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(leaving) name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(leaving) name:UIApplicationWillTerminateNotification object:nil];
    [center addObserver:self selector:@selector(sceneGone:) name:UISceneDidDisconnectNotification object:nil];

    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, 0), NSEC_PER_SEC, NSEC_PER_SEC / 5);
    __weak SCTweakOverlay *weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{ [weakSelf look]; });
    dispatch_resume(_timer);
}

- (void)readMode {
    NSString *language = SCConfigString(@"language", @"auto").lowercaseString;
    if (![@[@"auto", @"zh", @"en"] containsObject:language]) SCLogOnce(@"overlay.language", @"overlay: WARNING: language = '%@' is not one of auto, zh, en; using the system's", language);
    SCLanguageChoose(language);
    NSString *mode = SCConfigString(@"overlay", @"button").lowercaseString;
    if ([mode isEqualToString:@"off"]) _mode = SCOverlayOff;
    else if ([mode isEqualToString:@"qam"]) {
        // With an action set in which nothing on the controller opens the menu, there has to be the button.
        [self readSettings];
        const SCProfile *profile = _own.profile;
        int without = -1;
        for (int set = profile->setCount - 1; set >= 0; set--) if (!SCActionSetAlwaysPresses(profile->sets[set], SCTargetOverlay)) without = set;
        _mode = without < 0 ? SCOverlayQAM : SCOverlayButton;
        if (without >= 0) SCLogOnce(@"overlay.unreachable", @"overlay: in action set %d, or with one of its layers on, nothing on the controller opens the menu, so its button is shown in spite of overlay = qam", without + 1);
    } else {
        if (![mode isEqualToString:@"button"]) SCLogOnce(@"overlay.mode", @"overlay: WARNING: overlay = '%@' is not one of button, qam, off; using button", mode);
        _mode = SCOverlayButton;
    }
    atomic_store(&gMode, _mode);
}

// "left 0.30". Written by this module only.
- (void)readPosition {
    _right = NO;
    _height = 0.3;
    NSArray<NSString *> *parts = [SCConfigString(@"overlayPosition", @"") componentsSeparatedByString:@" "];
    if (parts.count != 2) return;
    double height = parts[1].doubleValue;
    if (!(height >= 0 && height <= 1)) return;
    _right = [parts[0] isEqualToString:@"right"];
    _height = height;
    _moved = YES;
}

#pragma mark Once a second

- (void)look {
    double now = SCUptime();
    BOOL ready = SCCoreLinkIsReady();
    SCCoreBattery battery;
    BOOL hasBattery = ready && SCCoreCopyBattery(&battery);
    if (ready && !_wasReady) {
        _readyAt = now;
        _greeted = NO;
    }
    if (!ready && _wasReady) [self say:SCText(@"手柄已断开", @"Controller disconnected") symbol:@"gamecontroller" tint:nil];
    if (ready) _lastReady = now;
    _wasReady = ready;
    _everReady = _everReady || ready;

    [self showWhatIsNeeded];
    if (!_window) return;
    [self showState];
    [_root followGame];

    if (ready && !_greeted && (hasBattery || now - _readyAt > kGreetingWaitSeconds)) {
        _greeted = YES;
        NSString *connected = SCText(@"手柄已连接", @"Controller connected");
        [self say:hasBattery ? [NSString stringWithFormat:@"%@  %@", connected, batteryText(&battery)] : connected
           symbol:hasBattery ? batterySymbol(&battery) : @"gamecontroller.fill" tint:hasBattery ? batteryColor(&battery) : nil];
        if (hasBattery) [self noteLow:&battery silently:battery.percent > kVeryLowPercent];
    } else if (hasBattery) {
        [self noteLow:&battery silently:NO];
    }
}

// On the button and in the menu; asked for as well when the language is another one.
- (void)showState {
    BOOL ready = SCCoreLinkIsReady();
    SCCoreBattery battery;
    BOOL hasBattery = ready && SCCoreCopyBattery(&battery);
    [_button showBattery:hasBattery ? &battery : NULL ready:ready];
    [_status showBattery:hasBattery ? &battery : NULL ready:ready];
}

- (void)noteLow:(const SCCoreBattery *)battery silently:(BOOL)silently {
    if (battery->state == SCCoreBatteryCharging || battery->state == SCCoreBatteryFull || battery->percent > kLowPercent + 5) {
        _saidLow = _saidVeryLow = NO;
        return;
    }
    BOOL veryLow = battery->percent <= kVeryLowPercent, low = battery->percent <= kLowPercent;
    if (!low || _saidVeryLow || (_saidLow && !veryLow)) return;
    _saidLow = YES;
    _saidVeryLow = veryLow;
    if (silently) return;
    [self say:[NSString stringWithFormat:veryLow ? SCText(@"手柄快没电了  %d%%", @"Controller battery almost empty  %d%%")
                                                 : SCText(@"手柄电量低  %d%%", @"Controller battery low  %d%%"), battery->percent]
       symbol:batterySymbol(battery) tint:batteryColor(battery)];
}

#pragma mark The window

static UIWindowScene *frontScene(void) {
    UIWindowScene *best = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]] || ![scene.session.role isEqualToString:UIWindowSceneSessionRoleApplication]) continue;
        if (scene.activationState == UISceneActivationStateForegroundActive) return (UIWindowScene *)scene;
        if (scene.activationState == UISceneActivationStateForegroundInactive && !best) best = (UIWindowScene *)scene;
    }
    return best;
}

- (BOOL)wantsButton { return _mode == SCOverlayButton && _everReady && (_wasReady || SCUptime() - _lastReady < kStaysAfterLinkSeconds); }

- (void)showWhatIsNeeded {
    BOOL open = _panel != nil;
    BOOL wanted = open || _pillUntil > SCUptime() || [self wantsButton];
    if (!wanted) {
        // Hidden, it costs the game nothing.
        _window.hidden = YES;
        atomic_store(&gShown, NO);
        return;
    }
    UIWindowScene *scene = frontScene();
    if (!scene) {
        if (!_window) SCLogOnce(@"overlay.scene", @"overlay: the app has no window scene in the foreground yet; the menu waits for one");
        return;
    }
    if (_window.windowScene != scene) [self makeWindowOn:scene];
    if (_window.hidden) _window.hidden = NO;
    BOOL button = [self wantsButton] && !open;
    if (_button.hidden == button) {
        _button.hidden = !button;
        if (button) [self wake];
    }
    atomic_store(&gShown, button);
}

- (void)makeWindowOn:(UIWindowScene *)scene {
    [self closePanel];
    _window.hidden = YES;
    _window = [[SCTweakOverlayWindow alloc] initWithWindowScene:scene];
    _window.windowLevel = UIWindowLevelStatusBar + 1;
    _window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _window.backgroundColor = nil;
    _window.tintColor = [UIColor systemBlueColor];
    _root = [SCTweakOverlayRoot new];
    _root.view.backgroundColor = nil;
    __weak SCTweakOverlay *weakSelf = self;
    _root.laidOut = ^{ [weakSelf layOut]; };
    _button = [[SCTweakOverlayButton alloc] initWithFrame:CGRectMake(0, 0, kButtonSize, kButtonSize)];
    _button.hidden = YES;
    [_button addTarget:self action:@selector(toggle) forControlEvents:UIControlEventTouchUpInside];
    [_button addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragged:)]];
    [_root.view addSubview:_button];
    _pill = nil;
    _window.rootViewController = _root;
    _window.hidden = NO;            // shown without becoming the key window
    CGSize size = _window.bounds.size;
    SCLog(@"overlay: window made, %.0f x %.0f points; the game's window is %@", size.width, size.height,
          NSStringFromClass([gameWindow(scene) class]) ?: @"(none found)");
}

- (void)sceneGone:(NSNotification *)note {
    if (note.object != _window.windowScene) return;
    [self closePanel];
    _window.hidden = YES;
    _window = nil;
    _root = nil;
    _button = nil;
    _pill = nil;
}

- (UIEdgeInsets)margins {
    UIEdgeInsets safe = _root.view.safeAreaInsets;
    return UIEdgeInsetsMake(MAX(safe.top, kEdgeGap), MAX(safe.left, kEdgeGap), MAX(safe.bottom, kEdgeGap), MAX(safe.right, kEdgeGap));
}

- (void)layOut {
    CGRect all = _root.view.bounds;
    UIEdgeInsets margins = [self margins];
    if (!_dragging) {
        CGFloat x = _right ? all.size.width - margins.right - kButtonSize / 2 : margins.left + kButtonSize / 2;
        CGFloat top = margins.top + kButtonSize / 2, bottom = all.size.height - margins.bottom - kButtonSize / 2;
        _button.center = CGPointMake(x, top + (CGFloat)_height * MAX(bottom - top, 0));
    }
    if (_panel) {
        UIEdgeInsets safe = _root.view.safeAreaInsets;
        CGFloat top = MAX(safe.top, kPanelGap), bottom = MAX(safe.bottom, kPanelGap);
        CGFloat width = MIN(kPanelWidth, all.size.width - safe.left - safe.right - 2 * kPanelGap);
        CGFloat x = _right ? all.size.width - safe.right - kPanelGap - width : safe.left + kPanelGap;
        // Not `frame`: the panel may be on its way in.
        _panel.bounds = CGRectMake(0, 0, width, all.size.height - top - bottom);
        _panel.center = CGPointMake(x + width / 2, top + (all.size.height - top - bottom) / 2);
    }
    if (_pill) _pill.center = CGPointMake(all.size.width / 2, MAX(margins.top, 12) + _pill.bounds.size.height / 2);
}

#pragma mark The button

// Fully visible while it matters, then faint.
- (void)wake {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(rest) object:nil];
    [UIView animateWithDuration:0.15 delay:0 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ self->_button.alpha = 1; } completion:nil];
    [self performSelector:@selector(rest) withObject:nil afterDelay:kIdleSeconds];
}

- (void)rest {
    [UIView animateWithDuration:0.6 delay:0 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ self->_button.alpha = 0.4; } completion:nil];
}

- (void)dragged:(UIPanGestureRecognizer *)pan {
    CGPoint by = [pan translationInView:_root.view];
    [pan setTranslation:CGPointZero inView:_root.view];
    CGRect all = _root.view.bounds;
    UIEdgeInsets margins = [self margins];
    CGFloat half = kButtonSize / 2;
    CGPoint to = CGPointMake(MIN(MAX(_button.center.x + by.x, margins.left + half), all.size.width - margins.right - half),
                             MIN(MAX(_button.center.y + by.y, margins.top + half), all.size.height - margins.bottom - half));
    _dragging = pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged;
    [self wake];
    _button.center = to;
    if (_dragging) return;
    // Let go: to the nearer edge, where it is out of the way.
    CGFloat top = margins.top + half, bottom = all.size.height - margins.bottom - half;
    _right = to.x > all.size.width / 2;
    _height = bottom > top ? (to.y - top) / (bottom - top) : 0;
    _moved = YES;
    [UIView animateWithDuration:0.25 delay:0 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionCurveEaseOut
                     animations:^{ [self layOut]; } completion:nil];
    [self store];
}

#pragma mark The panel

- (void)toggle {
    if (_panel) [self close];
    else [self open];
}

- (void)open {
    if (_mode == SCOverlayOff || _panel) return;
    UIWindowScene *scene = frontScene();
    if (!scene) {
        SCLog(@"overlay: the menu was asked for, but the app has no window scene in the foreground");
        return;
    }
    if (_window.windowScene != scene) [self makeWindowOn:scene];
    if (!_editor) {
        [self readSettings];
        _editor = [[SCEditor alloc] initWithSettings:_own inGame:YES host:self];
        _status = [SCTweakOverlayStatusView new];
        _pages = [[UINavigationController alloc] initWithRootViewController:[_editor homePage]];
        _pages.delegate = self;
        // Said outright, so that an app that styles its own bars does not style this one.
        UINavigationBarAppearance *bar = [UINavigationBarAppearance new];
        [bar configureWithDefaultBackground];
        bar.titleTextAttributes = @{ NSForegroundColorAttributeName: [UIColor labelColor], NSFontAttributeName: [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold] };
        _pages.navigationBar.standardAppearance = _pages.navigationBar.scrollEdgeAppearance = _pages.navigationBar.compactAppearance = bar;
        _pages.navigationBar.tintColor = [UIColor systemBlueColor];
    }
    // Who opens the menu means the buttons as they are right now, or wants to go on where they left off.
    if (_pages.viewControllers.count == 1) [_editor choose:(SCPlace){ SCCoreCurrentSet(NULL), -1 }];

    _panel = [UIView new];
    _panel.accessibilityIdentifier = @"sctweak.panel";
    _panel.layer.shadowColor = [UIColor blackColor].CGColor;
    _panel.layer.shadowOpacity = 0.5f;
    _panel.layer.shadowRadius = 18;
    [_root addChildViewController:_pages];
    UIView *content = _pages.view;
    content.frame = _panel.bounds;
    content.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    content.layer.cornerRadius = 14;
    content.layer.cornerCurve = kCACornerCurveContinuous;
    content.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.12].CGColor;
    content.layer.borderWidth = 1;
    content.clipsToBounds = YES;
    [_panel addSubview:content];
    [_root.view addSubview:_panel];
    [_pages didMoveToParentViewController:_root];
    [self layOut];
    [self look];

    _panel.alpha = 0;
    _panel.transform = CGAffineTransformMakeTranslation(_right ? 40 : -40, 0);
    UIView *panel = _panel;
    [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^{
        panel.alpha = 1;
        panel.transform = CGAffineTransformIdentity;
    } completion:nil];
    atomic_store(&gOpen, YES);
    SCLog(@"overlay: menu opened (%d)", atomic_fetch_add(&gOpened, 1) + 1);
}

- (void)closePanel {
    if (!_panel) return;
    [_root dismissViewControllerAnimated:NO completion:nil];        // a dialog of the menu
    [self editorDidType];
    [_pages willMoveToParentViewController:nil];
    [_pages.view removeFromSuperview];
    [_pages removeFromParentViewController];
    [_panel removeFromSuperview];
    _panel = nil;
    atomic_store(&gOpen, NO);
    [self apply];
    SCLog(@"overlay: menu closed; %d changes so far", atomic_load(&gChanges));
    SCCoreLogSettings();
    SCConfigFlushInGame();
}

- (void)close {
    // What fades out is a picture of the panel; the panel itself is out of the way at once.
    UIView *picture = [_panel snapshotViewAfterScreenUpdates:NO];
    picture.frame = _panel.frame;
    picture.userInteractionEnabled = NO;
    BOOL right = _right;
    [self closePanel];
    if (picture) {
        [_root.view addSubview:picture];
        [UIView animateWithDuration:0.18 animations:^{
            picture.alpha = 0;
            picture.transform = CGAffineTransformMakeTranslation(right ? 40 : -40, 0);
        } completion:^(BOOL finished) { [picture removeFromSuperview]; }];
    }
    [self showWhatIsNeeded];
}

- (void)navigationController:(UINavigationController *)pages willShowViewController:(UIViewController *)page animated:(BOOL)animated {
    if (page.navigationItem.rightBarButtonItem) return;
    UIBarButtonItem *close = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(close)];
    close.accessibilityIdentifier = @"sctweak.close";
    page.navigationItem.rightBarButtonItem = close;
}

#pragma mark The pill: a line of news that goes away by itself

- (void)say:(NSString *)text symbol:(NSString *)symbol tint:(UIColor *)tint {
    if (_mode == SCOverlayOff) return;
    SCLog(@"overlay: says \"%@\"", text);
    _pillUntil = SCUptime() + kPillSeconds;
    [self showWhatIsNeeded];
    if (!_window) return;
    [_pill removeFromSuperview];
    UIImageView *image = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    image.tintColor = tint ?: [UIColor whiteColor];
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    label.textColor = [UIColor whiteColor];
    UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:@[image, label]];
    line.spacing = 8;
    line.alignment = UIStackViewAlignmentCenter;
    CGSize size = [line systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    UIView *pill = [[UIView alloc] initWithFrame:CGRectMake(0, 0, ceil(size.width) + 32, ceil(size.height) + 18)];
    pill.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.88];
    pill.layer.cornerRadius = pill.bounds.size.height / 2;
    pill.userInteractionEnabled = NO;
    line.frame = CGRectInset(pill.bounds, 16, 9);
    [pill addSubview:line];
    [_root.view addSubview:pill];
    _pill = pill;
    [self layOut];
    pill.alpha = 0;
    [UIView animateWithDuration:0.25 animations:^{ pill.alpha = 1; }];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, text);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPillSeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:0.4 animations:^{ pill.alpha = 0; } completion:^(BOOL finished) { [pill removeFromSuperview]; }];
        if (self->_pill == pill) self->_pill = nil;
    });
}

// Not for every change while they come one after another: then the news is where it went.
- (void)setChanged {
    double wait = _setTold + kSetNoticeSeconds - SCUptime();
    if (wait > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC) + 1), dispatch_get_main_queue(), ^{ [self setChanged]; });
        return;
    }
    _setTold = SCUptime();
    atomic_store(&gSetWaits, NO);       // from here on a change is one more
    int set = atomic_load(&gSetNow);
    if (!SCConfigBool(@"setNotice", YES)) return;
    SCProfile *profile = SCCoreCopyProfile();
    if (profile && set < profile->setCount) {
        [self say:[NSString stringWithFormat:SCText(@"动作集：%@", @"Action Set: %@"), SCSetTitle(profile, set)] symbol:@"square.stack.3d.up" tint:nil];
    }
    SCProfileFree(profile);
}

#pragma mark The settings

- (SCTweakSettings *)readBase {
    SCTweakSettings *settings = [SCTweakSettings new];
    for (NSNumber *source in @[@(SCConfigSourceBuiltIn), @(SCConfigSourceFile)]) {
        NSString *text = SCConfigSourceText((SCConfigSource)source.integerValue);
        if (text) [settings applyConfigurationText:text problems:nil];
    }
    return settings;
}

// Somebody may have written into this app's file by hand. What the editor does not know is
// still the tweak's to read, and stays.
- (void)readKept {
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    NSString *text = SCConfigSourceText(SCConfigSourceInGame);
    for (NSString *line in text ? [SCTweakSettings foreignLinesOf:text] : @[]) {
        if (![line.lowercaseString hasPrefix:@"overlayposition"]) [kept addObject:line];
    }
    _kept = kept;
}

// The settings below this app's own, and this app's own on top of them.
- (void)readSettings {
    if (_own) return;
    _base = [self readBase];
    _own = [_base copy];
    NSString *text = SCConfigSourceText(SCConfigSourceInGame);
    if (text) [_own applyConfigurationText:text problems:nil];
}

// This app's own settings, as they are written: the button's place, and what differs from the base.
- (void)store {
    [self readSettings];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (_moved) [parts addObject:[NSString stringWithFormat:@"overlayPosition = %@ %.2f", _right ? @"right" : @"left", _height]];
    [parts addObjectsFromArray:_kept];
    NSString *text = [_own textOverBase:_base];
    if (text) [parts addObject:text];
    __weak SCTweakOverlay *weakSelf = self;
    SCConfigSetInGame(parts.count ? [parts componentsJoinedByString:@"\n"] : nil, ^(NSString *problem) { [weakSelf saved:problem]; });
}

- (void)saved:(NSString *)problem {
    if (problem && !_problem) [self say:SCText(@"设置没能保存，只在这次运行中有效", @"The settings could not be saved. They hold until the game is closed") symbol:@"exclamationmark.triangle" tint:nil];
    _problem = problem;
}

- (void)editorChangedSettings:(BOOL)finished {
    atomic_fetch_add(&gChanges, 1);
    if (_applyWaits) return;
    // A slider reports every point it passes; the game needs to feel it, not each of them.
    _applyWaits = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self apply]; });
}

- (void)apply {
    if (!_applyWaits) return;
    _applyWaits = NO;
    [self store];
    SCCoreReloadSettings(_own.startsOver);
    _own.startsOver = NO;
    SCHapticsReloadSettings();
    [self readMode];
}

- (void)leaving {
    [self apply];
    SCConfigFlushInGame();
}

#pragma mark What the editor asks of its host

- (NSArray<SCFormSection *> *)editorTopSections:(SCFormController *)page {
    [self showState];
    SCRow *row = [SCRow view:_status height:30];
    return @[[SCFormSection header:nil footer:SCText(@"改动马上在游戏里生效。", @"Changes take effect in the game at once.") rows:@[row]]];
}

- (NSArray<SCFormSection *> *)editorBottomSections:(SCFormController *)page {
    NSString *footer = SCText(@"在这里改的设置只属于这个 App，下次打开还在。", @"What you change here is for this app only. It is still there next time.");
    if (_problem) footer = [NSString stringWithFormat:SCText(@"没能保存到文件，这次关掉游戏后就没有了：%@", @"This could not be saved to a file and will be gone once the game is closed: %@"), _problem];
    if (![_own textOverBase:_base] && !_kept.count) return @[[SCFormSection header:nil footer:footer rows:@[]]];
    __weak SCTweakOverlay *weakSelf = self;
    __weak SCFormController *weakPage = page;
    SCRow *back = [SCRow button:SCText(@"用回插件自带的设置", @"Go Back to the Tweak's Own Settings") action:^(UIView *source) {
        [weakPage confirm:SCText(@"用回插件自带的设置？", @"Go Back to the Tweak's Own Settings?")
                  message:SCText(@"在这个 App 里改过的设置会全部清除。", @"Everything you changed in this app will be cleared.")
                   action:SCText(@"清除", @"Clear") destructive:YES then:^{
            [weakSelf forgetOwn];
            [weakPage reload];
        }];
    }];
    back.destructive = YES;
    back.identifier = @"forget";
    return @[[SCFormSection header:nil footer:footer rows:@[back]]];
}

- (void)forgetOwn {
    [_own resetToDefaults];
    NSString *text = _base.configurationText;
    [_own applyConfigurationText:text problems:nil];
    _kept = @[];
    [_editor changed];
}

- (BOOL)editorCopyControls:(SCRawState *)state { return SCCoreCopyControls(state); }
- (int)editorCurrentSet:(uint8_t *)layers { return SCCoreCurrentSet(layers); }
- (BOOL)editorTurnCamera:(SCSource)source degrees:(double)degrees { return SCCoreTurnCamera(source, degrees); }

- (void)editorWillType {
    if (_window.typing) return;
    _keyBefore = _window.windowScene.keyWindow;
    _window.typing = YES;
    [_window makeKeyWindow];
}

- (void)editorDidType {
    if (!_window.typing) return;
    _window.typing = NO;
    // Unless the game has taken the keyboard back itself. The window that had it may be gone.
    if (!_window.isKeyWindow) return;
    UIWindow *before = _keyBefore.hidden ? nil : _keyBefore;
    [(before ?: gameWindow(_window.windowScene)) makeKeyWindow];
}

@end

#pragma mark - Interface

static SCTweakOverlay *gOverlay;        // main thread only

void SCOverlayStart(void) {
    if (gOverlay) return;
    gOverlay = [SCTweakOverlay new];
    [gOverlay start];
}

void SCOverlayRequested(void) {
    if (atomic_load(&gMode) == SCOverlayOff) {
        SCLogOnce(@"overlay.off", @"overlay: the menu was asked for with the controller, but it is switched off (overlay = off)");
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ [gOverlay toggle]; });
}

void SCOverlaySetChanged(int set) {
    if (atomic_load(&gMode) == SCOverlayOff) return;
    atomic_store(&gSetNow, set);
    if (atomic_exchange(&gSetWaits, YES)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        // (Before the start there is nobody to tell.)
        if (gOverlay) [gOverlay setChanged];
        else atomic_store(&gSetWaits, NO);
    });
}

NSString *SCOverlayStatusLine(void) {
    int mode = atomic_load(&gMode);
    if (mode == SCOverlayOff) return @"menu off";
    return [NSString stringWithFormat:@"menu %@%@, opened %d, changes %d", mode == SCOverlayQAM ? @"on \"…\"" : atomic_load(&gShown) ? @"button shown" : @"button not shown",
                                      atomic_load(&gOpen) ? @", open now" : @"", atomic_load(&gOpened), atomic_load(&gChanges)];
}
