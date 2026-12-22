// SCTestApp — a stand-in for "a game".
//
// It deliberately knows nothing about the tweak. It reads input only through the public
// GameController and CoreMotion APIs, in the ways real engines do:
//   * enumerates +[GCController controllers] at launch and observes connect / disconnect
//   * polls extendedGamepad every frame (Unity / Unreal style)
//   * also registers valueChangedHandler (SDL / native style)
//   * reads the device gyro through CMMotionManager, both push (handler) and pull (property)
//
// What it sees is shown on screen and mirrored to Documents/sctest_status.json once a
// second, so a test script can check the result without looking at the screen.
//
// It also carries a copy of the tweak and an editor (SCSettingsViewController) where the
// player chooses what every control does, and saves a copy of the tweak that carries those
// settings.

#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <CoreMotion/CoreMotion.h>
#import <CoreHaptics/CoreHaptics.h>

#import "SCLanguage.h"
#import "SCSettingsViewController.h"
#import "SCTweakSettings.h"

#pragma mark - Aim view

/// Square pad: the ring dot is the right stick, the filled dot is the integrated gyro.
@interface SCAimView : UIView
@property (nonatomic) CGPoint stick;   // -1...1, +y is up
@property (nonatomic) CGPoint gyroAim; // -1...1, +y is up
@end

@implementation SCAimView
- (void)drawRect:(CGRect)rect {
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGRect b = CGRectInset(self.bounds, 1, 1);
    [[UIColor secondarySystemBackgroundColor] setFill];
    CGContextFillRect(c, b);
    [[UIColor separatorColor] setStroke];
    CGContextStrokeRect(c, b);
    CGFloat cx = CGRectGetMidX(b), cy = CGRectGetMidY(b), r = b.size.width / 2 - 10;
    CGContextMoveToPoint(c, cx, b.origin.y); CGContextAddLineToPoint(c, cx, CGRectGetMaxY(b));
    CGContextMoveToPoint(c, b.origin.x, cy); CGContextAddLineToPoint(c, CGRectGetMaxX(b), cy);
    CGContextStrokePath(c);

    CGPoint g = CGPointMake(cx + self.gyroAim.x * r, cy - self.gyroAim.y * r);
    [[UIColor systemOrangeColor] setFill];
    CGContextFillEllipseInRect(c, CGRectMake(g.x - 7, g.y - 7, 14, 14));

    CGPoint s = CGPointMake(cx + self.stick.x * r, cy - self.stick.y * r);
    [[UIColor systemBlueColor] setStroke];
    CGContextSetLineWidth(c, 3);
    CGContextStrokeEllipseInRect(c, CGRectMake(s.x - 11, s.y - 11, 22, 22));
}
@end

#pragma mark - View controller

// What happened, told in the language that is chosen when it is looked at.
typedef NSString *(^SCTold)(void);

@interface SCTestViewController : UIViewController
@end

@implementation SCTestViewController {
    UILabel *_label;
    SCAimView *_aim;
    UIScrollView *_scroll;
    UIButton *_reset, *_settings, *_rumble, *_language;
    NSNumber *_shown;           // the SCLanguage the buttons are in
    CADisplayLink *_link;
    CMMotionManager *_motion;
    NSOperationQueue *_motionQueue;

    NSMutableArray<SCTold> *_events;
    NSMutableArray<NSString *> *_connectedNames;
    NSUInteger _connectNotes, _disconnectNotes, _currentNotes;
    NSUInteger _profileHandlerCalls, _elementHandlerCalls, _pressHandlerCalls;
    NSString *_lastHandlerElement;

    // Written from the CoreMotion queue, read on main.
    NSLock *_lock;
    NSUInteger _gyroPushCalls, _dmPushCalls;
    CMRotationRate _lastGyroPush, _lastDMPush;

    CGPoint _gyroAim;
    CHHapticEngine *_rumbleEngine;
    NSUInteger _rumbleTests;
    CFTimeInterval _lastFrame, _lastStatusWrite, _lastTextUpdate;
    NSUInteger _frames;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    _events = [NSMutableArray array];
    _connectedNames = [NSMutableArray array];
    _lock = [NSLock new];

    _aim = [[SCAimView alloc] initWithFrame:CGRectZero];
    _aim.backgroundColor = [UIColor clearColor];
    _aim.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_aim];

    _reset = [self button:[UIButtonConfiguration plainButtonConfiguration] symbol:nil name:@"recenter" action:@selector(recenter)];
    _settings = [self button:[UIButtonConfiguration filledButtonConfiguration] symbol:@"slider.horizontal.3" name:@"showSettings" action:@selector(showSettings)];
    _rumble = [self button:[UIButtonConfiguration tintedButtonConfiguration] symbol:@"waveform" name:@"testRumble" action:@selector(testRumble)];
    _language = [self button:[UIButtonConfiguration tintedButtonConfiguration] symbol:@"globe" name:@"language" action:NULL];
    _language.showsMenuAsPrimaryAction = YES;
    [self showLanguage];

    _scroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_scroll];

    _label = [[UILabel alloc] initWithFrame:CGRectZero];
    _label.numberOfLines = 0;
    _label.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    _label.translatesAutoresizingMaskIntoConstraints = NO;
    _label.accessibilityIdentifier = @"seen";
    [_scroll addSubview:_label];

    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[_settings, _rumble, _language, _reset]];
    buttons.axis = UILayoutConstraintAxisVertical;
    buttons.alignment = UIStackViewAlignmentLeading;
    buttons.spacing = 12;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:buttons];

    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_aim.topAnchor constraintEqualToAnchor:g.topAnchor constant:8],
        [_aim.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:12],
        [_aim.widthAnchor constraintEqualToConstant:200],
        [_aim.heightAnchor constraintEqualToConstant:200],
        [buttons.leadingAnchor constraintEqualToAnchor:_aim.trailingAnchor constant:16],
        [buttons.trailingAnchor constraintLessThanOrEqualToAnchor:g.trailingAnchor constant:-12],
        [buttons.topAnchor constraintEqualToAnchor:_aim.topAnchor],
        [_scroll.topAnchor constraintEqualToAnchor:_aim.bottomAnchor constant:8],
        [_scroll.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:12],
        [_scroll.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-12],
        [_scroll.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],
        [_label.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor],
        [_label.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor],
        [_label.trailingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.trailingAnchor],
        [_label.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor],
        [_label.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor],
    ]];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(controllerConnected:) name:GCControllerDidConnectNotification object:nil];
    [nc addObserver:self selector:@selector(controllerDisconnected:) name:GCControllerDidDisconnectNotification object:nil];
    [nc addObserver:self selector:@selector(controllerBecameCurrent:) name:GCControllerDidBecomeCurrentNotification object:nil];

    // Engines enumerate what is already there at startup, then rely on notifications.
    for (GCController *c in [GCController controllers]) {
        NSString *name = c.vendorName;
        [self event:^{ return [NSString stringWithFormat:SCText(@"启动时已有：%@", @"found at launch: %@"), name]; }];
        [self attachHandlers:c];
    }
    [GCController startWirelessControllerDiscoveryWithCompletionHandler:nil];

    [self startMotion];

    // For the simulator tests: SCTEST_RUMBLE=1 plays the rumble test 2.5 s after launch,
    // when the fake controller is there.
    if (getenv("SCTEST_RUMBLE")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self testRumble]; });
    }

    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(frame:)];
    [_link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

- (UIButton *)button:(UIButtonConfiguration *)look symbol:(NSString *)symbol name:(NSString *)name action:(SEL)action {
    look.image = symbol ? [UIImage systemImageNamed:symbol] : nil;
    look.imagePadding = 6;
    UIButton *button = [UIButton buttonWithConfiguration:look primaryAction:nil];
    button.accessibilityIdentifier = name;
    if (action) [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

#pragma mark Language

static void nameButton(UIButton *button, NSString *title) {
    UIButtonConfiguration *look = button.configuration;
    look.title = title;
    button.configuration = look;
}

// The language is one of the settings: what is chosen here holds for the tweak that is made as well.
- (void)showLanguage {
    _shown = @(SCLanguageNow());
    nameButton(_reset, SCText(@"陀螺仪圆点回中", @"Recenter the Gyro Dot"));
    nameButton(_settings, SCText(@"按键映射 / 生成插件", @"Controller Layout / Make the Tweak"));
    nameButton(_rumble, SCText(@"震动测试", @"Test Rumble"));
    SCOption *option = [SCTweakSettings optionForKey:@"language"];
    nameButton(_language, option.title);
    SCTweakSettings *settings = [SCTweakSettings new];
    [settings loadFromUserDefaults:[NSUserDefaults standardUserDefaults]];
    NSString *now = [settings valueOfOption:option.key];
    NSMutableArray<UIAction *> *choices = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;
    for (NSString *choice in option.choices) {
        UIAction *each = [UIAction actionWithTitle:[option titleForValue:choice] image:nil identifier:nil handler:^(UIAction *action) {
            [settings loadFromUserDefaults:[NSUserDefaults standardUserDefaults]];
            [settings setOption:option.key value:choice];
            [settings saveToUserDefaults:[NSUserDefaults standardUserDefaults]];
            SCLanguageChoose(choice);
            [weakSelf showLanguage];
        }];
        each.state = [choice isEqualToString:now] ? UIMenuElementStateOn : UIMenuElementStateOff;
        [choices addObject:each];
    }
    _language.menu = [UIMenu menuWithTitle:@"" children:choices];
}

- (void)recenter { _gyroAim = CGPointZero; }

// Rumbles the current controller the way games do: GCDeviceHaptics -> CoreHaptics engine ->
// pattern player. 0.4 s of a dull rumble, a pause, then 0.4 s of a sharp one.
- (void)testRumble {
    GCController *c = [GCController current] ?: [GCController controllers].firstObject;
    GCDeviceHaptics *haptics = c.haptics;
    NSString *name = c.vendorName;
    if (!haptics) {
        [self event:^{ return [NSString stringWithFormat:SCText(@"震动：%@ 没有震动功能", @"rumble: %@ has no haptics"), name ?: SCText(@"（没有手柄）", @"(no controller)")]; }];
        return;
    }
    _rumbleEngine = [haptics createEngineWithLocality:GCHapticsLocalityDefault];
    NSError *error = nil;
    if (!_rumbleEngine || ![_rumbleEngine startAndReturnError:&error]) {
        NSString *why = error.localizedDescription;
        [self event:^{ return [NSString stringWithFormat:SCText(@"震动：无法启动（%@）", @"rumble: no engine (%@)"), why]; }];
        return;
    }
    NSArray *events = @[
        [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous parameters:@[
            [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity value:0.8],
            [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticSharpness value:0.0]] relativeTime:0 duration:0.4],
        [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous parameters:@[
            [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity value:0.8],
            [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticSharpness value:1.0]] relativeTime:0.7 duration:0.4],
    ];
    CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithEvents:events parameters:@[] error:&error];
    id<CHHapticPatternPlayer> player = pattern ? [_rumbleEngine createPlayerWithPattern:pattern error:&error] : nil;
    if (![player startAtTime:CHHapticTimeImmediate error:&error]) {
        NSString *why = error.localizedDescription;
        [self event:^{ return [NSString stringWithFormat:SCText(@"震动：无法播放（%@）", @"rumble: could not play (%@)"), why]; }];
        return;
    }
    _rumbleTests++;
    [self event:^{ return [NSString stringWithFormat:SCText(@"震动：正在 %@ 上播放", @"rumble: playing on %@"), name]; }];
}

- (void)showSettings {
    SCSettingsViewController *settings = [[SCSettingsViewController alloc] init];
    settings.modalPresentationStyle = UIModalPresentationFormSheet;
    // As tall as an iPad's screen allows: there is a lot to see at once.
    settings.preferredContentSize = CGSizeMake(600, 1300);
    [self presentViewController:settings animated:YES completion:nil];
}

- (void)event:(SCTold)text {
    NSLog(@"[SCTestApp] %@", text());
    [_events addObject:[text copy]];
    if (_events.count > 8) [_events removeObjectAtIndex:0];
}

#pragma mark GameController

- (void)controllerConnected:(NSNotification *)note {
    _connectNotes++;
    GCController *c = note.object;
    NSString *name = c.vendorName;
    [_connectedNames addObject:name ?: @""];
    [self event:^{ return [NSString stringWithFormat:SCText(@"通知：%@ 已连接", @"connect note: %@"), name]; }];
    [self attachHandlers:c];
}

- (void)controllerDisconnected:(NSNotification *)note {
    _disconnectNotes++;
    NSString *name = ((GCController *)note.object).vendorName;
    [self event:^{ return [NSString stringWithFormat:SCText(@"通知：%@ 已断开", @"disconnect note: %@"), name]; }];
}

- (void)controllerBecameCurrent:(NSNotification *)note {
    _currentNotes++;
}

- (void)attachHandlers:(GCController *)c {
    GCExtendedGamepad *pad = c.extendedGamepad;
    if (!pad) return;
    __weak typeof(self) weakSelf = self;
    pad.valueChangedHandler = ^(GCExtendedGamepad *gamepad, GCControllerElement *element) {
        typeof(self) s = weakSelf; if (!s) return;
        s->_profileHandlerCalls++;
        s->_lastHandlerElement = element.localizedName ?: NSStringFromClass([element class]);
    };
    pad.rightThumbstick.valueChangedHandler = ^(GCControllerDirectionPad *dpad, float x, float y) {
        typeof(self) s = weakSelf; if (!s) return;
        s->_elementHandlerCalls++;
    };
    pad.buttonA.pressedChangedHandler = ^(GCControllerButtonInput *button, float value, BOOL pressed) {
        typeof(self) s = weakSelf; if (!s) return;
        s->_pressHandlerCalls++;
    };
}

#pragma mark CoreMotion

- (void)startMotion {
    _motion = [CMMotionManager new];
    _motionQueue = [NSOperationQueue new];
    _motionQueue.maxConcurrentOperationCount = 1;
    __weak typeof(self) weakSelf = self;

    // Raw gyro, push style.
    if (_motion.gyroAvailable) {
        _motion.gyroUpdateInterval = 1.0 / 60.0;
        [_motion startGyroUpdatesToQueue:_motionQueue withHandler:^(CMGyroData *data, NSError *error) {
            typeof(self) s = weakSelf; if (!s || !data) return;
            [s->_lock lock];
            s->_gyroPushCalls++;
            s->_lastGyroPush = data.rotationRate;
            [s->_lock unlock];
        }];
    }
    // Device motion, push style. The pull properties are read in -frame:.
    if (_motion.deviceMotionAvailable) {
        _motion.deviceMotionUpdateInterval = 1.0 / 60.0;
        [_motion startDeviceMotionUpdatesToQueue:_motionQueue withHandler:^(CMDeviceMotion *dm, NSError *error) {
            typeof(self) s = weakSelf; if (!s || !dm) return;
            [s->_lock lock];
            s->_dmPushCalls++;
            s->_lastDMPush = dm.rotationRate;
            [s->_lock unlock];
        }];
    }
}

#pragma mark Frame

// A back paddle by any of its names; physicalInputProfile lists every element a snapshot has.
static BOOL Paddle(GCController *c, NSArray<NSString *> *names) {
    for (NSString *name in names) {
        GCControllerButtonInput *b = c.physicalInputProfile.buttons[name];
        if (b) return b.isPressed;
    }
    return NO;
}

// What a game that shows the controller's battery would show.
static NSString *Battery(GCDeviceBattery *battery) {
    if (!battery) return SCText(@"（没有报告）", @"(not reported)");
    NSString *state = battery.batteryState == GCDeviceBatteryStateDischarging ? SCText(@"使用中", @"in use")
                    : battery.batteryState == GCDeviceBatteryStateCharging ? SCText(@"充电中", @"charging")
                    : battery.batteryState == GCDeviceBatteryStateFull ? SCText(@"已充满", @"full") : SCText(@"状态未知", @"state unknown");
    return [NSString stringWithFormat:@"%.0f%% %@", battery.batteryLevel * 100, state];
}

static NSString *Btn(GCControllerButtonInput *b) {
    if (!b) return @" - ";
    return b.isPressed ? @"[X]" : @"[ ]";
}

- (void)frame:(CADisplayLink *)link {
    CFTimeInterval now = link.timestamp;
    CFTimeInterval dt = _lastFrame > 0 ? now - _lastFrame : 0;
    _lastFrame = now;
    _frames++;

    NSArray<GCController *> *all = [GCController controllers];
    GCController *c = [GCController current] ?: all.firstObject;
    GCExtendedGamepad *pad = c.extendedGamepad;

    // Pull side of CoreMotion.
    CMGyroData *gyroPull = _motion.gyroData;
    CMDeviceMotion *dmPull = _motion.deviceMotion;

    [_lock lock];
    NSUInteger gyroPush = _gyroPushCalls, dmPush = _dmPushCalls;
    CMRotationRate gp = _lastGyroPush, dp = _lastDMPush;
    [_lock unlock];

    // Integrate the gyro the way a "gyro aiming" option does: yaw moves the dot
    // horizontally, pitch vertically.
    CMRotationRate rate = dmPull ? dmPull.rotationRate : (gyroPull ? gyroPull.rotationRate : (CMRotationRate){0, 0, 0});
    // CoreMotion's axes are fixed to the hardware, so a game first turns them into "screen
    // right" and "screen up" for the way its interface is rotated.
    double aboutRight = rate.x, aboutUp = rate.y;
    switch (self.view.window.windowScene.interfaceOrientation) {
        case UIInterfaceOrientationLandscapeRight:     aboutRight = -rate.y; aboutUp =  rate.x; break;
        case UIInterfaceOrientationLandscapeLeft:      aboutRight =  rate.y; aboutUp = -rate.x; break;
        case UIInterfaceOrientationPortraitUpsideDown: aboutRight = -rate.x; aboutUp = -rate.y; break;
        default: break;
    }
    if (dt > 0 && dt < 0.2) {
        const double sens = 0.35;
        _gyroAim.x = fmax(-1, fmin(1, _gyroAim.x - aboutUp * dt * sens));
        _gyroAim.y = fmax(-1, fmin(1, _gyroAim.y + aboutRight * dt * sens));
    }
    _aim.gyroAim = _gyroAim;
    _aim.stick = pad ? CGPointMake(pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value) : CGPointZero;
    [_aim setNeedsDisplay];

    if (now - _lastTextUpdate < 0.1) return;
    _lastTextUpdate = now;
    if (_shown.integerValue != SCLanguageNow()) [self showLanguage];       // changed in the editor

    NSString *yes = SCText(@"有", @"yes"), *no = SCText(@"无", @"no");
    NSMutableString *t = [NSMutableString string];
    [t appendFormat:SCText(@"游戏看到的手柄（GameController）\n手柄 %lu 个   当前：%@\n", @"GAMECONTROLLER\ncontrollers: %lu   current: %@\n"),
        (unsigned long)all.count, [GCController current].vendorName ?: @"(nil)"];
    for (GCController *x in all) {
        [t appendFormat:SCText(@"  - %@ / %@  完整按键：%@  体感：%@\n", @"  - %@ / %@  ext:%@ motion:%@\n"), x.vendorName, x.productCategory,
            x.extendedGamepad ? yes : no, x.motion ? yes : no];
    }
    [t appendFormat:SCText(@"通知：连接 %lu 次  断开 %lu 次  成为当前 %lu 次\n", @"notes: connect %lu  disconnect %lu  current %lu\n"),
        (unsigned long)_connectNotes, (unsigned long)_disconnectNotes, (unsigned long)_currentNotes];
    if (c) [t appendFormat:SCText(@"电量 %@\n", @"battery %@\n"), Battery(c.battery)];
    if (pad) {
        [t appendFormat:SCText(@"左摇杆 %+.2f %+.2f   右摇杆 %+.2f %+.2f\n", @"L stick %+.2f %+.2f   R stick %+.2f %+.2f\n"),
            pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value,
            pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value];
        [t appendFormat:SCText(@"十字键 %+.0f %+.0f      LT %.2f  RT %.2f\n", @"dpad    %+.0f %+.0f      LT %.2f  RT %.2f\n"),
            pad.dpad.xAxis.value, pad.dpad.yAxis.value, pad.leftTrigger.value, pad.rightTrigger.value];
        [t appendFormat:@"A%@ B%@ X%@ Y%@  LB%@ RB%@  L3%@ R3%@\n",
            Btn(pad.buttonA), Btn(pad.buttonB), Btn(pad.buttonX), Btn(pad.buttonY),
            Btn(pad.leftShoulder), Btn(pad.rightShoulder),
            Btn(pad.leftThumbstickButton), Btn(pad.rightThumbstickButton)];
        [t appendFormat:SCText(@"菜单%@ 选项%@ 主页%@\n", @"menu%@ options%@ home%@\n"), Btn(pad.buttonMenu), Btn(pad.buttonOptions), Btn(pad.buttonHome)];
        [t appendFormat:SCText(@"背键 P1%@ P2%@ P3%@ P4%@\n", @"paddles P1%@ P2%@ P3%@ P4%@\n"),
            Paddle(c, @[GCInputXboxPaddleOne, @"Back Right Button 0"]) ? @"*" : @"-",
            Paddle(c, @[GCInputXboxPaddleTwo, @"Back Right Button 1"]) ? @"*" : @"-",
            Paddle(c, @[GCInputXboxPaddleThree, @"Back Left Button 0"]) ? @"*" : @"-",
            Paddle(c, @[GCInputXboxPaddleFour, @"Back Left Button 1"]) ? @"*" : @"-"];
        [t appendFormat:SCText(@"回调：整个手柄 %lu  右摇杆 %lu  A 键 %lu  最近：%@\n", @"handlers: profile %lu  rStick %lu  A-press %lu  last: %@\n"),
            (unsigned long)_profileHandlerCalls, (unsigned long)_elementHandlerCalls,
            (unsigned long)_pressHandlerCalls, _lastHandlerElement ?: @"-"];
        if (c.motion) {
            GCRotationRate r = c.motion.rotationRate;
            [t appendFormat:SCText(@"手柄体感的转速 %+.2f %+.2f %+.2f\n", @"GCMotion rot %+.2f %+.2f %+.2f\n"), r.x, r.y, r.z];
        }
    } else {
        [t appendString:SCText(@"（没有手柄）\n", @"(no extended gamepad)\n")];
    }

    [t appendFormat:SCText(@"\n游戏看到的 iPad 体感（CoreMotion）\n陀螺仪：有 %d 在用 %d   设备运动：有 %d 在用 %d\n",
                           @"\nCOREMOTION\ngyroAvailable %d active %d   deviceMotionAvailable %d active %d\n"),
        _motion.gyroAvailable, _motion.gyroActive, _motion.deviceMotionAvailable, _motion.deviceMotionActive];
    [t appendFormat:SCText(@"陀螺仪 推送 %lu 次  %+.2f %+.2f %+.2f\n", @"gyro push  n=%lu  %+.2f %+.2f %+.2f\n"), (unsigned long)gyroPush, gp.x, gp.y, gp.z];
    if (gyroPull) [t appendFormat:SCText(@"陀螺仪 读取  %+.2f %+.2f %+.2f\n", @"gyro pull       %+.2f %+.2f %+.2f\n"), gyroPull.rotationRate.x, gyroPull.rotationRate.y, gyroPull.rotationRate.z];
    else [t appendString:SCText(@"陀螺仪 读取  （没有）\n", @"gyro pull       (nil)\n")];
    [t appendFormat:SCText(@"设备运动 推送 %lu 次  %+.2f %+.2f %+.2f\n", @"dm   push  n=%lu  %+.2f %+.2f %+.2f\n"), (unsigned long)dmPush, dp.x, dp.y, dp.z];
    if (dmPull) {
        [t appendFormat:SCText(@"设备运动 读取  %+.2f %+.2f %+.2f\n", @"dm   pull       %+.2f %+.2f %+.2f\n"), dmPull.rotationRate.x, dmPull.rotationRate.y, dmPull.rotationRate.z];
        [t appendFormat:SCText(@"重力  %+.2f %+.2f %+.2f\n", @"gravity         %+.2f %+.2f %+.2f\n"), dmPull.gravity.x, dmPull.gravity.y, dmPull.gravity.z];
        [t appendFormat:SCText(@"姿态（横滚 俯仰 偏航）  %+.2f %+.2f %+.2f\n", @"attitude rpy    %+.2f %+.2f %+.2f\n"), dmPull.attitude.roll, dmPull.attitude.pitch, dmPull.attitude.yaw];
    } else {
        [t appendString:SCText(@"设备运动 读取  （没有）\n", @"dm   pull       (nil)\n")];
    }

    [t appendString:SCText(@"\n最近发生的事\n", @"\nEVENTS\n")];
    for (SCTold event in _events) [t appendFormat:@"%@\n", event()];
    _label.text = t;

    if (now - _lastStatusWrite >= 1.0) {
        _lastStatusWrite = now;
        [self writeStatusWithPad:pad controller:c count:all.count gyroPull:gyroPull dmPull:dmPull
                        gyroPush:gyroPush dmPush:dmPush lastGyroPush:gp lastDMPush:dp];
    }
}

- (void)writeStatusWithPad:(GCExtendedGamepad *)pad controller:(GCController *)c count:(NSUInteger)count
                  gyroPull:(CMGyroData *)gyroPull dmPull:(CMDeviceMotion *)dmPull
                  gyroPush:(NSUInteger)gyroPush dmPush:(NSUInteger)dmPush
              lastGyroPush:(CMRotationRate)gp lastDMPush:(CMRotationRate)dp {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"frames"] = @(_frames);
    d[@"controllerCount"] = @(count);
    d[@"currentVendor"] = [GCController current].vendorName ?: [NSNull null];
    d[@"vendor"] = c.vendorName ?: [NSNull null];
    d[@"productCategory"] = c.productCategory ?: [NSNull null];
    d[@"hasExtendedGamepad"] = @(pad != nil);
    d[@"hasGCMotion"] = @(c.motion != nil);
    d[@"hasHaptics"] = @(c.haptics != nil);
    d[@"battery"] = c.battery ? @{ @"level": @(c.battery.batteryLevel), @"state": @(c.battery.batteryState) } : [NSNull null];
    d[@"rumbleTests"] = @(_rumbleTests);
    d[@"connectNotes"] = @(_connectNotes);
    d[@"disconnectNotes"] = @(_disconnectNotes);
    d[@"currentNotes"] = @(_currentNotes);
    d[@"profileHandlerCalls"] = @(_profileHandlerCalls);
    d[@"elementHandlerCalls"] = @(_elementHandlerCalls);
    d[@"pressHandlerCalls"] = @(_pressHandlerCalls);
    if (pad) {
        d[@"leftStick"] = @[@(pad.leftThumbstick.xAxis.value), @(pad.leftThumbstick.yAxis.value)];
        d[@"rightStick"] = @[@(pad.rightThumbstick.xAxis.value), @(pad.rightThumbstick.yAxis.value)];
        d[@"dpad"] = @[@(pad.dpad.xAxis.value), @(pad.dpad.yAxis.value)];
        d[@"triggers"] = @[@(pad.leftTrigger.value), @(pad.rightTrigger.value)];
        d[@"buttons"] = @{
            @"a": @(pad.buttonA.isPressed), @"b": @(pad.buttonB.isPressed),
            @"x": @(pad.buttonX.isPressed), @"y": @(pad.buttonY.isPressed),
            @"lb": @(pad.leftShoulder.isPressed), @"rb": @(pad.rightShoulder.isPressed),
            @"l3": @(pad.leftThumbstickButton.isPressed), @"r3": @(pad.rightThumbstickButton.isPressed),
            @"menu": @(pad.buttonMenu.isPressed), @"options": @(pad.buttonOptions.isPressed),
            @"home": @(pad.buttonHome.isPressed),
        };
        // The four back paddles, as a game that knows Xbox Elite paddles finds them.
        d[@"paddles"] = @[@(Paddle(c, @[GCInputXboxPaddleOne, @"Back Right Button 0"])),
                          @(Paddle(c, @[GCInputXboxPaddleTwo, @"Back Right Button 1"])),
                          @(Paddle(c, @[GCInputXboxPaddleThree, @"Back Left Button 0"])),
                          @(Paddle(c, @[GCInputXboxPaddleFour, @"Back Left Button 1"]))];
    }
    if (c.motion) {
        GCRotationRate r = c.motion.rotationRate;
        d[@"gcMotionRotationRate"] = @[@(r.x), @(r.y), @(r.z)];
    }
    d[@"cm"] = @{
        @"gyroAvailable": @(_motion.gyroAvailable), @"gyroActive": @(_motion.gyroActive),
        @"deviceMotionAvailable": @(_motion.deviceMotionAvailable), @"deviceMotionActive": @(_motion.deviceMotionActive),
        @"gyroPushCalls": @(gyroPush), @"deviceMotionPushCalls": @(dmPush),
        @"gyroPush": @[@(gp.x), @(gp.y), @(gp.z)],
        @"deviceMotionPush": @[@(dp.x), @(dp.y), @(dp.z)],
        @"gyroPull": gyroPull ? @[@(gyroPull.rotationRate.x), @(gyroPull.rotationRate.y), @(gyroPull.rotationRate.z)] : [NSNull null],
        @"deviceMotionPull": dmPull ? @[@(dmPull.rotationRate.x), @(dmPull.rotationRate.y), @(dmPull.rotationRate.z)] : [NSNull null],
        @"gravity": dmPull ? @[@(dmPull.gravity.x), @(dmPull.gravity.y), @(dmPull.gravity.z)] : [NSNull null],
    };
    d[@"gyroAim"] = @[@(_gyroAim.x), @(_gyroAim.y)];
    NSMutableArray<NSString *> *events = [NSMutableArray array];
    for (SCTold event in _events) [events addObject:event()];
    d[@"events"] = events;
    d[@"connectedNames"] = [_connectedNames copy];

    NSData *json = [NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingPrettyPrinted error:nil];
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    [json writeToFile:[docs stringByAppendingPathComponent:@"sctest_status.json"] atomically:YES];
}

@end

#pragma mark - App + scene delegates

// Apps built with the iOS 27 SDK must use the UIScene life cycle.
@interface SCTestSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation SCTestSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [SCTestViewController new];
    [self.window makeKeyAndVisible];
}
@end

@interface SCTestAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation SCTestAppDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    SCTweakSettings *settings = [SCTweakSettings new];
    [settings loadFromUserDefaults:[NSUserDefaults standardUserDefaults]];
    SCLanguageChoose([settings valueOfOption:@"language"]);
    [self makeTweakForTestIfAsked];
    return YES;
}

// For the simulator tests: SCTEST_MAKE_DYLIB=<folder> makes a configured copy of the bundled
// tweak there, with the settings in SCTEST_SETTINGS ("key=value;key=value") or else the
// saved ones, and writes what happened to <folder>/result.txt.
- (void)makeTweakForTestIfAsked {
    const char *folder = getenv("SCTEST_MAKE_DYLIB");
    if (!folder || !*folder) return;
    SCTweakSettings *settings = [SCTweakSettings new];
    NSMutableArray<NSString *> *problems = [NSMutableArray array];
    const char *text = getenv("SCTEST_SETTINGS");
    if (text) [settings applyConfigurationText:@(text) problems:problems];
    else [settings loadFromUserDefaults:[NSUserDefaults standardUserDefaults]];
    NSURL *directory = [NSURL fileURLWithPath:@(folder) isDirectory:YES];
    NSString *error = nil;
    NSURL *made = SCWriteConfiguredTweak(settings, directory, &error);
    NSString *result = made ? [NSString stringWithFormat:@"ok %@\nproblems: %@\n%@", made.path, problems, settings.configurationText]
                            : [NSString stringWithFormat:@"error %@\n", error];
    [[NSFileManager defaultManager] createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
    [result writeToURL:[directory URLByAppendingPathComponent:@"result.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
- (UISceneConfiguration *)application:(UIApplication *)application
    configurationForConnectingSceneSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    UISceneConfiguration *config = [[UISceneConfiguration alloc] initWithName:@"Default" sessionRole:session.role];
    config.delegateClass = [SCTestSceneDelegate class];
    return config;
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([SCTestAppDelegate class]));
    }
}
