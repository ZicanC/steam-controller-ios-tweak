// editor_walk — opens every page of the editor in the simulator and looks it over.
//
// Part of a library that scripts/sim_test.sh injects into the test app. It walks through all
// pages with many different layouts, uses every switch and slider on them, opens everything
// that can be opened, and reports what is wrong: a page that throws, a text that is cut off
// or missing, a control that sticks out, a row that leads nowhere, a page that jumps.
//
//   SCWALK=editor               walk (without it the library does nothing)
//   SCWALK=overlay              use the floating menu instead: overlay_walk.m
//   SCWALK_GAME=1               the copy of the editor that is in the tweak, for its floating menu
//   SCWALK_LANGUAGE=en          in this language (zh or en)
//   SCWALK_WIDTH=400            how wide the pages are
//   SCWALK_DARK=1               in dark colours
//   SCWALK_TEXT=<category>      text size, such as UICTContentSizeCategoryAccessibilityL
//   SCWALK_PICTURES=1           keep a picture of every page
//
// The report is Documents/editor_walk/report.json. The classes are looked up by name, so that
// one library serves both copies; the headers only say what they answer to.

#import "walk.h"

#import "SCCommandPages.h"
#import "SCEditor.h"
#import "SCLanguage.h"
#include "SCLayout.h"

static BOOL gGame, gKeepPictures;
static CGFloat gWidth = 400;
static NSString *gFolder;
static NSMutableArray<NSString *> *gProblems, *gPassed;
static NSMutableDictionary<NSString *, NSNumber *> *gPages;
static NSMutableSet<NSString *> *gSeen;
static NSInteger gControls, gPictures, gScrolled;
static NSString *gWhere = @"start";     // for a crash
static NSDate *gStarted;

static UIWindow *gWindow;
static UIView *gBox;
static UINavigationController *gNav;
static SCTweakSettings *gSettings;

static NSString *environment(NSString *name) { return [NSProcessInfo processInfo].environment[name]; }

void onMain(dispatch_block_t block) { dispatch_sync(dispatch_get_main_queue(), block); }

void settle(void) {
    usleep(15000);
    onMain(^{});
}

void passed(NSString *text) { @synchronized (gProblems) { [gPassed addObject:text]; } }

void problem(NSString *path, NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSString *line = [NSString stringWithFormat:@"%@: %@", path, text];
    @synchronized (gProblems) { if (![gProblems containsObject:line]) [gProblems addObject:line]; }
}

#pragma mark - What a page looks like

static UIScrollView *scrollIn(UIView *view) {
    if ([view isKindOfClass:[UIScrollView class]]) return (UIScrollView *)view;
    for (UIView *child in view.subviews) {
        UIScrollView *found = scrollIn(child);
        if (found) return found;
    }
    return nil;
}

static NSString *const kNameGiven = @"换弹";        // by the player, in whatever language

// In both languages: names of things, and the row where the language is chosen.
static void checkLanguage(NSString *text, NSString *path) {
    static NSRegularExpression *chinese, *english;
    if (!chinese) {
        chinese = [NSRegularExpression regularExpressionWithPattern:@"[\\u3000-\\u303f\\u4e00-\\u9fff\\uff00-\\uffef]" options:0 error:nil];
        english = [NSRegularExpression regularExpressionWithPattern:@"\\b[A-Za-z]{4,}\\b" options:0 error:nil];
    }
    if (!text.length || [text containsString:@"语言"] || [text containsString:@"中文"]) return;
    BOOL inEnglish = SCLanguageNow() == SCLanguageEnglish;
    for (NSString *name in inEnglish ? @[kNameGiven] : @[@"Steam", @"Controller", @"Xbox", @"Elite", @"DualSense", @"LiveContainer", @"SCTweak", @"English", @"Joy-Con", @"ABXY", @"iPad", @"View", @"Menu"]) {
        text = [text stringByReplacingOccurrencesOfString:name withString:@""];
    }
    if ([(inEnglish ? chinese : english) firstMatchInString:text options:0 range:NSMakeRange(0, text.length)]) problem(path, @"in the other language: \"%@\"", text);
}

// The system gives its symbols and its own parts names in its own language.
static BOOL namedBySystem(UIView *view) {
    return [view isKindOfClass:[UIImageView class]] || [view isKindOfClass:[UIToolbar class]] || [view isKindOfClass:[UINavigationBar class]] ||
           [NSStringFromClass([view class]) hasPrefix:@"_"];
}

static void check(UIView *view, UIView *page, NSString *path) {
    if (view.hidden || view.alpha < 0.01 || view.bounds.size.width == 0) return;
    if (!namedBySystem(view)) checkLanguage(view.accessibilityLabel, [NSString stringWithFormat:@"%@ (%@)", path, NSStringFromClass([view class])]);
    CGRect at = [view convertRect:view.bounds toView:page];
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        NSString *text = label.text;
        if (text.length) {
            checkLanguage(text, path);
            if ([text containsString:@"(null)"] || [text containsString:@"?"]) problem(path, @"a name is missing: \"%@\"", text);
            if ([view.superview isKindOfClass:[UIButton class]] && label.bounds.size.height > view.superview.bounds.size.height + 1) {
                problem(path, @"does not fit on its button: \"%@\"", text);
            }
            CGSize need = [label sizeThatFits:CGSizeMake(label.bounds.size.width, CGFLOAT_MAX)];
            if (need.height > label.bounds.size.height + 2 || (label.numberOfLines == 1 && need.width > label.bounds.size.width + 2)) {
                problem(path, @"cut off: \"%@\" needs %.0f x %.0f and has %.0f x %.0f", text, need.width, need.height, label.bounds.size.width, label.bounds.size.height);
            }
        }
    }
    if ([view isKindOfClass:[UIControl class]] || [view isKindOfClass:[UILabel class]]) {
        if (CGRectGetMinX(at) < -1 || CGRectGetMaxX(at) > page.bounds.size.width + 1) {
            problem(path, @"sticks out: %@ %@", NSStringFromClass([view class]), NSStringFromCGRect(at));
        }
    }
    if ([view isKindOfClass:[UIButton class]] && !view.accessibilityLabel.length) problem(path, @"a button without a name for VoiceOver at %@", NSStringFromCGRect(at));
    for (UIView *child in view.subviews) check(child, page, path);
}

static NSArray<NSNumber *> *heightsOf(UITableView *table);
static NSArray<SCRow *> *rowsOf(SCFormController *page);

// A view of the page's own is as high as the page wants it, however often it was loaded.
static void checkViews(SCFormController *page, NSString *path) {
    for (SCRow *row in rowsOf(page)) {
        // Some of the system's controls draw a little beyond the size they are given.
        CGFloat height = [row.view alignmentRectForFrame:row.view.frame].size.height;
        if (row.view.window && fabs(height - row.viewHeight) > 1) problem(path, @"a %@ is %.0f high instead of %.0f", NSStringFromClass([row.view class]), height, row.viewHeight);
    }
}

static void lookAt(UIViewController *page, NSString *path) {
    gWhere = path;
    settle();
    onMain(^{
        NSString *kind = NSStringFromClass([page class]);
        gPages[kind] = @(gPages[kind].integerValue + 1);
        if (!page.title.length) problem(path, @"the page has no title");
        checkLanguage(page.title, path);
        // As tall as what is on it, so that every row is there to be looked at.
        UIScrollView *scroll = scrollIn(page.view);
        for (int round = 0; round < 3; round++) {
            UIEdgeInsets insets = scroll.adjustedContentInset;
            gBox.frame = CGRectMake(0, 0, gWidth, MIN(MAX(scroll.contentSize.height + insets.top + insets.bottom, 300), 8000));
            [gBox layoutIfNeeded];
        }
        scroll.contentOffset = CGPointMake(0, -scroll.adjustedContentInset.top);
        [gBox layoutIfNeeded];
    });
    settle();
    onMain(^{
        if ([page respondsToSelector:@selector(reload)]) {
            UITableView *table = ((SCFormController *)page).tableView;
            NSArray<NSNumber *> *before = heightsOf(table);
            [(SCFormController *)page reload];
            [gBox layoutIfNeeded];
            NSArray<NSNumber *> *after = heightsOf(table);
            if (![after isEqualToArray:before]) problem(path, @"the rows are %@ high and %@ after another load", [before componentsJoinedByString:@" "], [after componentsJoinedByString:@" "]);
            checkViews((SCFormController *)page, path);
        }
        check(page.view, page.view, path);
        if (gKeepPictures) {
            UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
            format.scale = 1;
            UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:gBox.bounds format:format];
            NSData *png = [renderer PNGDataWithActions:^(UIGraphicsImageRendererContext *context) { [gBox drawViewHierarchyInRect:gBox.bounds afterScreenUpdates:YES]; }];
            NSString *safe = [[path stringByReplacingOccurrencesOfString:@"/" withString:@"-"] stringByReplacingOccurrencesOfString:@" " withString:@""];
            NSString *name = [NSString stringWithFormat:@"%03ld %@.png", (long)++gPictures, safe.length > 70 ? [safe substringFromIndex:safe.length - 70] : safe];
            [png writeToFile:[gFolder stringByAppendingPathComponent:name] atomically:YES];
        }
        gBox.frame = CGRectMake(0, 0, gWidth, 800);
    });
}

#pragma mark - What is on it

static BOOL ends(UIViewController *page, NSString *suffix) { return [NSStringFromClass([page class]) hasSuffix:suffix]; }

static NSArray<SCRow *> *rowsOf(SCFormController *page) {
    NSMutableArray<SCRow *> *rows = [NSMutableArray array];
    for (SCFormSection *section in [page buildSections]) [rows addObjectsFromArray:section.rows];
    return rows;
}

// Everything that is shown on the page, and what the pages behind it depend on. Many layouts
// have most pages in common; the same page need not be looked over twice.
static NSString *contentOf(SCFormController *page) {
    NSMutableString *content = [NSMutableString stringWithFormat:@"%@ %@", NSStringFromClass([page class]), page.title];
    BOOL home = ends(page, @"HomePage"), sources = ends(page, @"SourcesPage");
    NSArray<NSString *> *lines = [gSettings.configurationText componentsSeparatedByString:@"\n"];
    for (SCFormSection *section in [page buildSections]) {
        [content appendFormat:@"\n%@ %@", section.header, section.footer];
        for (SCRow *row in section.rows) {
            [content appendFormat:@"\n%@|%@|%@|%g %g %g|%d%d%d%d%d|%g", row.title, row.value, row.detail, row.number, row.minimum, row.maximum,
                                  row.on, row.checked, row.changed, row.dimmed, row.gearMenu || row.gearAction, row.viewHeight];
            if (sources && row.identifier.length) for (NSString *line in lines) if ([line hasPrefix:row.identifier]) [content appendString:line];
        }
    }
    if (home) [content appendString:gSettings.configurationText];
    return content;
}

static NSArray<NSNumber *> *heightsOf(UITableView *table) {
    NSMutableArray<NSNumber *> *heights = [NSMutableArray array];
    for (NSInteger s = 0; s < table.numberOfSections; s++) {
        for (NSInteger r = 0; r < [table numberOfRowsInSection:s]; r++) [heights addObject:@(round([table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:r inSection:s]].size.height))];
    }
    return heights;
}

// Every change loads the page again. Nothing may move by that, wherever it is scrolled to.
static void checkReload(SCFormController *page, NSString *path) {
    onMain(^{
        UITableView *table = page.tableView;
        gBox.frame = CGRectMake(0, 0, gWidth, 600);
        [gBox layoutIfNeeded];
        [page reload];
        [gBox layoutIfNeeded];
        CGFloat top = -table.adjustedContentInset.top;
        for (CGFloat y = top; ; y += 250) {         // as a thumb would: every row is seen on the way
            CGFloat end = MAX(table.contentSize.height + table.adjustedContentInset.bottom - table.bounds.size.height, top);
            table.contentOffset = CGPointMake(0, MIN(y, end));
            [table layoutIfNeeded];
            if (y >= end) break;
        }
        gScrolled += table.contentOffset.y > top + 100;
        UITableViewCell *cell = table.visibleCells.lastObject;
        NSIndexPath *at = cell ? [table indexPathForCell:cell] : nil;
        if (!at) return;
        CGFloat before = [table rectForRowAtIndexPath:at].origin.y - table.contentOffset.y;
        [page reload];
        [gBox layoutIfNeeded];
        CGFloat after = [table rectForRowAtIndexPath:at].origin.y - table.contentOffset.y;
        if (fabs(after - before) > 1) problem(path, @"scrolled to the end, it jumps by %.0f when it is loaded again", after - before);
    });
}

static void useControls(SCRow *row, NSString *path) {
    if (row.toggled) {
        gControls++;
        row.toggled(!row.on);
        row.toggled(row.on);
    }
    if (row.slid) {
        gControls++;
        if (!(row.minimum < row.maximum) || row.typedMinimum > row.minimum || row.typedMaximum < row.maximum ||
            row.number < row.typedMinimum - 1e-9 || row.number > row.typedMaximum + 1e-9) {
            problem(path, @"\"%@\" is %g, from %g to %g", row.title, row.number, row.typedMinimum, row.typedMaximum);
        }
        for (NSNumber *n in @[@(row.minimum), @(row.maximum), @(row.number)]) if (!row.text(n.doubleValue).length) problem(path, @"\"%@\" shows nothing for %@", row.title, n);
        row.slid(row.minimum, NO);
        row.slid(row.maximum, NO);
        row.slid(row.number, YES);
    }
}

// What on the row opens a page: the row itself, its gear, and the items of the gear's menu
// that end in "…". The name is asked for in a dialog, which is none.
static NSArray<dispatch_block_t> *doorsOf(SCRow *row, UIView *view) {
    NSMutableArray<dispatch_block_t> *doors = [NSMutableArray array];
    if (row.action && !row.buttonLike && !row.destructive && !row.placeholder) [doors addObject:^{ row.action(view); }];
    else if (row.action && [row.value isEqualToString:SCText(@"添加指令", @"Add Command")]) [doors addObject:^{ row.action(view); }];
    if (row.gearAction) [doors addObject:^{ row.gearAction(view); }];
    for (UIMenuElement *part in row.gearMenu.children) {
        if (![part isKindOfClass:[UIMenu class]]) continue;
        for (UIMenuElement *item in ((UIMenu *)part).children) {
            if (![item isKindOfClass:[UIAction class]] || ![item.title hasSuffix:@"…"] || [item.title isEqualToString:SCText(@"命名…", @"Rename…")]) continue;
            UIAction *action = (UIAction *)item;
            if (action.attributes & UIMenuElementAttributesDisabled) continue;
            if (@available(iOS 16.0, *)) [doors addObject:^{ [action performWithSender:nil target:nil]; }];
        }
    }
    return doors;
}

static void visit(UIViewController *page, NSString *path, int depth) {
    if (![page respondsToSelector:@selector(buildSections)]) {      // the picture of a controller
        lookAt(page, path);
        return;
    }
    SCFormController *form = (SCFormController *)page;
    __block BOOL seen;
    onMain(^{
        NSString *content = contentOf(form);
        seen = [gSeen containsObject:content];
        [gSeen addObject:content];
    });
    if (seen) return;
    lookAt(page, path);
    checkReload(form, path);
    __block NSUInteger count = 0;
    __block NSString *before;
    onMain(^{
        NSArray<SCRow *> *rows = rowsOf(form);
        count = rows.count;
        before = gSettings.configurationText;
        if (ends(page, @"ChoicePage")) {
            NSUInteger checked = [rows indexesOfObjectsPassingTest:^BOOL(SCRow *row, NSUInteger i, BOOL *stop) { return row.checked; }].count;
            if (checked != 1) problem(path, @"%lu of %lu choices are marked", (unsigned long)checked, (unsigned long)rows.count);
        }
    });
    if (ends(page, @"ChoicePage") || ends(page, @"TemplatesPage") || depth == 0) return;
    for (NSUInteger i = 0; i < count; i++) {
        __block NSArray<dispatch_block_t> *doors = @[];
        __block NSString *name = @"", *value = @"";
        onMain(^{
            NSArray<SCRow *> *rows = rowsOf(form);
            if (i >= rows.count) return;
            name = rows[i].title ?: @"(picture)";
            value = rows[i].value ?: @"";
            gWhere = [NSString stringWithFormat:@"%@, \"%@\"", path, name];
            useControls(rows[i], path);
            [gSettings resetToDefaults];
            [gSettings applyConfigurationText:before problems:nil];
            [form reload];
            doors = doorsOf(rowsOf(form)[i], form.view);
        });
        for (dispatch_block_t door in doors) {
            __block UIViewController *next;
            onMain(door);
            settle();
            onMain(^{ next = gNav.topViewController; });
            if (next == page) {
                __block BOOL asked;
                onMain(^{
                    asked = gNav.presentedViewController != nil;
                    [gNav dismissViewControllerAnimated:NO completion:nil];
                });
                if (!asked) problem(path, @"\"%@\" leads nowhere", name);
                settle();
                continue;
            }
            // A picture of a controller says for itself only which input it is about.
            NSString *key = ends(next, @"TargetsPage") ? [NSString stringWithFormat:@"%@ %@", next.title, value] : nil;
            if (!key || ![gSeen containsObject:key]) {
                if (key) [gSeen addObject:key];
                visit(next, [NSString stringWithFormat:@"%@ > %@", path, next.title], depth - 1);
            }
            onMain(^{ [gNav popToViewController:page animated:NO]; });
            settle();
        }
    }
    onMain(^{ if (![gSettings.configurationText isEqualToString:before]) problem(path, @"looking at the page changed the settings"); });
}

#pragma mark - Taking commands away

// Opens what a row of the page leads to, or does what an item of its gear's menu does.
static BOOL enter(NSString *name, NSString *item) {
    __block BOOL found = NO;
    onMain(^{
        for (SCRow *row in rowsOf((SCFormController *)gNav.topViewController)) {
            if (![row.identifier isEqualToString:name] && ![row.title isEqualToString:name]) continue;
            if (!item) {
                found = row.action != nil;
                if (found) row.action(gNav.topViewController.view);
                return;
            }
            for (UIMenuElement *part in row.gearMenu.children) {
                if (![part isKindOfClass:[UIMenu class]]) continue;
                for (UIMenuElement *each in ((UIMenu *)part).children) {
                    if (![each isKindOfClass:[UIAction class]] || ![each.title isEqualToString:item]) continue;
                    found = YES;
                    if (@available(iOS 16.0, *)) [(UIAction *)each performWithSender:nil target:nil];
                    return;
                }
            }
        }
    });
    settle();
    return found;
}

static UIButton *buttonTitled(UIView *view, NSString *title) {
    if ([view isKindOfClass:[UIButton class]] && [[(UIButton *)view titleForState:UIControlStateNormal] isEqualToString:title]) return (UIButton *)view;
    for (UIView *child in view.subviews) {
        UIButton *found = buttonTitled(child, title);
        if (found) return found;
    }
    return nil;
}

// A page about a command knows it by its place in the list, which is the next one's when the
// command is taken away. No such page may be left, on top or on the way back.
static void checkRemoval(SCFormController *(^homeWith)(NSString *text)) {
    NSString *remove = SCText(@"移除这个指令", @"Remove This Command");
    NSString *three = @"mapL4 = a | long: b | double: y";
    NSString *settings = SCText(@"mapL4>设置…", @"mapL4>Settings…"), *timing = SCText(@"mapL4>看按下时的效果…", @"mapL4>Show It Over Time…");
    NSString *overTime = SCText(@"看按下时的效果", @"Show It Over Time"), *presses = SCText(@"按什么", @"Presses");
    // The way there, the page it has to end on (counted from the first), and what is left.
    NSArray<NSArray *> *ways = @[
        @[@[@"page.buttons", @"mapL4.1"], @1, @"a | double: y"],
        @[@[@"page.buttons", settings], @1, @"long: b | double: y"],
        @[@[@"page.buttons", settings, presses], @1, @"long: b | double: y"],
        @[@[@"page.buttons", timing, @"B"], @2, @"a | double: y"],
        @[@[@"page.buttons", timing, @"B", presses], @2, @"a | double: y"],
        @[@[@"page.buttons", settings, overTime, @"Y"], @1, @"a | long: b"],
        @[@[@"page.buttons", settings, overTime, @"Y", presses], @1, @"a | long: b"],
    ];
    for (NSArray *way in ways) {
        NSString *path = [NSString stringWithFormat:@"remove: %@", [way[0] componentsJoinedByString:@" > "]];
        gWhere = path;
        homeWith(three);
        BOOL there = YES;
        for (NSString *step in way[0]) {
            NSArray<NSString *> *parts = [step componentsSeparatedByString:@">"];
            there = there && enter(parts[0], parts.count > 1 ? parts[1] : nil);
        }
        __block UIViewController *expected = nil;
        onMain(^{
            expected = gNav.viewControllers[[way[1] unsignedIntegerValue]];
            UIViewController *page = gNav.topViewController;
            // Tapped twice in a row, as an impatient thumb does.
            if ([page respondsToSelector:@selector(buildSections)]) {
                for (SCRow *row in rowsOf((SCFormController *)page)) if ([row.title isEqualToString:remove]) { row.action(page.view); row.action(page.view); return; }
            }
            UIButton *button = buttonTitled(page.view, remove);
            [button sendActionsForControlEvents:UIControlEventTouchUpInside];
            [button sendActionsForControlEvents:UIControlEventTouchUpInside];
        });
        settle();
        onMain(^{
            UIViewController *top = gNav.topViewController;
            if (!there || top != expected) problem(path, @"%@ and ends on \"%@\" (%@)", there ? @"got there" : @"did not get there", top.title, NSStringFromClass([top class]));
            for (UIViewController *page in gNav.viewControllers) if (ends(page, @"CommandPage")) problem(path, @"a page about a command is still open");
            NSString *line = [NSString stringWithFormat:@"mapL4 = %@", way[2]];
            if (![gSettings.configurationText containsString:[line stringByAppendingString:@"\n"]]) problem(path, @"left is not \"%@\" but %@", line, gSettings.configurationText);
            if (![top respondsToSelector:@selector(reload)]) return;
            // The picture of what they do over time: one lane less now, and then two more.
            [gBox layoutIfNeeded];
            checkViews((SCFormController *)top, path);
            [gSettings applyConfigurationText:@"mapL4 = a | long: b | double: y | start: x" problems:nil];
            [(SCFormController *)top reload];
            [gBox layoutIfNeeded];
            checkViews((SCFormController *)top, [path stringByAppendingString:@", then more"]);
        });
    }
}

#pragma mark - The test app around it

static UIView *viewNamed(UIView *view, NSString *identifier) {
    if ([view.accessibilityIdentifier isEqualToString:identifier]) return view;
    for (UIView *child in view.subviews) {
        UIView *found = viewNamed(child, identifier);
        if (found) return found;
    }
    return nil;
}

static UIViewController *appsScreen(void) {
    for (UIWindow *window in gWindow.windowScene.windows) if (window != gWindow && viewNamed(window, @"showSettings")) return window.rootViewController;
    return nil;
}

static void checkButton(UIView *screen, NSString *identifier, NSString *title) {
    UIButton *button = (UIButton *)viewNamed(screen, identifier);
    NSString *now = [button isKindOfClass:[UIButton class]] ? button.configuration.title : nil;
    if ([now isEqualToString:title]) passed([NSString stringWithFormat:@"the app's button %@ says \"%@\"", identifier, title]);
    else problem(@"the app", @"the button %@ says \"%@\", not \"%@\"", identifier, now, title);
}

static void checkFirstScreen(void) {
    usleep(500000);     // it looks ten times a second
    onMain(^{
        UIView *screen = appsScreen().view;
        checkButton(screen, @"showSettings", SCText(@"按键映射 / 生成插件", @"Controller Layout / Make the Tweak"));
        checkButton(screen, @"testRumble", SCText(@"震动测试", @"Test Rumble"));
        checkButton(screen, @"recenter", SCText(@"陀螺仪圆点回中", @"Recenter the Gyro Dot"));
        for (NSString *button in @[@"showSettings", @"testRumble", @"recenter", @"language"]) check(viewNamed(screen, button), screen, @"the app's first screen");
        // In Chinese it is full of the names of things.
        NSString *seen = ((UILabel *)viewNamed(screen, @"seen")).text;
        if (![seen containsString:SCText(@"最近发生的事", @"EVENTS")]) problem(@"the app", @"what a game sees is not told in the language: %@", seen);
        if (SCLanguageNow() == SCLanguageEnglish) checkLanguage(seen, @"the app's first screen");
    });
}

// The language can be chosen on the app's first screen and in its editor, and each shows what
// was chosen in the other.
static void checkApp(void) {
    static NSString *const kKept = @"SCTweakConfiguration";
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    id before = [defaults objectForKey:kKept];
    BOOL english = SCLanguageNow() == SCLanguageEnglish;
    onMain(^{
        UIMenu *menu = ((UIButton *)viewNamed(appsScreen().view, @"language")).menu;
        if (menu.children.count != 3) { problem(@"the app", @"there are %lu languages to choose from", (unsigned long)menu.children.count); return; }
        if (@available(iOS 16.0, *)) [(UIAction *)menu.children[english ? 2 : 1] performWithSender:nil target:nil];
    });
    checkFirstScreen();
    __block UINavigationController *editor = nil;
    onMain(^{
        [(UIButton *)viewNamed(appsScreen().view, @"showSettings") sendActionsForControlEvents:UIControlEventTouchUpInside];
        editor = (UINavigationController *)appsScreen().presentedViewController;
    });
    if (![editor isKindOfClass:[UINavigationController class]]) { problem(@"the app", @"its editor does not open"); return; }
    usleep(700000);
    for (int round = 0; round < 2; round++) {
        onMain(^{
            SCFormController *home = editor.viewControllers.firstObject;
            NSString *title = SCText(@"手柄映射", @"Controller Layout");
            if ([home.title isEqualToString:title]) passed([NSString stringWithFormat:@"the app's editor is called \"%@\"", title]);
            else problem(@"the app", @"its editor is called \"%@\", not \"%@\"", home.title, title);
            checkButton(editor.view, @"makeDylib", SCText(@"生成 SCTweak.dylib…", @"Make SCTweak.dylib…"));
            check(editor.view, editor.view, @"the app's editor");
            if (round) return;
            for (SCRow *row in rowsOf(home)) if ([row.identifier isEqualToString:@"language"]) row.action(home.view);
        });
        if (round) break;
        usleep(700000);
        onMain(^{
            SCFormController *choices = (SCFormController *)editor.topViewController;
            SCRow *row = ends(choices, @"ChoicePage") ? rowsOf(choices)[english ? 1 : 2] : nil;
            if (row) row.action(choices.view);
            else problem(@"the app", @"the row with the language leads to %@", NSStringFromClass([choices class]));
        });
        SCLanguageChoose(english ? @"zh" : @"en");
        usleep(700000);
    }
    checkFirstScreen();
    onMain(^{
        [editor dismissViewControllerAnimated:NO completion:nil];
        if (before) [defaults setObject:before forKey:kKept];
        else [defaults removeObjectForKey:kKept];
    });
    SCLanguageChoose(english ? @"en" : @"zh");
}

#pragma mark - The walk

@interface SCWalkHost : NSObject <SCEditorHost>
@property (nonatomic) NSInteger changes;
@end

@implementation SCWalkHost
- (void)editorChangedSettings:(BOOL)finished { self.changes++; }
- (BOOL)editorCopyControls:(SCRawState *)state {
    memset(state, 0, sizeof(*state));
    state->lx = 12000; state->ly = 9000; state->rx = -20000; state->ry = 4000;
    state->trigL = 9000; state->trigR = 24000;
    state->buttons = SC_BTN_LPAD_TOUCH | SC_BTN_RPAD_TOUCH;
    state->lpadX = -15000; state->lpadY = 12000; state->rpadX = 21000; state->rpadY = -6000;
    return YES;
}
@end

// Layouts that together show every setting at least once.
static NSArray<NSArray<NSString *> *> *scenarios(void) {
    NSMutableArray<NSArray<NSString *> *> *all = [NSMutableArray arrayWithObject:@[@"default", @""]];
    for (int source = SCSourceDpad; source < SCSourceCount; source++) {
        SCBehavior behaviors[SCBehaviorCount];
        int count = SCSourceBehaviors((SCSource)source, behaviors, SCBehaviorCount);
        for (int i = 0; i < count; i++) {
            if (behaviors[i] == SCSourceDefaultBehavior((SCSource)source)) continue;
            [all addObject:@[[NSString stringWithFormat:@"%s-%s", SCSourceKey((SCSource)source), SCBehaviorName(behaviors[i])],
                             [NSString stringWithFormat:@"%s = %s", SCSourceKey((SCSource)source), SCBehaviorName(behaviors[i])]]];
        }
    }
    [all addObjectsFromArray:@[
        @[@"pads-floating", @"leftPad = floating\nrightPad = floating\nleftPadAntiDeadZone = 3000\nrightPadCurve = custom"],
        @[@"slide-all", @"rightPadEdgeSpin = 40\nrightPadDampening = both\nrightPadCurve = custom\nleftPadLayout = analog"],
        @[@"slide-still", @"rightPadFriction = off\nleftPadLayout = crossGate"],
        @[@"sticks-custom", @"leftStickDeadZoneSource = custom\nleftStickCurve = custom\nleftStickAntiDeadZone = 2000\nrightStickDeadZoneSource = custom\nrightStickDeadZoneShape = square\nrightStickCurve = soft"],
        @[@"sticks-dpad", @"leftStick = dpad\nleftStickLayout = analog\nrightStick = dpad\nrightStickLayout = crossGate"],
        @[@"triggers", @"leftTriggerRepeat = on\nleftTriggerCurve = custom\nleftTriggerStyle = hipNormal\nrightTriggerOutput = off\nmapRTSoft = rb\nmapRTFull = a+x"],
        @[@"options", @"overlay = qam\nidentity = dualsense\ngyroStick = hold\nrumble = 0\npadHaptics = 0"],
    ]];
    return all;
}

static void walk(void) {
    SCWalkHost *host = [SCWalkHost new];
    Class settingsClass = NSClassFromString(gGame ? @"SCTweakSettingsInGame" : @"SCTweakSettings"), editorClass = NSClassFromString(gGame ? @"SCTweakEditor" : @"SCEditor");
    if (!settingsClass || !editorClass) {
        problem(@"start", @"the editor is not in this process");
        return;
    }
    NSMutableArray<NSArray<NSString *> *> *all = [scenarios() mutableCopy];
    // Everything a command can be, one page deeper for each.
    NSString *rich = @"mapL4 = a | long(time=600 haptics=high): b+x | double(repeat interval=80): y | start(toggle): lb"
                      " | release(delay=100 end=200): rb | press(invert interruptable=off cycle name=%E6%8D%A2%E5%BC%B9): up+down+left+right";
    [all addObject:@[@"rich", rich]];
    SCFormController *(^homeWith)(NSString *) = ^(NSString *text) {
        __block SCFormController *home;
        onMain(^{
            gSettings = [settingsClass new];
            NSMutableArray<NSString *> *problems = [NSMutableArray array];
            [gSettings applyConfigurationText:text problems:problems];
            [gSettings setOption:@"language" value:SCText(@"zh", @"en")];
            for (NSString *line in problems) problem(gWhere, @"not understood: %@", line);
            SCEditor *editor = [[editorClass alloc] initWithSettings:gSettings inGame:gGame host:host];
            home = [editor homePage];
            [gNav setViewControllers:@[home] animated:NO];
        });
        settle();
        return home;
    };
    checkRemoval(homeWith);
    for (NSArray<NSString *> *scenario in all) {
        gWhere = scenario[0];
        visit(homeWith(scenario[1]), scenario[0], 5);
    }
    if (host.changes == 0) problem(@"end", @"the host was never told of a change");
    if (!gGame) checkApp();
}

static void finish(BOOL whole) {
    NSDictionary *report = @{ @"finished": @(whole), @"language": SCText(@"zh", @"en"), @"pages": gPages, @"controls": @(gControls), @"scrolled": @(gScrolled), @"problems": gProblems, @"passed": gPassed, @"pictures": @(gPictures),
                              @"seconds": @(round(-gStarted.timeIntervalSinceNow * 10) / 10), @"width": @(gWidth), @"game": @(gGame) };
    NSData *data = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    [data writeToFile:[gFolder stringByAppendingPathComponent:@"report.json"] atomically:YES];
    NSLog(@"editor_walk: %@, %lu problems", whole ? @"finished" : @"ended by an exception", (unsigned long)gProblems.count);
}

// An exception ends the app. What it was is worth more than the crash log.
static void crashed(NSException *e) {
    problem(gWhere, @"exception: %@", e);
    finish(NO);
}

static void start(void) {
    UIWindowScene *scene = (UIWindowScene *)[UIApplication sharedApplication].connectedScenes.anyObject;
    if (![scene isKindOfClass:[UIWindowScene class]]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{ start(); });
        return;
    }
    if ([environment(@"SCWALK") isEqualToString:@"overlay"]) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            gStarted = [NSDate date];
            gWhere = @"overlay";
            walkOverlay();
            finish(YES);
        });
        return;
    }
    [UIView setAnimationsEnabled:NO];
    gWindow = [[UIWindow alloc] initWithWindowScene:scene];
    gWindow.windowLevel = UIWindowLevelNormal + 10;
    gWindow.overrideUserInterfaceStyle = environment(@"SCWALK_DARK") ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
    UIViewController *root = [UIViewController new];
    root.view.backgroundColor = [UIColor systemGrayColor];
    gWindow.rootViewController = root;
    gBox = [[UIView alloc] initWithFrame:CGRectMake(0, 0, gWidth, 800)];
    [root.view addSubview:gBox];
    gNav = [UINavigationController new];
    [root addChildViewController:gNav];
    if (environment(@"SCWALK_TEXT")) {
        [root setOverrideTraitCollection:[UITraitCollection traitCollectionWithPreferredContentSizeCategory:environment(@"SCWALK_TEXT")] forChildViewController:gNav];
    }
    gNav.view.frame = gBox.bounds;
    gNav.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [gBox addSubview:gNav.view];
    [gNav didMoveToParentViewController:root];
    gWindow.hidden = NO;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        gStarted = [NSDate date];
        walk();
        finish(YES);
    });
}

__attribute__((constructor)) static void load(void) {
    if (!environment(@"SCWALK")) return;
    gGame = environment(@"SCWALK_GAME") != nil;
    gKeepPictures = environment(@"SCWALK_PICTURES") != nil;
    SCLanguageChoose(environment(@"SCWALK_LANGUAGE") ?: @"zh");
    if (environment(@"SCWALK_WIDTH").doubleValue >= 200) gWidth = environment(@"SCWALK_WIDTH").doubleValue;
    gProblems = [NSMutableArray array];
    gPassed = [NSMutableArray array];
    gPages = [NSMutableDictionary dictionary];
    gSeen = [NSMutableSet set];
    // Not NSHomeDirectory(): inside LiveContainer that is LiveContainer's own, not the app's.
    gFolder = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"editor_walk"];
    [[NSFileManager defaultManager] removeItemAtPath:gFolder error:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:gFolder withIntermediateDirectories:YES attributes:nil error:nil];
    NSSetUncaughtExceptionHandler(crashed);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ start(); });
}
