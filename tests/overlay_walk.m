// overlay_walk — uses the floating menu as a player would, and looks at the controller as a
// game would. SCWALK=overlay; see editor_walk.m.
//
// scripts/sim_test.sh runs it with the synthetic pattern `tap` (A pressed for one report
// twice a second), with this in SCTweak.conf:
//   language = zh
//   rightPad = floating
//   mapY = lb | long(time=500): rb
// and with this in the app's own settings file:
//   gcMinPress = 0.06           a key the menu does not know
//   overlayPosition = left 0.50

#import "walk.h"

#import <GameController/GameController.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

#import "SCEditor.h"
#import "SCLanguage.h"

static NSInteger gA, gB, gX;        // presses, as the game counts them

static NSArray<UIWindow *> *allWindows(void) {
    SEL all = NSSelectorFromString(@"allWindowsIncludingInternalWindows:onlyVisibleWindows:");
    return ((NSArray * (*)(id, SEL, BOOL, BOOL))objc_msgSend)([UIWindow class], all, YES, NO);
}

static UIView *named(UIView *view, NSString *identifier) {
    if ([view.accessibilityIdentifier isEqualToString:identifier]) return view;
    for (UIView *child in view.subviews) {
        UIView *found = named(child, identifier);
        if (found) return found;
    }
    return nil;
}

// On the main thread.
static UIWindow *overlayWindow(void) {
    for (UIWindow *window in allWindows()) if ([NSStringFromClass([window class]) isEqualToString:@"SCTweakOverlayWindow"]) return window;
    return nil;
}

static UIView *inOverlay(NSString *identifier) { return named(overlayWindow(), identifier); }

static UINavigationController *pages(void) {
    for (UIViewController *child in overlayWindow().rootViewController.childViewControllers) {
        if ([child isKindOfClass:[UINavigationController class]]) return (UINavigationController *)child;
    }
    return nil;
}

static BOOL waitUntil(double seconds, BOOL (^met)(void)) {
    for (double left = seconds; left > 0; left -= 0.05) {
        __block BOOL now;
        onMain(^{ now = met(); });
        if (now) return YES;
        usleep(50000);
    }
    return NO;
}

static BOOL check(BOOL ok, NSString *text) {
    if (ok) passed(text);
    else problem(@"overlay", @"%@", text);
    return ok;
}

static SCRow *rowNamed(NSString *identifier) {
    for (SCFormSection *section in [(SCFormController *)pages().topViewController buildSections]) {
        for (SCRow *row in section.rows) if ([row.identifier isEqualToString:identifier]) return row;
    }
    return nil;
}

static BOOL tapRow(NSString *identifier) {
    __block BOOL there = NO;
    onMain(^{
        SCRow *row = rowNamed(identifier);
        there = row.action != nil;
        if (there) row.action(pages().topViewController.view);
    });
    if (!there) problem(@"overlay", @"there is no row \"%@\" to tap", identifier);
    usleep(500000);     // the page slides in
    settle();
    return there;
}

static BOOL tapButton(NSString *identifier) {
    __block BOOL there = NO;
    onMain(^{
        UIButton *button = (UIButton *)inOverlay(identifier);
        there = [button isKindOfClass:[UIButton class]] && button.window != nil;
        if (there) [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    });
    if (!there) problem(@"overlay", @"there is no button \"%@\" to tap", identifier);
    usleep(500000);
    settle();
    return there;
}

// Chooses the action of the dialog that is up.
static void answer(NSString *title) {
    __block BOOL there = NO;
    onMain(^{
        UIAlertController *alert = (UIAlertController *)pages().presentedViewController;
        if (![alert isKindOfClass:[UIAlertController class]]) return;
        for (UIAlertAction *action in alert.actions) {
            if (![action.title isEqualToString:title]) continue;
            there = YES;
            void (^handler)(UIAlertAction *) = [action valueForKey:@"handler"];
            [alert dismissViewControllerAnimated:NO completion:^{ if (handler) handler(action); }];
        }
    });
    if (!there) problem(@"overlay", @"there is no dialog with \"%@\"", title);
    usleep(300000);
    settle();
}

// Asks for the name of the first command of an input, as its gear does.
static BOOL askForName(NSString *identifier) {
    __block BOOL there = NO;
    onMain(^{
        for (UIMenuElement *part in rowNamed(identifier).gearMenu.children) {
            if (![part isKindOfClass:[UIMenu class]]) continue;
            for (UIMenuElement *item in ((UIMenu *)part).children) {
                if (![item.title isEqualToString:SCText(@"命名…", @"Rename…")]) continue;
                if (@available(iOS 16.0, *)) [(UIAction *)item performWithSender:nil target:nil];
                there = YES;
            }
        }
    });
    usleep(600000);
    return there;
}

// A game's controller that leaves every decision to itself.
@interface SCWalkSelfish : UIViewController
@end
@implementation SCWalkSelfish
- (UIViewController *)childViewControllerForStatusBarHidden { return self; }
- (UIViewController *)childViewControllerForStatusBarStyle { return self; }
- (UIViewController *)childViewControllerForHomeIndicatorAutoHidden { return self; }
- (UIViewController *)childViewControllerForScreenEdgesDeferringSystemGestures { return self; }
- (UIViewController *)childViewControllerForPointerLock { return self; }
- (BOOL)prefersStatusBarHidden { return YES; }
- (UIStatusBarStyle)preferredStatusBarStyle { return UIStatusBarStyleLightContent; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeBottom; }
- (BOOL)prefersPointerLocked { return YES; }
@end

// A file next to the tweak's dylib.
static NSString *besideTweak(NSString *name) {
    Dl_info info;
    if (!dladdr((__bridge const void *)NSClassFromString(@"SCTweakEditor"), &info)) return @"";
    NSString *folder = [@(info.dli_fname) stringByDeletingLastPathComponent];
    return [NSString stringWithContentsOfFile:[folder stringByAppendingPathComponent:name] encoding:NSUTF8StringEncoding error:nil] ?: @"";
}

static NSString *ownFile(void) { return besideTweak([NSString stringWithFormat:@"SCTweak.%@.conf", [NSBundle mainBundle].bundleIdentifier]); }

// The file is written a moment after a change.
static BOOL ownFileBegins(NSString *line, BOOL whole) {
    for (int i = 0; i < 60; i++) {
        for (NSString *each in [ownFile() componentsSeparatedByString:@"\n"]) if (whole ? [each isEqualToString:line] : [each hasPrefix:line]) return YES;
        usleep(50000);
    }
    return NO;
}
static BOOL ownFileHas(NSString *line) { return ownFileBegins(line, YES); }

static void addLine(void *context, const char *key, const char *value) {
    [(__bridge NSMutableArray *)context addObject:[NSString stringWithFormat:@"%s = %@", key, @(value)]];
}

// The tweak writes the layout it plays by into its log whenever the menu is closed. Is it the
// one the menu shows?
static void checkLayoutInLog(NSString *expected, NSString *when) {
    static NSString *const kMark = @"core: controls, where they differ from the defaults: ";
    NSString *log = besideTweak(@"SCTweak.log");
    NSRange last = [log rangeOfString:kMark options:NSBackwardsSearch];
    NSString *said = last.location == NSNotFound ? @"(nothing)" : [[log substringFromIndex:NSMaxRange(last)] componentsSeparatedByString:@"\n"].firstObject;
    NSMutableArray<NSString *> *shown = [NSMutableArray array];
    onMain(^{
        // The tweak's own copies of these classes have other names; only their methods are used here.
        SCEditor *editor = [((UIButton *)inOverlay(@"sctweak.button")).allTargets.anyObject valueForKey:@"editor"];
        SCLayoutWrite(editor.settings.layout, addLine, (__bridge void *)shown);
    });
    check([said isEqualToString:[shown componentsJoinedByString:@"; "]] && [said containsString:expected],
          [NSString stringWithFormat:@"%@ the tweak plays by the layout the menu shows (%@)", when, said]);
}

static BOOL gameIsKey(void) {
    __block BOOL key;
    onMain(^{ key = !overlayWindow().isKeyWindow && overlayWindow().windowScene.keyWindow != nil; });
    return key;
}

// How often each button goes down in two seconds; A is tapped four times by the pattern.
static NSArray<NSNumber *> *pressesInTwoSeconds(void) {
    __block NSInteger a, b, x;
    onMain(^{ a = gA; b = gB; x = gX; });
    usleep(2000000);
    __block NSArray<NSNumber *> *result;
    onMain(^{ result = @[@(gA - a), @(gB - b), @(gX - x)]; });
    return result;
}

static BOOL only(NSArray<NSNumber *> *presses, NSUInteger which) {
    for (NSUInteger i = 0; i < 3; i++) if (i == which ? presses[i].integerValue < 3 : presses[i].integerValue != 0) return NO;
    return YES;
}

@interface SCWalkPan : UIPanGestureRecognizer
@property (nonatomic) UIGestureRecognizerState now;
@property (nonatomic) CGPoint by;
@end
@implementation SCWalkPan
- (UIGestureRecognizerState)state { return _now; }
- (CGPoint)translationInView:(UIView *)view { return _by; }
- (void)setTranslation:(CGPoint)translation inView:(UIView *)view {}
@end

static void drag(UIButton *button, CGPoint by) {
    onMain(^{
        id overlay = button.allTargets.anyObject;
        SCWalkPan *pan = [SCWalkPan new];
        const UIGestureRecognizerState states[] = { UIGestureRecognizerStateBegan, UIGestureRecognizerStateChanged, UIGestureRecognizerStateEnded };
        for (int i = 0; i < 3; i++) {
            pan.now = states[i];
            pan.by = i == 1 ? by : CGPointZero;
            ((void (*)(id, SEL, id))objc_msgSend)(overlay, NSSelectorFromString(@"dragged:"), pan);
        }
    });
    usleep(400000);
}

void walkOverlay(void) {
    if (!waitUntil(15, ^BOOL { UIView *button = inOverlay(@"sctweak.button"); return button && !button.hidden; })) {
        problem(@"overlay", @"the button did not appear within 15 s");
        return;
    }
    __block UIButton *button;
    __block BOOL ok;
    onMain(^{
        button = (UIButton *)inOverlay(@"sctweak.button");
        UIWindow *own = overlayWindow();
        // What older games go through to find "the" window (deprecated, and still used).
        NSArray<UIWindow *> *windows = [[UIApplication sharedApplication] valueForKey:@"windows"];
        check(windows.count && ![windows containsObject:own], @"the menu's window is not among the app's windows");
        check(!own.isKeyWindow && own.windowScene.keyWindow, @"the app's window is still the key window");
        CGRect at = [button convertRect:button.bounds toView:own];
        check(CGRectGetMinX(at) >= 6 && CGRectGetMinX(at) < 60 && fabs(CGRectGetMidY(at) - own.bounds.size.height / 2) < 30,
              @"the button is where the app's own file says: at the left, half way down");

        // The game: it looks at the buttons it knows.
        GCExtendedGamepad *pad = GCController.current.extendedGamepad;
        check(pad != nil, @"the app has a controller");
        pad.buttonA.valueChangedHandler = ^(GCControllerButtonInput *input, float value, BOOL pressed) { if (pressed) gA++; };
        pad.buttonB.valueChangedHandler = ^(GCControllerButtonInput *input, float value, BOOL pressed) { if (pressed) gB++; };
        pad.buttonX.valueChangedHandler = ^(GCControllerButtonInput *input, float value, BOOL pressed) { if (pressed) gX++; };
    });
    check(waitUntil(5, ^BOOL { return [button.accessibilityValue isEqualToString:SCText(@"电量 76%", @"Battery 76%")]; }), @"the button says how full the battery is");
    check(only(pressesInTwoSeconds(), 0), @"the game sees A tapped");

    // Another button for A, while the game runs.
    if (!tapButton(@"sctweak.button")) return;
    onMain(^{ ok = inOverlay(@"sctweak.panel") != nil && button.hidden && [NSStringFromClass([pages().topViewController class]) hasSuffix:@"HomePage"]; });
    if (!check(ok, @"a tap opens the menu in place of the button")) return;
    check(gameIsKey(), @"the app's window stays the key window while the menu is open");
    onMain(^{ ok = [inOverlay(@"sctweak.battery").accessibilityLabel isEqualToString:SCText(@"手柄已连接，电量 76%", @"Controller Connected, Battery 76%")]; });
    check(ok, @"the menu says how full the battery is");
    check(only(pressesInTwoSeconds(), 0), @"the game goes on seeing the controller while the menu is open");
    tapRow(@"page.buttons");
    tapRow(@"mapA");
    tapButton(@"target.b");
    check(only(pressesInTwoSeconds(), 1), @"A mapped to B: the game sees B tapped, and A no more");
    check(ownFileHas(@"mapA = b") && ownFileHas(@"layout = full"), @"the change is in this app's file");
    check(ownFileHas(@"gcMinPress = 0.06"), @"and a line written there by hand is still there");
    check(ownFileHas(@"overlayPosition = left 0.50"), @"as is the button's place");

    // Typing takes the keyboard, and gives it back.
    if (check(askForName(@"mapA"), @"the gear offers to give the command a name")) {
        onMain(^{
            ok = overlayWindow().isKeyWindow;
            ((UIAlertController *)pages().presentedViewController).textFields.firstObject.text = @"跳 = 跑;";
        });
        check(ok, @"the menu's window is the key window while a name is typed");
        answer(SCText(@"好", @"OK"));
        check(gameIsKey(), @"and the app's window is again afterwards");
        check(ownFileHas(@"mapA = press(name=跳%20%3D%20跑%3B): b"), @"the name is in the file, its signs written so that they cannot be mistaken");
        askForName(@"mapA");
        onMain(^{
            ok = overlayWindow().isKeyWindow;
            id overlay = button.allTargets.anyObject;
            object_setIvar(overlay, class_getInstanceVariable([overlay class], "_keyBefore"), nil);
        });
        answer(SCText(@"取消", @"Cancel"));
        check(ok && gameIsKey(), @"when the window that had the keyboard is gone by then, another one of the app's gets it");
    }
    onMain(^{
        UIViewController *root = overlayWindow().rootViewController, *selfish = [SCWalkSelfish new];
        Method game = class_getInstanceMethod([root class], NSSelectorFromString(@"game"));
        IMP usual = method_setImplementation(game, imp_implementationWithBlock(^UIViewController *(id me) { return selfish; }));
        ok = root.prefersStatusBarHidden && root.preferredStatusBarStyle == UIStatusBarStyleLightContent && root.prefersHomeIndicatorAutoHidden &&
             root.preferredScreenEdgesDeferringSystemGestures == UIRectEdgeBottom && root.prefersPointerLocked;
        method_setImplementation(game, usual);
    });
    check(ok, @"a game's controller that names itself as the one to ask is asked once");

    // The way back out, and on to another place on the screen.
    onMain(^{
        UIBarButtonItem *close = pages().topViewController.navigationItem.rightBarButtonItem;
        ok = [close.accessibilityIdentifier isEqualToString:@"sctweak.close"];
        if (ok) [[UIApplication sharedApplication] sendAction:close.action to:close.target from:close forEvent:nil];
    });
    check(ok, @"every page can be closed");
    usleep(400000);
    onMain(^{ ok = inOverlay(@"sctweak.panel") == nil && !button.hidden; });
    check(ok, @"closed, the menu is gone and the button is back");
    checkLayoutInLog(@"mapA = press(name=跳%20%3D%20跑%3B): b; mapY = lb | long(time=500): rb", @"after a change");
    drag(button, CGPointMake(2000, 100));
    __block double height;
    onMain(^{
        UIWindow *own = overlayWindow();
        CGPoint at = [button.superview convertPoint:button.center toView:own];
        ok = own.bounds.size.width - at.x < 60;
        height = at.y - own.bounds.size.height / 2;
    });
    check(ok && fabs(height - 100) < 30, @"dragged to the right, the button stays at that edge and at that height");
    check(ownFileBegins(@"overlayPosition = right 0.6", NO), @"which is in the file as well");
    drag(button, CGPointMake(0, 5000));
    onMain(^{
        UIWindow *own = overlayWindow();
        ok = CGRectContainsRect(UIEdgeInsetsInsetRect(own.bounds, own.safeAreaInsets), [button convertRect:button.bounds toView:own]);
    });
    check(ok, @"dragged far beyond the screen, it is still on it");

    // Settings brought along on the clipboard.
    tapButton(@"sctweak.button");
    onMain(^{
        ok = [pages().topViewController.title isEqualToString:SCText(@"按键", @"Buttons")];
        CGRect panel = [inOverlay(@"sctweak.panel") convertRect:inOverlay(@"sctweak.panel").bounds toView:overlayWindow()];
        ok = ok && CGRectGetMinX(panel) > overlayWindow().bounds.size.width / 2;
    });
    check(ok, @"opened again, the menu is at the button's side and on the page it was left on");
    onMain(^{ [pages() popToRootViewControllerAnimated:NO]; });
    settle();
    tapRow(@"copy");
    onMain(^{ ok = [[UIPasteboard generalPasteboard].string containsString:@"mapA = press(name="]; });
    check(ok, @"the settings can be copied");
    answer(SCText(@"好", @"OK"));
    onMain(^{ [UIPasteboard generalPasteboard].string = @"the shopping list"; });
    tapRow(@"paste");
    onMain(^{ ok = [((UIAlertController *)pages().presentedViewController).title isEqualToString:SCText(@"剪贴板里没有手柄设置", @"No Controller Settings on the Clipboard")]; });
    check(ok, @"a text that is something else is not taken for settings");
    answer(SCText(@"好", @"OK"));
    onMain(^{ [UIPasteboard generalPasteboard].string = @"# SCTweak\nlayout = full\nmapA = x\nnonsense = 1\n"; });
    tapRow(@"paste");
    answer(SCText(@"使用", @"Use"));
    check(only(pressesInTwoSeconds(), 2), @"pasted settings hold at once: the game sees X tapped");
    check(ownFileHas(@"mapA = x") && ownFileHas(@"gcMinPress = 0.06"), @"and are in the file, beside the line written by hand");

    // Nothing may lock the player out of the menu.
    onMain(^{ [UIPasteboard generalPasteboard].string = @"overlay = off\nmapA = b\n"; });
    tapRow(@"paste");
    answer(SCText(@"使用", @"Use"));
    check(ownFileHas(@"mapA = b") && ![ownFile() containsString:@"overlay = "], @"settings that switch the menu off are taken without that");
    onMain(^{ [UIPasteboard generalPasteboard].string = @"overlay = qam\nmapQAM = steam\n"; });
    tapRow(@"paste");
    answer(SCText(@"使用", @"Use"));
    check(ownFileHas(@"overlay = qam") && ownFileHas(@"mapQAM = steam"), @"the menu is left to the \"…\" button, which does something else");
    onMain(^{ ((void (*)(id, SEL))objc_msgSend)(button.allTargets.anyObject, NSSelectorFromString(@"close")); });
    usleep(2500000);
    onMain(^{ ok = !button.hidden && !overlayWindow().hidden; });
    check(ok, @"so the button on the screen stays");
    tapButton(@"sctweak.button");

    // Another language, from one moment to the next, and nothing but the player changes it.
    BOOL english = SCLanguageNow() == SCLanguageEnglish;
    tapRow(@"language");
    onMain(^{
        NSArray<SCRow *> *rows = [(SCFormController *)pages().topViewController buildSections].firstObject.rows;
        ok = rows.count == 3;
        if (ok) rows[english ? 1 : 2].action(pages().view);
    });
    check(ok, @"there are three languages to choose from");
    usleep(700000);
    SCLanguageChoose(english ? @"zh" : @"en");
    BOOL (^speaks)(void) = ^BOOL {
        return [pages().topViewController.title isEqualToString:SCText(@"手柄映射", @"Controller Layout")] &&
               [inOverlay(@"sctweak.battery").accessibilityLabel hasPrefix:SCText(@"手柄已连接", @"Controller Connected")] &&
               [button.accessibilityLabel isEqualToString:SCText(@"手柄菜单", @"Controller menu")];
    };
    check(waitUntil(1, speaks), @"the menu speaks the other language at once");
    check(ownFileHas(english ? @"language = zh" : @"language = en"), @"which is in the file as well");
    onMain(^{ [UIPasteboard generalPasteboard].string = english ? @"language = en\nmapA = b\n" : @"language = zh\nmapA = b\n"; });
    tapRow(@"paste");
    answer(SCText(@"使用", @"Use"));
    check(ownFileHas(@"mapA = b") && ownFileHas(english ? @"language = zh" : @"language = en") && waitUntil(1, speaks), @"pasted settings leave the language as it is");

    // And back to what the tweak itself says.
    tapRow(@"forget");
    answer(SCText(@"清除", @"Clear"));
    SCLanguageChoose(english ? @"en" : @"zh");
    check(waitUntil(1, speaks), @"without this app's own settings it speaks the language the tweak was given");
    check(only(pressesInTwoSeconds(), 0), @"without this app's own settings the game sees A again");
    onMain(^{ ok = rowNamed(@"forget") == nil; });
    usleep(1500000);
    NSString *left = ownFile();
    check(ok && ![left containsString:@"mapA"] && ![left containsString:@"gcMinPress"] && [left containsString:@"overlayPosition"],
          @"nothing of them is left in the file but the button's place");

    // Without the button on the screen.
    tapRow(@"options.0");
    tapRow(@"overlay");
    onMain(^{
        NSArray<SCRow *> *rows = [(SCFormController *)pages().topViewController buildSections].firstObject.rows;
        ok = rows.count == 2 && [rows[1].title isEqualToString:SCText(@"只用“…”键", @"Only the “…” Button")];
        if (ok) rows[1].action(pages().view);
    });
    check(ok, @"the menu can be left to the \"…\" button, but not be switched off from inside");
    usleep(700000);
    onMain(^{ ((void (*)(id, SEL))objc_msgSend)(button.allTargets.anyObject, NSSelectorFromString(@"close")); });
    check(waitUntil(6, ^BOOL { return button.hidden && overlayWindow().hidden; }), @"then nothing of it is on the screen, not even a window");
    checkLayoutInLog(@"rightPadFloating", @"back to what the files below say,");
}
