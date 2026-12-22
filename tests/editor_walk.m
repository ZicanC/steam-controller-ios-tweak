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
//   SCWALK_ONLY=<text>          only the layouts whose name has this in it, and none of the tests of a kind of its own
//
// The report is Documents/editor_walk/report.json. The classes are looked up by name, so that
// one library serves both copies; the headers only say what they answer to.

#import "walk.h"

#import "SCCommandPages.h"
#import "SCEditor.h"
#import "SCLanguage.h"
#import "SCSetPages.h"
#import "steam_layout.h"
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
static SCEditor *gEditor;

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
    for (NSString *name in inEnglish ? @[kNameGiven] : @[@"Flick Stick", @"Steam", @"Controller", @"Xbox", @"Elite", @"DualSense", @"LiveContainer", @"SCTweak", @"English", @"Joy-Con", @"ABXY", @"iPad", @"View", @"Menu",
                                                                      @"PlayStation", @"Shift", @"userdata", @"remote", @"controller_config", @"Hologram", @"Honk"]) {
        text = [text stringByReplacingOccurrencesOfString:name withString:@""];
    }
    if ([(inEnglish ? chinese : english) firstMatchInString:text options:0 range:NSMakeRange(0, text.length)]) problem(path, @"in the other language: \"%@\"", text);
}

// The system gives its symbols and its own parts names in its own language, and a list without
// rows the name "empty list".
static BOOL namedBySystem(UIView *view) {
    return [view isKindOfClass:[UIImageView class]] || [view isKindOfClass:[UITableView class]] || [view isKindOfClass:[UIToolbar class]] || [view isKindOfClass:[UINavigationBar class]] ||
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

// The bar with the title is the system's, but how long the title is, is not.
static void checkTitle(UIView *view, NSString *title, NSString *path) {
    if ([view isKindOfClass:[UILabel class]] && !view.hidden && [((UILabel *)view).text isEqualToString:title]) {
        CGFloat need = [view sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)].width;
        if (need > view.bounds.size.width + 2) problem(path, @"the title is cut off: \"%@\" needs %.0f and has %.0f", title, need, view.bounds.size.width);
    }
    for (UIView *child in view.subviews) checkTitle(child, title, path);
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
        if (page.navigationItem.titleView) check(page.navigationItem.titleView, gNav.view, path);
        else checkTitle(gNav.navigationBar, page.title, path);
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

// Pages with nothing but choices. Making them is not what the walk is for.
static BOOL isChooser(UIViewController *page) { return ends(page, @"ChoicePage") || ends(page, @"TemplatesPage") || ends(page, @"ControlsPage") || ends(page, @"SwitchesPage"); }

static NSArray<SCRow *> *rowsOf(SCFormController *page) {
    NSMutableArray<SCRow *> *rows = [NSMutableArray array];
    for (SCFormSection *section in [page buildSections]) [rows addObjectsFromArray:section.rows];
    return rows;
}

// Everything that is shown on the page, and what the pages behind it depend on. Many layouts
// have most pages in common; the same page need not be looked over twice.
static NSString *contentOf(SCFormController *page) {
    SCPlace place = ((SCEditorPage *)page).place;
    NSMutableString *content = [NSMutableString stringWithFormat:@"%@ %@ %d.%d", NSStringFromClass([page class]), page.title, place.set, place.layer];
    BOOL whole = ends(page, @"HomePage"), sources = ends(page, @"SourcesPage"), sets = ends(page, @"SetsPage") || ends(page, @"SetPage") || ends(page, @"LayerPage");
    NSArray<NSString *> *lines = [gSettings.configurationText componentsSeparatedByString:@"\n"];
    for (SCFormSection *section in [page buildSections]) {
        [content appendFormat:@"\n%@ %@", section.header, section.footer];
        for (SCRow *row in section.rows) {
            [content appendFormat:@"\n%@|%@|%@|%g %g %g|%d%d%d%d%d|%g", row.title, row.value, row.detail, row.number, row.minimum, row.maximum,
                                  row.on, row.checked, row.changed, row.dimmed, row.gearMenu || row.gearAction, row.viewHeight];
            if (sources && row.identifier.length) for (NSString *line in lines) if ([line containsString:row.identifier]) [content appendString:line];
        }
    }
    for (NSString *line in lines) if (whole || (sets && ([line hasPrefix:@"set"] || [line hasPrefix:@"layer"]))) [content appendString:line];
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

// A button that adds something, and goes on to a page about it.
static BOOL adds(SCRow *row) { return [row.symbol isEqualToString:@"plus"]; }

// What on the row opens a page: the row itself, its gear, and the items of the gear's menu
// that end in "…". The name is asked for in a dialog, which is none.
static NSArray<dispatch_block_t> *doorsOf(SCRow *row, UIView *view) {
    NSMutableArray<dispatch_block_t> *doors = [NSMutableArray array];
    if (row.action && ((!row.buttonLike && !row.destructive && !row.placeholder) || adds(row))) [doors addObject:^{ row.action(view); }];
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

static UIView *viewNamed(UIView *view, NSString *identifier) {
    if ([view.accessibilityIdentifier isEqualToString:identifier]) return view;
    for (UIView *child in view.subviews) {
        UIView *found = viewNamed(child, identifier);
        if (found) return found;
    }
    return nil;
}

static void visit(UIViewController *page, NSString *path, int depth) {
    if (![page respondsToSelector:@selector(buildSections)]) {      // the picture of a controller
        lookAt(page, path);
        if (depth == 0) return;
        __block UIViewController *next;
        onMain(^{ [(UIButton *)viewNamed(page.view, @"target.switches") sendActionsForControlEvents:UIControlEventTouchUpInside]; });
        settle();
        onMain(^{ next = gNav.topViewController; });
        if (next == page) { problem(path, @"the button for the action sets and layers leads nowhere"); return; }
        visit(next, [NSString stringWithFormat:@"%@ > %@", path, next.title], depth - 1);
        onMain(^{ [gNav popToViewController:page animated:NO]; });
        settle();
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
    __block SCPlace place;
    __block NSArray<UIViewController *> *stack;
    BOOL chooser = isChooser(page);
    onMain(^{
        NSArray<SCRow *> *rows = rowsOf(form);
        count = rows.count;
        before = gSettings.configurationText;
        place = gEditor.place;
        stack = gNav.viewControllers;
        if (ends(page, @"ChoicePage")) {
            NSUInteger checked = [rows indexesOfObjectsPassingTest:^BOOL(SCRow *row, NSUInteger i, BOOL *stop) { return row.checked; }].count;
            if (checked != (((SCChoicePage *)page).staysOpen ? 0 : 1)) problem(path, @"%lu of %lu choices are marked", (unsigned long)checked, (unsigned long)rows.count);
        }
    });
    // Takes back what was done, and comes back to the page if that led away.
    dispatch_block_t restore = ^{
        [gSettings resetToDefaults];
        [gSettings applyConfigurationText:before problems:nil];
        [gEditor choose:place];
        if (![gNav.viewControllers isEqualToArray:stack]) [gNav setViewControllers:stack animated:NO];
        [form reload];
    };
    if (depth == 0) return;
    for (NSUInteger i = chooser ? count - 1 : 0; i < count; i++) {
        __block NSArray<dispatch_block_t> *doors = @[];
        __block NSString *name = @"", *value = @"";
        __block BOOL changes = NO;
        onMain(^{
            NSArray<SCRow *> *rows = rowsOf(form);
            if (i >= rows.count || (chooser && !rows[i].leads)) return;
            name = rows[i].title ?: @"(picture)";
            value = rows[i].value ?: @"";
            changes = chooser || adds(rows[i]);
            gWhere = [NSString stringWithFormat:@"%@, \"%@\"", path, name];
            useControls(rows[i], path);
            restore();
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
                // Another set or layer was chosen, and the first page is about that now.
                BOOL home = ends(next, @"HomePage");
                visit(next, home ? [NSString stringWithFormat:@"%@ = %@", path, name] : [NSString stringWithFormat:@"%@ > %@", path, next.title], home ? MIN(depth - 1, 2) : depth - 1);
            }
            onMain(^{
                if (!changes && ![gSettings.configurationText isEqualToString:before]) problem(path, @"looking at what \"%@\" leads to changed the settings", name);
                restore();
            });
            settle();
        }
    }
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

#pragma mark - Action sets and layers

@interface SCWalkHost : NSObject <SCEditorHost>
@property (nonatomic) NSInteger changes;
@property (nonatomic) NSInteger turns;      // how often the camera was to be turned
@property (nonatomic) BOOL turnable;
@property (nonatomic, copy) NSString *file, *unreadable;    // what is in the file that is chosen, or why it cannot be read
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
- (int)editorCurrentSet:(uint8_t *)layers { *layers = 1; return 0; }
- (BOOL)editorTurnCamera:(SCSource)source degrees:(double)degrees {
    if (self.turnable) self.turns++;
    return self.turnable;
}
- (void)editorAskForFile:(void (^)(NSString *, NSString *))taken { taken(self.file, self.unreadable); }
// The floating menu cannot open files.
- (BOOL)respondsToSelector:(SEL)selector { return (selector != @selector(editorAskForFile:) || !gGame) && [super respondsToSelector:selector]; }
@end

// Taps the row with this name on the page that is open, or its gear: "set2>gear", or what an
// item of its gear's menu does: "mapA>Settings…".
static BOOL go(NSString *step) {
    NSArray<NSString *> *parts = [step componentsSeparatedByString:@">"];
    if (![parts.lastObject isEqualToString:@"gear"]) return enter(parts[0], parts.count > 1 ? parts[1] : nil);
    __block BOOL found = NO;
    onMain(^{
        for (SCRow *row in rowsOf((SCFormController *)gNav.topViewController)) {
            if (![row.identifier isEqualToString:parts[0]] || !row.gearAction) continue;
            found = YES;
            row.gearAction(gNav.topViewController.view);
            return;
        }
    });
    settle();
    return found;
}

// Tells what the pages in the stack are about: "HomePage 1.-1 > SetsPage 1.-1".
static NSString *stackNow(void) {
    __block NSString *text;
    onMain(^{
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (UIViewController *page in gNav.viewControllers) {
            NSString *name = [NSStringFromClass([page class]) stringByReplacingOccurrencesOfString:@"SCTweak" withString:@""];
            if ([name hasPrefix:@"SC"]) name = [name substringFromIndex:2];
            SCPlace place = [page respondsToSelector:@selector(place)] ? ((SCEditorPage *)page).place : (SCPlace){ -1, -1 };
            [names addObject:place.set < 0 ? name : [NSString stringWithFormat:@"%@ %d.%d", name, place.set, place.layer]];
        }
        text = [names componentsJoinedByString:@" > "];
    });
    return text;
}

// Chooses the action of the dialog that is up.
static BOOL answer(NSString *title) {
    __block BOOL there = NO;
    onMain(^{
        UIAlertController *alert = (UIAlertController *)gNav.presentedViewController;
        if (![alert isKindOfClass:[UIAlertController class]]) return;
        for (UIAlertAction *action in alert.actions) {
            if (![action.title isEqualToString:title]) continue;
            there = YES;
            void (^handler)(UIAlertAction *) = [action valueForKey:@"handler"];
            [gNav dismissViewControllerAnimated:NO completion:nil];
            if (handler) handler(action);
        }
    });
    settle();
    return there;
}

// What the player does step by step, and what is there after each of them. A step is
//   "tap …"      go
//   "press …"    a button on the picture of a controller
//   "back"
//   "answer …"   a dialog
//   "asked …"    a dialog with this title is up
//   "see …"      the pages that are open
//   "has …"      a line of the settings
//   "hasn't …"   no line begins like this
//   "shows …"    a row with this name is on the page: "shows place=Driving" with this value
//   "hides …"    there is none
static void play(NSString *name, NSString *text, SCPlace place, SCFormController *(^homeAt)(NSString *, SCPlace), NSArray<NSString *> *steps) {
    NSString *path = [@"play: " stringByAppendingString:name];
    gWhere = path;
    homeAt(text, place);
    for (NSString *step in steps) {
        gWhere = [NSString stringWithFormat:@"%@, %@", path, step];
        NSRange space = [step rangeOfString:@" "];
        NSString *verb = space.length ? [step substringToIndex:space.location] : step, *what = space.length ? [step substringFromIndex:NSMaxRange(space)] : @"";
        __block BOOL ok = NO;
        __block NSString *now = @"";
        if ([verb isEqualToString:@"tap"]) ok = go(what);
        else if ([verb isEqualToString:@"answer"]) ok = answer(what);
        else if ([verb isEqualToString:@"asked"]) {
            onMain(^{
                now = gNav.presentedViewController.title ?: @"no dialog";
                ok = [now isEqualToString:what];
            });
        }
        else if ([verb isEqualToString:@"press"]) {
            onMain(^{
                UIButton *button = (UIButton *)viewNamed(gNav.topViewController.view, what);
                ok = [button isKindOfClass:[UIButton class]] && button.enabled;
                [button sendActionsForControlEvents:UIControlEventTouchUpInside];
            });
        } else if ([verb isEqualToString:@"back"]) {
            onMain(^{ ok = [gNav popViewControllerAnimated:NO] != nil; });
        } else if ([verb isEqualToString:@"see"]) {
            now = stackNow();
            ok = [now isEqualToString:what];
        } else if ([verb isEqualToString:@"has"] || [verb isEqualToString:@"hasn't"]) {
            BOOL has = [verb isEqualToString:@"has"];
            onMain(^{
                now = gSettings.configurationText;
                ok = !has;
                for (NSString *line in [now componentsSeparatedByString:@"\n"]) if (has ? [line isEqualToString:what] : [line hasPrefix:what]) ok = has;
            });
        } else {
            NSRange equals = [what rangeOfString:@"="];
            NSString *identifier = equals.length ? [what substringToIndex:equals.location] : what, *value = equals.length ? [what substringFromIndex:NSMaxRange(equals)] : nil;
            onMain(^{
                SCRow *there = nil;
                for (SCRow *row in rowsOf((SCFormController *)gNav.topViewController)) if ([row.identifier isEqualToString:identifier]) there = row;
                ok = [verb isEqualToString:@"hides"] ? !there : there && (!value || [there.value isEqualToString:value]);
                now = there ? there.value ?: @"(no value)" : @"no such row";
            });
        }
        settle();
        if (ok) continue;
        problem(path, @"\"%@\" fails: %@ (%@)", step, now, stackNow());
        return;
    }
    passed(path);
}

// A dialog or none, and only the number of rows that can be tapped tells that there is room.
static void playSets(SCFormController *(^homeAt)(NSString *, SCPlace), SCWalkHost *host) {
    const SCPlace first = { 0, -1 };
    NSString *set2 = SCText(@"动作集 2", @"Action Set 2"), *remove = SCText(@"删除", @"Delete"), *settings = SCText(@"设置…", @"Settings…");
    NSString *chord = SCText(@"组合键", @"Button Chord"), *type = SCText(@"按下方式", @"Press Type"), *copy = SCText(@"和“默认”一样", @"A Copy of “Default”");

    play(@"a second set, edited and deleted", @"mapL4 = a", first, homeAt, @[
        @"hides place", @"tap page.sets", @"tap addSet", @"see HomePage 0.-1 > SetsPage 0.-1 > ChoicePage 0.-1",
        [@"tap " stringByAppendingString:copy], @"see HomePage 0.-1 > SetsPage 0.-1 > SetPage 1.-1", @"has set2.mapL4 = a",
        @"tap edit", @"see HomePage 1.-1", [@"shows place=" stringByAppendingString:set2],
        @"tap mapL4", @"press target.b", @"see HomePage 1.-1", @"has mapL4 = a", @"has set2.mapL4 = b",
        @"tap place", @"see HomePage 1.-1 > SetsPage 1.-1", @"tap set1", @"see HomePage 0.-1", @"tap mapL5", @"press target.x", @"has mapL5 = x", @"hasn't set2.mapL5",
        @"tap page.sets", @"tap set2>gear", @"tap delete", [@"answer " stringByAppendingString:remove],
        @"see HomePage 0.-1 > SetsPage 0.-1", @"hasn't set2", @"has mapL4 = a", @"back", @"hides place",
    ]);
    play(@"the set that is edited goes away", @"set2 = -\nset3 = -\nset3.mapA = b\nmapView = set3", (SCPlace){ 1, -1 }, homeAt, @[
        @"tap place", @"tap set2>gear", @"tap delete", [@"answer " stringByAppendingString:remove], @"has set2.mapA = b", @"has mapView = set2", @"hasn't set3",
        @"back", @"see HomePage 1.-1",
    ]);
    play(@"the last set goes away while it is edited", @"set2 = -", (SCPlace){ 1, -1 }, homeAt, @[
        @"tap place", @"tap set2>gear", @"tap delete", [@"answer " stringByAppendingString:remove], @"hasn't set2", @"back", @"see HomePage 0.-1", @"hides place",
    ]);
    play(@"a button for a set, and back", @"set2 = -", first, homeAt, @[
        @"tap page.sets", @"tap set2>gear", @"tap addSwitch", @"see HomePage 0.-1 > SetsPage 0.-1 > SetPage 1.-1 > ControlsPage 1.-1", @"tap control.mapL4",
        @"see HomePage 0.-1 > SetsPage 0.-1 > SetPage 1.-1", @"has mapL4 = set2", @"has set2.mapL4 = set1",
        @"tap L4", @"see HomePage 0.-1 > SetsPage 0.-1 > SetPage 1.-1 > CommandPage 0.-1",
    ]);
    play(@"no room for another command", @"set2 = -\nmapL4 = a | long: b | double: x | start: y | release: lb | long(time=900): rb", first, homeAt, @[
        @"tap page.sets", @"tap set2>gear", @"tap addSwitch", @"tap control.mapL4", [@"answer " stringByAppendingString:SCText(@"好", @"OK")],
        @"see HomePage 0.-1 > SetsPage 0.-1 > SetPage 1.-1 > ControlsPage 1.-1", @"hasn't set2.mapL4",
    ]);
    play(@"a layer", @"mapL4 = a\nrightPadSensitivity = 150", first, homeAt, @[
        @"tap page.sets", @"tap set1.addLayer", @"see HomePage 0.-1 > SetsPage 0.-1 > LayerPage 0.0",
        @"tap addSwitch", @"tap control.mapLTSoft", @"see HomePage 0.-1 > SetsPage 0.-1 > LayerPage 0.0", @"has mapLTSoft = holdLayer1",
        @"tap edit", @"see HomePage 0.0", @"shows place", @"hides templates", @"shows mapL4=A",
        @"tap mapL4", @"press target.b", @"has layer1.mapL4 = b", @"has mapL4 = a", @"shows mapL4=B",
        [@"tap mapL4>" stringByAppendingString:SCText(@"L4（左上） 和动作集一样", @"Make L4 (Upper Left) as in the Set")],
        @"hasn't layer1.mapL4", @"shows mapL4=A",
        @"tap place", @"tap set1.layer1>gear", @"tap delete", [@"answer " stringByAppendingString:remove], @"hasn't layer1", @"hasn't mapLTSoft",
        @"see HomePage 0.-1 > SetsPage 0.-1",
    ]);
    NSArray<NSString *> *shift = @[@"tap rightPad", @"tap modeshift", [@"tap " stringByAppendingString:SCText(@"四个按键", @"Button Pad")]];
    play(@"a mode shift from the first page", @"", first, homeAt, [shift arrayByAddingObjectsFromArray:@[
        @"see HomePage 0.-1 > ChoicePage 0.-1 > ChoicePage 0.-1 > ControlsPage 0.-1", @"tap control.mapL4", @"see HomePage 0.-1 > SourcesPage 0.0",
        @"has layer1.rightPad = buttonPad", @"has mapL4 = holdLayer1", @"back", @"see HomePage 0.-1", @"shows rightPad",
    ]]);
    play(@"a mode shift from the page of the pads", @"set2 = -", (SCPlace){ 1, -1 }, homeAt, [[@[@"tap page.leftPad"] arrayByAddingObjectsFromArray:shift] arrayByAddingObjectsFromArray:@[
        @"tap control.mapL4", @"see HomePage 1.-1 > SourcesPage 1.-1 > SourcesPage 1.0", @"has set2.layer1.rightPad = buttonPad", @"back",
        @"shows rightPad.layer1", @"tap rightPad.layer1", @"see HomePage 1.-1 > SourcesPage 1.-1 > SourcesPage 1.0", @"back",
        @"tap rightPad.layer1>gear", @"see HomePage 1.-1 > SourcesPage 1.-1 > LayerPage 1.0", @"tap edit", @"see HomePage 1.0",
    ]]);
    play(@"a chord", @"mapA = a", first, homeAt, @[
        @"tap page.buttons", [@"tap mapA>" stringByAppendingString:settings], [@"tap " stringByAppendingString:type], [@"tap " stringByAppendingString:chord],
        @"see HomePage 0.-1 > SourcesPage 0.-1 > CommandPage 0.-1", @"shows partner", @"tap partner", @"hides control.mapA", @"tap control.mapR5",
        @"see HomePage 0.-1 > SourcesPage 0.-1 > CommandPage 0.-1", @"has mapA = chord(with=R5): a",
    ]);
    play(@"a set to change to, picked for a button", @"set2 = -\nlayer1 = -", first, homeAt, @[
        @"tap mapL4", @"press target.switches", @"see HomePage 0.-1 > TargetsPage > SwitchesPage 0.-1", @"hides target.set1", @"shows target.holdLayer1", @"tap target.set2",
        @"see HomePage 0.-1", @"has mapL4 = set2",
        @"tap mapL4", @"press target.switches", @"tap target.addLayer1", @"see HomePage 0.-1", @"has mapL4 = addLayer1",
    ]);
    play(@"as many sets and layers as there can be", @"set8 = -\nset8.layer8 = -", (SCPlace){ 7, 7 }, homeAt, @[
        @"tap place", @"hides addSet", @"shows set7.addLayer", @"hides set8.addLayer", @"tap set8>gear", @"hides copy", @"shows delete", @"back", @"tap set8.layer8>gear", @"hides copy",
    ]);
    play(@"the sides change places", @"mapL4 = a\nmapR4 = b\nleftPad = wheel", first, homeAt, @[
        @"tap page.buttons", @"tap swap", @"has mapL4 = b", @"has mapR4 = a", @"back", @"tap page.leftPad", @"tap swap", @"has rightPad = wheel", @"hasn't leftPad = wheel",
    ]);
    if (!gGame) return;
    host.turnable = YES;
    host.turns = 0;
    play(@"once around", @"rightPad = flickStick", first, homeAt, @[@"tap page.leftPad", @"tap rightPad>gear", @"tap calibrate"]);
    host.turnable = NO;
    play(@"nothing to turn", @"rightPad = flickStick", first, homeAt, @[@"tap page.leftPad", @"tap rightPad>gear", @"tap calibrate", [@"answer " stringByAppendingString:SCText(@"好", @"OK")]]);
    if (host.turns != 1) problem(@"play: once around", @"the camera was turned %ld times", (long)host.turns);
}

#pragma mark - Settings that come as text

static void copyText(NSString *text) { onMain(^{ [UIPasteboard generalPasteboard].string = text; }); }

static void playImports(SCFormController *(^homeAt)(NSString *, SCPlace), SCWalkHost *host) {
    NSString *ok = SCText(@"好", @"OK"), *use = SCText(@"使用", @"Use"), *foot = SCText(@"步行", @"On Foot"), *car = SCText(@"驾驶", @"Driving"), *aim = SCText(@"瞄准", @"Aiming");
    NSString *language = [@"has language = " stringByAppendingString:SCText(@"zh", @"en")], *otherLanguage = SCText(@"en", @"zh");
    const SCPlace first = { 0, -1 }, second = { 1, -1 };
    NSString *before = @"mapL4 = b\nrumble = 0\nset2 = -\nset2.mapA = x";
    // A layout from Steam: looked at first, and used only when the player says so.
    NSArray<NSString *> *used = @[
        @"see HomePage 0.-1", [@"shows place=" stringByAppendingString:foot], [@"has set1 = " stringByAppendingString:foot], [@"has set2 = " stringByAppendingString:car],
        [@"has layer1 = " stringByAppendingString:aim], @"has mapB = x", @"has mapLTFull = holdLayer1", @"has layer1.mapA = b", @"has rumble = 0", language, @"hasn't set2.mapA",
    ];
    copyText(kSteamLayout);
    play(@"a layout from Steam, copied", before, second, homeAt, [@[
        @"tap paste", @"see HomePage 1.-1 > ImportPage 1.-1", @"has mapL4 = b", @"back", @"has mapL4 = b", @"has set2.mapA = x", @"tap paste", @"tap use",
    ] arrayByAddingObjectsFromArray:used]);
    copyText([kSteamLayout substringToIndex:kSteamLayout.length / 8]);
    play(@"a layout from Steam that ends too early", before, first, homeAt, @[
        @"tap paste", [@"asked " stringByAppendingString:SCText(@"这个 Steam 布局不完整", @"This Steam Layout Is Incomplete")], [@"answer " stringByAppendingString:ok], @"see HomePage 0.-1", @"has mapL4 = b",
    ]);
    // The tweak's own. The language and, in a game, the menu's button are not up to whoever made them.
    copyText([NSString stringWithFormat:@"mapL4 = y\nlanguage = %@\noverlay = off\nset2 = Boat", otherLanguage]);
    play(@"settings, copied", before, second, homeAt, @[
        @"tap paste", [@"asked " stringByAppendingString:SCText(@"使用剪贴板里的设置？", @"Use the Settings on the Clipboard?")], [@"answer " stringByAppendingString:use],
        @"see HomePage 1.-1", @"has mapL4 = y", @"has set2 = Boat", @"hasn't set2.mapA", @"hasn't rumble", language, gGame ? @"hasn't overlay" : @"has overlay = off",
    ]);
    NSString *nothing = [@"asked " stringByAppendingString:SCText(@"剪贴板里没有手柄设置", @"No Controller Settings on the Clipboard")];
    copyText(@"A shopping list: milk, eggs");
    play(@"something else, copied", before, first, homeAt, @[@"tap paste", nothing, [@"answer " stringByAppendingString:ok], @"has mapL4 = b"]);
    onMain(^{ [UIPasteboard generalPasteboard].items = @[]; });
    play(@"nothing, copied", before, first, homeAt, @[@"tap paste", nothing, [@"answer " stringByAppendingString:ok], @"has mapL4 = b"]);
    play(@"settings copied and pasted", before, second, homeAt, @[
        @"tap copy", [@"answer " stringByAppendingString:ok], @"tap mapL4", @"press target.a", @"has set2.mapL4 = a", @"tap paste", [@"answer " stringByAppendingString:use], @"hasn't set2.mapL4", @"has set2.mapA = x",
    ]);
    if (gGame) {
        play(@"no files in a game", before, first, homeAt, @[@"hides import", @"shows paste"]);
        return;
    }
    host.file = kSteamLayout;
    play(@"a layout from Steam, in a file", before, second, homeAt, [@[@"tap import", @"see HomePage 1.-1 > ImportPage 1.-1", @"tap use"] arrayByAddingObjectsFromArray:used]);
    host.file = @"mapL4 = y";
    play(@"settings in a file", before, first, homeAt, @[
        @"tap import", [@"asked " stringByAppendingString:SCText(@"使用这个文件里的设置？", @"Use the Settings in This File?")], [@"answer " stringByAppendingString:use], @"has mapL4 = y", @"hasn't set2",
    ]);
    host.file = @"";
    play(@"a file with nothing in it", before, first, homeAt, @[
        @"tap import", [@"asked " stringByAppendingString:SCText(@"这个文件里没有手柄设置", @"No Controller Settings in This File")], [@"answer " stringByAppendingString:ok], @"has mapL4 = b",
    ]);
    host.file = nil;
    host.unreadable = @"!";
    play(@"a file that cannot be read", before, first, homeAt, @[
        @"tap import", [@"asked " stringByAppendingString:SCText(@"无法读取这个文件", @"The File Cannot Be Read")], [@"answer " stringByAppendingString:ok], @"has mapL4 = b",
    ]);
}

// Layouts from Steam as they are shown before they are used.
static void lookAtImports(SCFormController *(^homeAt)(NSString *, SCPlace)) {
    NSMutableString *many = [NSMutableString string];       // more that is left out than anybody reads
    for (int set = 0; set < 8; set++) {
        [many appendFormat:@" group { id %d mode four_buttons inputs {", 100 + set];
        for (NSString *button in @[@"button_a", @"button_b", @"button_x", @"button_y"]) {
            [many appendFormat:@" %@ { activators { Full_Press { bindings { binding \"key_press W, %@\" } } } }", button, SCText(@"往前走", @"Forward")];
        }
        [many appendFormat:@" } } preset { id %d name S%d group_source_bindings {", set, set];
        for (NSString *part in @[@"button_diamond", @"left_trackpad", @"right_trackpad"]) [many appendFormat:@" %d \"%@ active\"", 100 + set, part];
        [many appendString:@" } }"];
    }
    NSDictionary<NSString *, NSString *> *layouts = @{
        @"import-all": kSteamLayout,
        @"import-nothing": @"controller_mappings { group { id 0 mode four_buttons inputs { button_a { activators { Full_Press { bindings { binding \"key_press W\" } } } } } } "
                            "preset { id 0 name Default group_source_bindings { 0 \"button_diamond active\" } } }",
        @"import-perfect": @"controller_mappings { title #t localization { english { t Perfect } schinese { t 完美 } } group { id 0 mode four_buttons inputs { button_a { activators { Full_Press { bindings { binding \"xinput_button A\" } } } } } } "
                            "preset { id 0 name Default group_source_bindings { 0 \"button_diamond active\" } } }",
        @"import-many": [NSString stringWithFormat:@"controller_mappings {%@ }", many],
    };
    for (NSString *name in [layouts.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        gWhere = name;
        copyText(layouts[name]);
        homeAt(@"", (SCPlace){ 0, -1 });
        go(@"paste");
        __block UIViewController *page;
        onMain(^{ page = gNav.topViewController; });
        if (!ends(page, @"ImportPage")) { problem(name, @"it leads to %@", stackNow()); continue; }
        visit(page, name, 1);
        passed([@"looked at " stringByAppendingString:name]);
    }
}

#pragma mark - The test app around it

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

static SCRow *rowNamed(SCFormController *page, NSString *identifier) {
    for (SCRow *row in rowsOf(page)) if ([row.identifier isEqualToString:identifier]) return row;
    return nil;
}

// A file is chosen in the system's dialog, which is not part of this process: the walk answers
// in its place. `early`: it tells what was chosen before it closes, not after.
static void chooseFile(UINavigationController *editor, NSData *data, NSString *name, int taps, BOOL early) {
    onMain(^{
        SCFormController *home = editor.viewControllers.firstObject;
        [editor popToRootViewControllerAnimated:NO];
        for (int tap = 0; tap < taps; tap++) rowNamed(home, @"import").action(home.view);
    });
    // The first one of a launch takes some seconds to come up.
    __block UIDocumentPickerViewController *picker = nil;
    __block UIViewController *shown = nil;
    for (int tries = 0; tries < 100 && !picker; tries++) {
        usleep(200000);
        onMain(^{
            shown = editor.presentedViewController;
            if ([shown isKindOfClass:[UIDocumentPickerViewController class]] && !shown.isBeingPresented) picker = (UIDocumentPickerViewController *)shown;
        });
    }
    if (!picker) { problem(@"the app", @"no file can be chosen: %@", shown); return; }
    onMain(^{
        NSURL *file = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:name];
        [data writeToURL:file atomically:YES];
        if (!early) [picker dismissViewControllerAnimated:NO completion:nil];
        [(id<UIDocumentPickerDelegate>)editor documentPicker:picker didPickDocumentsAtURLs:@[file]];
        if (early) [picker dismissViewControllerAnimated:YES completion:nil];
        [[NSFileManager defaultManager] removeItemAtURL:file error:nil];
    });
    usleep(700000);
}

static void checkFiles(UINavigationController *editor) {
    NSMutableData *marked = [NSMutableData dataWithBytes:"\xEF\xBB\xBF" length:3];
    [marked appendData:[@"mapL4 = y" dataUsingEncoding:NSUTF8StringEncoding]];
    NSString *(^dialog)(void) = ^{
        __block NSString *title;
        onMain(^{
            title = editor.presentedViewController.title;
            [editor.presentedViewController dismissViewControllerAnimated:NO completion:nil];
        });
        return title;
    };
    void (^expect)(NSString *, BOOL) = ^(NSString *what, BOOL right) {
        if (right) passed([@"the app's files: " stringByAppendingString:what]);
        else problem(@"the app's files", @"not so: %@", what);
    };
    __block NSString *page;
    chooseFile(editor, [kSteamLayout dataUsingEncoding:NSUTF8StringEncoding], @"layout.vdf", 2, NO);
    onMain(^{ page = NSStringFromClass([editor.topViewController class]); });
    expect(@"a layout from Steam is shown", [page hasSuffix:@"ImportPage"]);
    chooseFile(editor, [kSteamLayout dataUsingEncoding:NSUTF16StringEncoding], @"layout16.vdf", 1, YES);
    onMain(^{ page = NSStringFromClass([editor.topViewController class]); });
    expect(@"in UTF-16 too", [page hasSuffix:@"ImportPage"]);
    chooseFile(editor, marked, @"SCTweak.conf", 1, YES);
    expect(@"settings are asked about", [dialog() isEqualToString:SCText(@"使用这个文件里的设置？", @"Use the Settings in This File?")]);
    chooseFile(editor, [NSMutableData dataWithLength:5 << 20], @"film.mov", 1, NO);
    expect(@"one that is too large is refused", [dialog() isEqualToString:SCText(@"无法读取这个文件", @"The File Cannot Be Read")]);
    chooseFile(editor, [NSData data], @"nothing", 1, YES);
    expect(@"an empty one has no settings", [dialog() isEqualToString:SCText(@"这个文件里没有手柄设置", @"No Controller Settings in This File")]);
    // The other dialog of the system, in which a file is saved.
    __block UIDocumentPickerViewController *saving;
    onMain(^{
        [editor popToRootViewControllerAnimated:NO];
        NSURL *file = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:@"SCTweak.conf"];
        [marked writeToURL:file atomically:YES];
        saving = [[UIDocumentPickerViewController alloc] initForExportingURLs:@[file] asCopy:YES];
        [editor presentViewController:saving animated:NO completion:nil];
    });
    usleep(1000000);
    onMain(^{
        [(id<UIDocumentPickerDelegate>)editor documentPicker:saving didPickDocumentsAtURLs:@[]];
        [saving dismissViewControllerAnimated:YES completion:nil];
    });
    usleep(700000);
    expect(@"it says that one is saved", [dialog() isEqualToString:SCText(@"已保存", @"Saved")]);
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
    checkFiles(editor);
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
        @[@"gyro-buttons", @"gyro = tilt\ngyroEnable = toggle\ngyroButtons = L4+RPadTouch+RTSoft\ngyroButtonsNeeded = all"],
    ]];
    return all;
}

// Several sets, layers and what changes between them, seen from different places.
static NSArray<NSArray *> *placedScenarios(void) {
    NSString *names = [NSString stringWithFormat:@"set1 = %@\nset2 = %@\nlayer1 = %@\n", SCText(@"步行", @"On Foot"), SCText(@"驾驶", @"Driving"), SCText(@"瞄准", @"Aiming")];
    NSString *full = [names stringByAppendingString:
        @"mapView = view | long: set2\nset2.mapView = view | long: set1\nmapLTSoft = holdLayer1\nlayer1.rightPadSensitivity = 40\nlayer1.mapA = none\n"
         "layer2 = -\nmapL4 = chord(with=R4): y | press: a\nmapR4 = addLayer2\nlayer2.mapR4 = removeLayer2\nlayer2.leftStick = dpad\nmapAlways = start: lb+rb\n"
         "layer3 = -\nmapL5 = holdLayer3\nlayer3.rightPad = buttonPad\nlayer3.mapAlways = x\n"
         "set2.gyro = tilt\nset2.gyroEnable = always\nset2.layer1 = -\nset2.mapR5 = holdLayer1\nset2.layer1.leftPad = wheel\nset2.mapAlways = b"];
    NSString *named = [names stringByAppendingString:@"layer1.gyro = camera\nlayer1.mapA = b"];
    return @[
        @[@"sets-first", full, @0, @-1], @[@"sets-aiming", full, @0, @0], @[@"sets-shift", full, @0, @2], @[@"sets-driving", full, @1, @-1],
        @[@"sets-driving-shift", full, @1, @0], @[@"layer-gyro", named, @0, @0],
        @[@"sets-many", @"set8 = -\nset8.layer8 = -\nset8.mapView = set1+addLayer3", @7, @-1],
    ];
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
    SCFormController *(^homeAt)(NSString *, SCPlace) = ^(NSString *text, SCPlace place) {
        __block SCFormController *home;
        onMain(^{
            gSettings = [settingsClass new];
            NSMutableArray<NSString *> *problems = [NSMutableArray array];
            [gSettings applyConfigurationText:text problems:problems];
            [gSettings setOption:@"language" value:SCText(@"zh", @"en")];
            for (NSString *line in problems) problem(gWhere, @"not understood: %@", line);
            gEditor = [[editorClass alloc] initWithSettings:gSettings inGame:gGame host:host];
            [gEditor choose:place];
            home = [gEditor homePage];
            [gNav setViewControllers:@[home] animated:NO];
        });
        settle();
        return home;
    };
    SCFormController *(^homeWith)(NSString *) = ^(NSString *text) { return homeAt(text, (SCPlace){ 0, -1 }); };
    NSString *only = environment(@"SCWALK_ONLY");
    if (!only) {
        checkRemoval(homeWith);
        playSets(homeAt, host);
        playImports(homeAt, host);
    }
    if (!only || [only hasPrefix:@"import"]) lookAtImports(homeAt);
    for (NSArray<NSString *> *scenario in all) {
        if (only && ![scenario[0] containsString:only]) continue;
        gWhere = scenario[0];
        visit(homeWith(scenario[1]), scenario[0], 5);
    }
    for (NSArray *scenario in placedScenarios()) {
        if (only && ![scenario[0] containsString:only]) continue;
        gWhere = scenario[0];
        visit(homeAt(scenario[1], (SCPlace){ [scenario[2] intValue], [scenario[3] intValue] }), scenario[0], 5);
    }
    if (host.changes == 0 && !only) problem(@"end", @"the host was never told of a change");
    if (!gGame && (!only || [only isEqualToString:@"app"])) checkApp();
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
        // On a busy Mac the simulator's home screen has been seen to launch an app and never send it its window.
        static int waits;
        if (++waits == 240) {
            gStarted = [NSDate date];
            problem(@"start", @"the system has not given the app a window for a minute; run it again");
            finish(NO);
            return;
        }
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
