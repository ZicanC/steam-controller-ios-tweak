// SCEditor — see SCEditor.h.

#import "SCEditor.h"

#import "SCCommandPages.h"
#import "SCImportPage.h"
#import "SCLanguage.h"
#import "SCLayoutTitles.h"
#import "SCSetPages.h"
#import "SCSurfaceView.h"

#pragma mark - Pages

@interface SCHomePage : SCEditorPage
@end

@interface SCTemplatesPage : SCEditorPage
@end

// The options of one SCOptionSection.
@interface SCOptionsPage : SCEditorPage
- (instancetype)initWithEditor:(SCEditor *)editor section:(SCOptionSection *)section;
@end

@interface SCSourceSettingsPage : SCEditorPage
- (instancetype)initWithEditor:(SCEditor *)editor source:(SCSource)source;
@end

#pragma mark - The editor

static NSString *homeTitle(void) { return SCText(@"手柄映射", @"Controller Layout"); }

@implementation SCEditor {
    SCPlace _place;
    __weak UIViewController *_home;
}

- (instancetype)initWithSettings:(SCTweakSettings *)settings inGame:(BOOL)inGame host:(id<SCEditorHost>)host {
    if ((self = [super init])) {
        _settings = settings;
        _place = (SCPlace){ 0, -1 };
        _inGame = inGame;
        _host = host;
        SCLanguageChoose([settings valueOfOption:@"language"]);
    }
    return self;
}

- (SCFormController *)homePage {
    SCHomePage *page = [[SCHomePage alloc] initWithEditor:self title:homeTitle()];
    _home = page;
    return page;
}

- (SCPlace)place {
    // It may be gone: all settings can be replaced at once.
    const SCProfile *profile = _settings.profile;
    if (_place.set >= profile->setCount) _place = (SCPlace){ 0, -1 };
    if (_place.layer >= profile->sets[_place.set]->layerCount) _place.layer = -1;
    return _place;
}

- (void)choose:(SCPlace)place {
    _place = place;
    place = self.place;
    [_settings editSet:place.set layer:place.layer];
}

- (void)edit:(SCPlace)place from:(UIViewController *)page {
    [self choose:place];
    UIViewController *home = _home;
    if (home && [page.navigationController.viewControllers containsObject:home]) [page.navigationController popToViewController:home animated:YES];
}

- (void)remove:(SCPlace)place {
    // The settings know what becomes of the place they are at.
    [self choose:self.place];
    if (place.layer < 0) [_settings removeSet:place.set];
    else [_settings removeLayer:place.layer ofSet:place.set];
    _place = (SCPlace){ _settings.set, _settings.layer };
    [self changed];
}

- (NSString *)titleOfPlace:(SCPlace)place { return SCPlaceTitle(_settings.profile, place); }

- (void)changed { [self changing:YES]; }
- (void)changing:(BOOL)finished {
    SCLanguageChoose([_settings valueOfOption:@"language"]);
    [_host editorChangedSettings:finished];
}

- (void)changeCommandsOf:(SCInput)input with:(void (^)(SCCommandList *))change {
    SCCommandList list;
    SCLayoutGetCommands(_settings.layout, input, &list);
    change(&list);
    for (int i = 0; i < list.count; i++) SCCommandTidy(&list.commands[i]);     // a turn without a button needs others that take turns
    SCLayoutSetCommands(_settings.layout, input, &list);
    [self changed];
}

- (NSString *)titleOfCommand:(const SCCommand *)command { return SCCommandTitle(command, _settings.profile, _settings.set); }
- (NSString *)notesOfCommand:(const SCCommand *)command on:(SCInput)input { return SCCommandNotes(input, command, _settings.profile, _settings.set); }

- (BOOL (^)(SCRawState *))controls {
    if (![_host respondsToSelector:@selector(editorCopyControls:)]) return nil;
    __weak id<SCEditorHost> host = _host;
    return ^BOOL(SCRawState *state) { return [host editorCopyControls:state]; };
}

@end

NSString *SCPlaceTitle(const SCProfile *profile, SCPlace place) {
    if (place.set >= profile->setCount || (profile->setCount == 1 && place.layer < 0)) return nil;
    NSString *set = SCSetTitle(profile, place.set);
    return place.layer < 0 ? set : [NSString stringWithFormat:@"%@ › %@", set, SCLayerTitle(profile, place.set, place.layer)];
}

void SCShowPlace(UIViewController *page, NSString *place) {
    if (!place) {
        page.navigationItem.titleView = nil;
        return;
    }
    UILabel *title = [UILabel new], *below = [UILabel new];
    title.text = page.title;
    title.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    below.text = place;
    below.font = [UIFont systemFontOfSize:11];
    below.textColor = [UIColor secondaryLabelColor];
    UIStackView *lines = [[UIStackView alloc] initWithArrangedSubviews:@[title, below]];
    lines.axis = UILayoutConstraintAxisVertical;
    lines.alignment = UIStackViewAlignmentCenter;
    lines.isAccessibilityElement = YES;
    lines.accessibilityLabel = [NSString stringWithFormat:SCText(@"%@，%@", @"%@, %@"), page.title, place];
    lines.accessibilityTraits = UIAccessibilityTraitHeader;
    page.navigationItem.titleView = lines;
}

@implementation SCEditorPage

- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title {
    if ((self = [super init])) {
        _editor = editor;
        _place = (SCPlace){ editor.settings.set, editor.settings.layer };
        self.title = title;
    }
    return self;
}

- (BOOL)namesPlace { return YES; }

- (void)goThere {
    SCPlace place = self.place;
    [_editor.settings editSet:place.set layer:place.layer];
    SCShowPlace(self, self.namesPlace ? [_editor titleOfPlace:place] : nil);
}

// Also for a way back that was begun with a swipe and given up: for a moment the settings
// were where the page below is.
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self goThere];
}

- (void)reload {
    [self goThere];
    [super reload];
}

- (void)willType { if ([_editor.host respondsToSelector:@selector(editorWillType)]) [_editor.host editorWillType]; }
- (void)didType { if ([_editor.host respondsToSelector:@selector(editorDidType)]) [_editor.host editorDidType]; }

@end

#pragma mark - Rows several pages have

// In a layer the way back does not lead to the default, but to what the set says.
static void nameReset(SCRow *row, SCTweakSettings *settings) {
    if (settings.layer >= 0) row.resetName = [NSString stringWithFormat:SCText(@"和动作集一样：%@", @"Make %@ as in the set"), row.title];
}

// `selected` -1: none of them.
static SCChoicePage *behaviorChoices(SCEditor *editor, SCSource source, NSString *title, int selected, void (^chosen)(SCBehavior behavior)) {
    SCBehavior behaviors[SCBehaviorCount];
    int count = SCSourceBehaviors(source, behaviors, SCBehaviorCount);
    NSMutableArray<NSString *> *titles = [NSMutableArray array], *details = [NSMutableArray array];
    NSMutableArray<NSNumber *> *values = [NSMutableArray array];
    for (int i = 0; i < count; i++) {
        [titles addObject:SCBehaviorTitle(source, behaviors[i])];
        [details addObject:SCBehaviorDetail(source, behaviors[i])];
        [values addObject:@(behaviors[i])];
    }
    NSUInteger at = [values indexOfObject:@(selected)];
    return [[SCChoicePage alloc] initWithEditor:editor title:title choices:titles details:details selected:at == NSNotFound ? -1 : (NSInteger)at
                                         chosen:^(NSInteger index) { chosen((SCBehavior)values[(NSUInteger)index].intValue); }];
}

// Makes it, and goes on to what the source does then, in place of the pages that asked for it.
static void makeModeShift(SCEditorPage *page, SCSource source, SCBehavior behavior, SCInput held) {
    SCEditor *editor = page.editor;
    SCTweakSettings *settings = editor.settings;
    int set = settings.set, layer = [settings addModeShiftOf:source to:behavior heldBy:held];
    if (layer < 0) {
        [page alert:SCText(@"没有位置了", @"There Is No Room Left")
            message:[NSString stringWithFormat:SCText(@"一个动作集最多有 %d 个动作层，一个键最多有 %d 个指令。", @"An action set can have %d layers, and a button %d commands."), SC_MAX_LAYERS, SC_MAX_COMMANDS]];
        return;
    }
    [settings setName:[NSString stringWithFormat:SCText(@"%@模式切换", @"%@ Mode Shift"), SCSourceTitle(source)] ofSet:set layer:layer];
    [editor changed];
    NSMutableArray<UIViewController *> *pages = [page.navigationController.viewControllers mutableCopy];
    NSUInteger first = [pages indexOfObjectPassingTest:^BOOL(UIViewController *each, NSUInteger i, BOOL *stop) { return [each isKindOfClass:[SCChoicePage class]]; }];
    if (first != NSNotFound) [pages removeObjectsInRange:NSMakeRange(first, pages.count - first)];
    SCSourcesPage *next = [[SCSourcesPage alloc] initWithEditor:editor title:SCSourceTitle(source) sources:@[@(source)]];
    next.place = (SCPlace){ set, layer };
    [pages addObject:next];
    [page.navigationController setViewControllers:pages animated:YES];
}

// Asks what the source should do, and then while which button is held.
static UIViewController *modeShiftPage(SCEditor *editor, SCSource source) {
    __block __weak SCChoicePage *weakChoices;
    SCChoicePage *choices = behaviorChoices(editor, source, SCText(@"按住时换成", @"Behavior While Held"), -1, ^(SCBehavior behavior) {
        const SCLayout *layout = editor.settings.layout;
        [weakChoices push:[[SCControlsPage alloc] initWithEditor:editor title:SCText(@"按住哪个键", @"While Which Button Is Held") selected:SCInputCount
                                                         allowed:^BOOL(SCInput input) { return SCInputExists(input, (SCBehavior)layout->behavior[SCInputSource(input)]); }
                                                          chosen:^(SCControlsPage *page, SCInput input) { makeModeShift(page, source, behavior, input); }]];
    });
    choices.staysOpen = YES;
    weakChoices = choices;
    return choices;
}

static UIViewController *behaviorPage(SCEditor *editor, SCSource source) {
    SCChoicePage *page = behaviorChoices(editor, source, [NSString stringWithFormat:SCText(@"%@的用法", @"%@ Behavior"), SCSourceTitle(source)],
                                         editor.settings.layout->behavior[source], ^(SCBehavior behavior) {
        [editor.settings setBehavior:behavior of:source];
        [editor changed];
    });
    if (editor.settings.layer >= 0) return page;
    page.more = ^NSArray<SCFormSection *> *(SCChoicePage *of) {
        SCRow *row = [SCRow title:SCText(@"创建模式切换…", @"Create a Mode Shift…") value:nil opens:^{ return modeShiftPage(editor, source); } from:of];
        row.identifier = @"modeshift";
        return @[[SCFormSection header:nil footer:SCText(@"按住某个键时换成另一种用法，松开就换回来。例如平时滑动转视角，按住 L4 时变成四个按键。",
                                                         @"Another behavior while a button is held, for example a trackpad that turns the view, and is four buttons while you hold L4.") rows:@[row]]];
    };
    return page;
}

// What the gyro works with, in short.
static NSString *gyroDetail(const SCLayout *layout) {
    const int32_t *v = layout->values[SCSourceGyro];
    if (layout->behavior[SCSourceGyro] == SCBehaviorNone) return nil;
    if (v[SCSetGyroEnable] == SCGyroAlways || !v[SCSetGyroButtons]) return SCText(@"始终起作用", @"Always on");
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (int bit = 0; bit < SC_HOLD_INPUTS; bit++) if (v[SCSetGyroButtons] & 1 << bit) [titles addObject:SCControlTitle(SCHoldInput(bit))];
    NSString *buttons = [titles componentsJoinedByString:v[SCSetGyroButtonsNeeded] ? @" + " : SCText(@"、", @" or ")];
    NSString *format = v[SCSetGyroEnable] == SCGyroWhileHeld ? SCText(@"按住时起作用：%@", @"On while held: %@")
                     : v[SCSetGyroEnable] == SCGyroUnlessHeld ? SCText(@"按住时暂停：%@", @"Off while held: %@") : SCText(@"开关：%@", @"Switched on and off with %@");
    return [NSString stringWithFormat:format, buttons];
}

static BOOL hasSettings(const SCLayout *layout, SCSource source) {
    for (int setting = 0; setting < SCSettingCount; setting++) if (SCSettingApplies(layout, source, (SCSettingID)setting)) return YES;
    return NO;
}

static SCRow *behaviorRow(SCEditorPage *page, SCSource source, NSString *title) {
    SCEditor *editor = page.editor;
    SCTweakSettings *settings = editor.settings;
    SCLayout *layout = settings.layout;
    SCRow *row = [SCRow title:title value:SCBehaviorTitle(source, (SCBehavior)layout->behavior[source])
                        opens:^{ return behaviorPage(editor, source); } from:page];
    if (source == SCSourceGyro) row.detail = gyroDetail(layout);
    row.changed = [settings hasOwnBehavior:source];
    if (settings.layer >= 0) {      // in a set, the default is in the list like any other
        row.reset = ^{
            [settings resetBehaviorOf:source];
            [editor changed];
        };
        nameReset(row, settings);
    }
    row.identifier = @(SCSourceKey(source));
    row.hasGear = YES;
    __weak SCEditorPage *weakPage = page;
    if (hasSettings(layout, source)) {
        row.gearAction = ^(UIView *view) { [weakPage push:[[SCSourceSettingsPage alloc] initWithEditor:editor source:source]]; };
    }
    return row;
}

// A setting of a source. `moved` is called while its slider moves.
static SCRow *settingRow(SCEditorPage *page, SCSource source, SCSettingID setting, void (^moved)(void)) {
    SCEditor *editor = page.editor;
    SCTweakSettings *settings = editor.settings;
    SCLayout *layout = settings.layout;
    const SCSettingInfo *info = SCSettingInfoFor(setting);
    int value = layout->values[source][setting], usual = settings.usual->values[source][setting];
    NSString *title = SCSettingTitle(source, setting);
    __weak SCEditorPage *weakPage = page;
    SCRow *row;
    if (info->type == SCSettingIsSwitch) {
        row = [SCRow title:title on:value != 0 toggled:^(BOOL on) {
            SCLayoutSetValue(layout, source, setting, on);
            [editor changed];
            [weakPage reload];
        }];
    } else if (info->type == SCSettingIsChoice) {
        row = [SCRow title:title value:SCSettingChoiceTitle(setting, value) opens:^UIViewController *{
            NSMutableArray<NSString *> *titles = [NSMutableArray array], *details = [NSMutableArray array];
            int count = SCSettingChoiceCount(source, setting);
            for (int i = 0; i < count; i++) {
                [titles addObject:SCSettingChoiceTitle(setting, i)];
                [details addObject:SCSettingChoiceDetail(setting, i) ?: @""];
            }
            return [[SCChoicePage alloc] initWithEditor:editor title:title choices:titles details:details selected:layout->values[source][setting]
                                                 chosen:^(NSInteger index) {
                SCLayoutSetValue(layout, source, setting, (int)index);
                [editor changed];
            }];
        } from:page];
    } else if (info->type == SCSettingIsControls) {
        row = [SCRow title:title value:SCSettingValueText(setting, value) opens:^UIViewController *{
            return [[SCControlsPage alloc] initWithEditor:editor title:title mask:layout->values[source][setting] changed:^(int mask) {
                SCLayoutSetValue(layout, source, setting, mask);
                [editor changed];
            }];
        } from:page];
    } else {
        double scale = info->decimals ? 10 : 1;
        row = [SCRow title:title number:value / scale from:info->minimum / scale to:info->maximum / scale step:info->step / scale
                      text:^(double number) { return SCSettingValueText(setting, (int)lround(number * scale)); }
                      slid:^(double number, BOOL finished) {
            SCLayoutSetValue(layout, source, setting, (int)lround(number * scale));
            [editor changing:finished];
            if (moved) moved();
            if (finished) [weakPage reload];
        }];
    }
    row.identifier = [NSString stringWithFormat:@"%s%s", SCSourceKey(source), info->key];
    row.detail = SCSettingDetail(source, setting);
    if (info->type == SCSettingIsControls && value & (value - 1)) {     // several names need the room below
        row.detail = row.value;
        row.value = [NSString stringWithFormat:SCText(@"%d 个", @"%d Buttons"), __builtin_popcount((unsigned)value)];
    }
    row.changed = value != usual;
    row.reset = ^{
        SCLayoutSetValue(layout, source, setting, usual);
        [editor changed];
    };
    nameReset(row, settings);
    return row;
}

static SCRow *optionRow(SCEditorPage *page, SCOption *option) {
    SCEditor *editor = page.editor;
    SCTweakSettings *settings = editor.settings;
    NSString *key = option.key, *value = [settings valueOfOption:key];
    __weak SCEditorPage *weakPage = page;
    void (^set)(NSString *) = ^(NSString *chosen) {
        [settings setOption:key value:chosen];
        [editor changed];
    };
    SCRow *row;
    if (option.kind == SCOptionSwitch) {
        row = [SCRow title:option.title on:value.boolValue toggled:^(BOOL on) { set(on ? @"1" : @"0"); [weakPage reload]; }];
    } else if (option.kind == SCOptionChoice) {
        NSMutableArray<NSString *> *choices = [option.choices mutableCopy], *titles = [option.choiceTitles mutableCopy];
        // Switched off inside a game, the menu could not be switched on again there.
        NSUInteger off = [key isEqualToString:@"overlay"] && editor.inGame ? [choices indexOfObject:@"off"] : NSNotFound;
        if (off != NSNotFound) { [choices removeObjectAtIndex:off]; [titles removeObjectAtIndex:off]; }
        row = [SCRow title:option.title value:[option titleForValue:value] opens:^UIViewController *{
            NSUInteger selected = [choices indexOfObject:[settings valueOfOption:key]];
            return [[SCChoicePage alloc] initWithEditor:editor title:option.title choices:titles details:nil
                                               selected:selected == NSNotFound ? -1 : (NSInteger)selected
                                                 chosen:^(NSInteger index) { set(choices[(NSUInteger)index]); }];
        } from:page];
    } else {
        row = [SCRow title:option.title number:value.doubleValue from:option.minimum to:option.maximum step:option.step
                      text:^(double number) { return [NSString stringWithFormat:@"%g%@", number, option.unit]; }
                      slid:^(double number, BOOL finished) {
            [settings setOption:key value:[NSString stringWithFormat:@"%.10g", number]];
            [editor changing:finished];
            if (finished) [weakPage reload];
        }];
        row.typedMinimum = option.lowest;
        row.typedMaximum = option.highest;
    }
    row.identifier = key;
    row.detail = option.detail;
    if (editor.inGame && option.needsRestart) {
        NSString *later = SCText(@"重新打开游戏后生效", @"Takes effect when the game is opened again");
        row.detail = option.detail ? [NSString stringWithFormat:SCText(@"%@；%@", @"%@. %@"), option.detail, later] : later;
    }
    row.changed = ![value isEqualToString:option.defaultValue];
    row.reset = ^{ set(nil); };
    return row;
}

#pragma mark - Home

NSString *SCChangesText(NSInteger changes) {
    if (!changes) return nil;
    return changes == 1 ? SCText(@"1 处改动", @"1 Change") : [NSString stringWithFormat:SCText(@"%ld 处改动", @"%ld Changes"), (long)changes];
}

// The option that stands on the gyro's page, because it is about whose gyro a game reads.
static NSString *const kMotionOption = @"cm";

static BOOL optionChanged(SCTweakSettings *settings, NSString *key) {
    return ![[settings valueOfOption:key] isEqualToString:[SCTweakSettings optionForKey:key].defaultValue];
}

@implementation SCHomePage

- (SCPlace)place { return self.editor.place; }
- (BOOL)namesPlace { return NO; }

- (SCRow *)pageRow:(NSString *)title symbol:(NSString *)symbol detail:(NSString *)detail sources:(NSArray<NSNumber *> *)sources {
    SCEditor *editor = self.editor;
    NSInteger changes = 0;
    for (NSNumber *source in sources) {
        changes += [editor.settings changesOfSource:(SCSource)source.intValue];
        if (source.intValue == SCSourceGyro) changes += optionChanged(editor.settings, kMotionOption);
    }
    SCRow *row = [SCRow title:title value:SCChangesText(changes)
                        opens:^{ return [[SCSourcesPage alloc] initWithEditor:editor title:title sources:sources]; } from:self];
    row.changed = changes > 0;
    row.symbol = symbol;
    row.detail = detail;
    row.identifier = [@"page." stringByAppendingString:@(SCSourceKey((SCSource)sources.lastObject.intValue))];
    return row;
}

- (SCRow *)optionsRow:(NSUInteger)index symbol:(NSString *)symbol detail:(NSString *)detail {
    SCEditor *editor = self.editor;
    SCOptionSection *section = [SCTweakSettings optionSections][index];
    NSInteger changes = 0;
    for (SCOption *option in section.options) changes += optionChanged(editor.settings, option.key);
    SCRow *row = [SCRow title:section.title value:SCChangesText(changes)
                        opens:^{ return [[SCOptionsPage alloc] initWithEditor:editor section:section]; } from:self];
    row.changed = changes > 0;
    row.symbol = symbol;
    row.detail = detail;
    row.identifier = [NSString stringWithFormat:@"options.%lu", (unsigned long)index];
    return row;
}

- (SCRow *)laterRow:(NSString *)title symbol:(NSString *)symbol {
    SCRow *row = [SCRow title:title value:SCText(@"以后的版本", @"In a Later Version") action:nil];
    row.symbol = symbol;
    row.dimmed = YES;
    return row;
}

// Leads to the sets and layers there are.
- (SCRow *)setsRow:(NSString *)title value:(NSString *)value symbol:(NSString *)symbol {
    SCEditor *editor = self.editor;
    SCRow *row = [SCRow title:title value:value opens:^{ return [[SCSetsPage alloc] initWithEditor:editor]; } from:self];
    row.symbol = symbol;
    return row;
}

- (NSArray<SCFormSection *> *)buildSections {
    SCEditor *editor = self.editor;
    SCTweakSettings *settings = editor.settings;
    id<SCEditorHost> host = editor.host;
    self.title = homeTitle();       // the language is changed on this page
    NSMutableArray<SCFormSection *> *sections = [NSMutableArray array];
    if ([host respondsToSelector:@selector(editorTopSections:)]) [sections addObjectsFromArray:[host editorTopSections:self]];

    BOOL layer = settings.layer >= 0;
    NSString *place = [editor titleOfPlace:editor.place];
    if (place) {
        SCRow *now = [self setsRow:SCText(@"正在编辑", @"Editing") value:place symbol:layer ? SCLayerSymbol : SCSetSymbol];
        now.changed = layer;
        now.identifier = @"place";
        [sections addObject:[SCFormSection header:nil footer:layer ? SCText(@"动作层里没有改过的，都和动作集一样。", @"What you do not change in a layer is as in its action set.") : nil rows:@[now]]];
    }

    NSMutableArray<SCRow *> *quick = [NSMutableArray array];
    if (!layer) {
        SCLayoutTemplate *template = settings.currentTemplate;
        SCRow *templates = [SCRow title:SCText(@"模板", @"Template") value:template ? template.title : SCText(@"自己改过的", @"Your Own")
                                  opens:^{ return [[SCTemplatesPage alloc] initWithEditor:editor title:SCText(@"模板", @"Templates")]; } from:self];
        templates.identifier = @"templates";
        [quick addObject:templates];
    }
    [quick addObject:behaviorRow(self, SCSourceRightPad, SCSourceTitle(SCSourceRightPad))];
    if (settings.layout->behavior[SCSourceRightPad] == SCBehaviorAsJoystick) {
        SCRow *speed = settingRow(self, SCSourceRightPad, SCSetSensitivity, nil);
        speed.title = SCText(@"转视角的灵敏度", @"Camera Sensitivity");
        speed.detail = nil;
        [quick addObject:speed];
    }
    [quick addObject:behaviorRow(self, SCSourceLeftPad, SCSourceTitle(SCSourceLeftPad))];
    for (int input = SCInputL4; input <= SCInputR5; input++) [quick addObjectsFromArray:SCInputRows(self, (SCInput)input)];
    [sections addObject:[SCFormSection header:SCText(@"快捷设置", @"Quick Settings")
                                       footer:SCText(@"点名称选要按的键，点齿轮设置长按、双击、连发等。背键默认是它们自己的信号，很多游戏不认识，映射到普通按键就能用。",
                                                     @"Tap a name to choose what it presses, and the gear for long press, double press, turbo and more. By default the back buttons send signals of their own, which many games do not know. Mapped to ordinary buttons they work everywhere.")
                                         rows:quick]];

    SCRow *sets = [self setsRow:SCText(@"动作集", @"Action Sets") value:nil symbol:SCSetSymbol];
    sets.detail = SCSetsText(settings.profile) ?: SCText(@"几套布局用按键切换，还可以叠加动作层", @"Several layouts to change between with a button, and layers on top of them");
    sets.identifier = @"page.sets";
    [sections addObject:[SCFormSection header:SCText(@"编辑布局", @"Edit Layout") footer:nil rows:@[
        [self pageRow:SCSourceTitle(SCSourceButtons) symbol:@"circle.grid.cross"
               detail:SCText(@"ABXY、肩键、背键、握把、菜单键", @"ABXY, bumpers, back buttons, grips, menu buttons") sources:@[@(SCSourceButtons)]],
        [self pageRow:SCSourceTitle(SCSourceDpad) symbol:@"dpad" detail:nil sources:@[@(SCSourceDpad)]],
        [self pageRow:SCText(@"扳机", @"Triggers") symbol:@"arrow.down.to.line"
               detail:SCText(@"行程、轻扣、扣到底", @"Range, soft pull, full pull") sources:@[@(SCSourceRightTrigger), @(SCSourceLeftTrigger)]],
        [self pageRow:SCText(@"摇杆", @"Sticks") symbol:@"l.joystick"
               detail:SCText(@"死区、曲线、按下和触摸", @"Dead zone, curve, click and touch") sources:@[@(SCSourceRightStick), @(SCSourceLeftStick)]],
        [self pageRow:SCText(@"触控板", @"Trackpads") symbol:@"rectangle.dashed"
               detail:SCText(@"滑动、摇杆、十字键或按键", @"Sliding, stick, d-pad or buttons") sources:@[@(SCSourceRightPad), @(SCSourceLeftPad)]],
        [self pageRow:SCSourceTitle(SCSourceGyro) symbol:@"gyroscope"
               detail:SCText(@"独立的体感输入，也可以推摇杆或当按键", @"Motion input of its own. It can also push a stick or press buttons") sources:@[@(SCSourceGyro)]],
        sets,
        [self laterRow:SCText(@"虚拟菜单", @"Virtual Menus") symbol:@"circle.grid.3x3"],
    ]]];
    SCRow *language = optionRow(self, [SCTweakSettings optionForKey:@"language"]);
    language.symbol = @"globe";
    [sections addObject:[SCFormSection header:SCText(@"手柄", @"Controller") footer:nil rows:@[
        [self optionsRow:0 symbol:@"gamecontroller" detail:SCText(@"游戏里显示为什么、死区、悬浮菜单", @"What games see, dead zone, floating menu")],
        [self optionsRow:1 symbol:@"waveform" detail:SCText(@"游戏震动和触控板震感", @"Game rumble and trackpad haptics")],
        language,
    ]]];

    __weak SCHomePage *weakSelf = self;
    SCRow *copy = [SCRow button:SCText(@"复制全部设置", @"Copy All Settings") action:^(UIView *source) {
        [UIPasteboard generalPasteboard].string = settings.configurationText;
        [weakSelf alert:SCText(@"已复制", @"Copied")
                message:SCText(@"在测试 App 或别的游戏的悬浮菜单里选“粘贴设置”，就能用上同样的设置。",
                               @"Choose “Paste Settings” in the test app or in the floating menu of another game to use the same settings there.")];
    }];
    SCRow *paste = [SCRow button:SCText(@"粘贴设置", @"Paste Settings") action:^(UIView *source) { [weakSelf paste]; }];
    copy.identifier = @"copy";
    paste.identifier = @"paste";
    NSMutableArray<SCRow *> *transfer = [NSMutableArray arrayWithObjects:copy, paste, nil];
    NSString *about = SCText(@"也可以用 Steam 的手柄布局：复制布局文件（.vdf）里的全部文字，再选“粘贴设置”。在电脑上，从 Steam 导出的个人布局在 Steam 文件夹的 userdata/你的编号/241100/remote/controller_config 里。",
                             @"Controller layouts from Steam work too: copy the whole text in the layout's file (.vdf) and choose “Paste Settings”. On a computer, the personal layouts you have exported from Steam are in its folder, under userdata/your number/241100/remote/controller_config.");
    if ([host respondsToSelector:@selector(editorAskForFile:)]) {
        // LiveContainer runs an app under a name the system does not know, and then the file
        // dialog may never hand over what was chosen: nothing is told to the app.
        about = [about stringByAppendingString:SCText(@"\n\n在 LiveContainer 里选了文件、点“打开”却没有反应时，在它给这个 App 的设置里打开“修复文件导入”，或者改用复制和粘贴。",
                                                      @"\n\nIf you choose a file in LiveContainer and “Open” does nothing, switch on “Fix File Picker” in its settings for this app, or copy and paste the text instead.")];
        SCRow *import = [SCRow button:SCText(@"从文件导入…", @"Import from a File…") action:^(UIView *source) { [weakSelf import]; }];
        import.identifier = @"import";
        [transfer addObject:import];
    }
    [sections addObject:[SCFormSection header:SCText(@"复制和导入", @"Copy and Import") footer:about rows:transfer]];
    if ([host respondsToSelector:@selector(editorBottomSections:)]) [sections addObjectsFromArray:[host editorBottomSections:self]];
    return sections;
}

- (void)paste {
    [self take:[UIPasteboard generalPasteboard].string
           ask:SCText(@"使用剪贴板里的设置？", @"Use the Settings on the Clipboard?")
          none:SCText(@"剪贴板里没有手柄设置", @"No Controller Settings on the Clipboard")
          hint:SCText(@"先在测试 App 或别的游戏的悬浮菜单里选“复制全部设置”，或者复制一个 Steam 手柄布局文件（.vdf）的全部文字。",
                      @"Choose “Copy All Settings” in the test app or in the floating menu of another game first, or copy the whole text in the file of a Steam controller layout (.vdf).")];
}

- (void)import {
    __weak SCHomePage *weakSelf = self;
    [self.editor.host editorAskForFile:^(NSString *text, NSString *problem) {
        if (!text) { [weakSelf alert:SCText(@"无法读取这个文件", @"The File Cannot Be Read") message:problem]; return; }
        [weakSelf take:text
                   ask:SCText(@"使用这个文件里的设置？", @"Use the Settings in This File?")
                  none:SCText(@"这个文件里没有手柄设置", @"No Controller Settings in This File")
                  hint:SCText(@"要选 SCTweak.conf，或者 Steam 的手柄布局文件（.vdf）。", @"Choose an SCTweak.conf, or the file of a Steam controller layout (.vdf).")];
    }];
}

// Settings that came as text: the tweak's own, or a controller layout from Steam.
- (void)take:(NSString *)text ask:(NSString *)question none:(NSString *)none hint:(NSString *)hint {
    // Any text can be on the clipboard, a whole book as well.
    if ([text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 4 << 20) {
        [self alert:none message:SCText(@"内容太多了，不会是手柄设置。", @"It is too large to be controller settings.")];
        return;
    }
    if ([SCImportPage knows:text]) {
        SCImportPage *page = [[SCImportPage alloc] initWithEditor:self.editor text:text];
        if (page) [self push:page];
        else [self alert:SCText(@"这个 Steam 布局不完整", @"This Steam Layout Is Incomplete")
                 message:SCText(@"要整个文件的内容，从第一行到最后一行。", @"The whole of the file is needed, from its first line to its last.")];
        return;
    }
    NSMutableArray<NSString *> *problems = [NSMutableArray array];
    SCTweakSettings *pasted = [SCTweakSettings new];
    if (text.length) [pasted applyConfigurationText:text problems:problems];
    // Text that is something else altogether has no line that is understood.
    BOOL ours = [text containsString:@"SCTweak"] || ![pasted isEqualToSettings:[SCTweakSettings new]];
    if (!text.length || !ours) { [self alert:none message:hint]; return; }
    NSString *message = SCText(@"现在的全部设置会被替换。", @"All present settings are replaced.");
    if (problems.count) {
        NSArray *shown = problems.count > 5 ? [problems subarrayWithRange:NSMakeRange(0, 5)] : problems;
        message = [message stringByAppendingFormat:SCText(@"\n有 %lu 行没看懂，会跳过：\n%@", @"\nLines that are not understood and are left out: %lu\n%@"), (unsigned long)problems.count, [shown componentsJoinedByString:@"\n"]];
    }
    __weak SCHomePage *weakSelf = self;
    [self confirm:question message:message action:SCText(@"使用", @"Use") destructive:NO then:^{
        SCEditor *editor = weakSelf.editor;
        SCTweakSettings *settings = editor.settings;
        NSString *overlay = [settings valueOfOption:@"overlay"], *language = [settings valueOfOption:@"language"];
        [settings resetToDefaults];
        [settings applyConfigurationText:text problems:nil];
        // Whoever made them may read another language than whoever uses them.
        [settings setOption:@"language" value:language];
        // Switched off inside a game, the menu could not be switched on again there.
        if (editor.inGame && [[settings valueOfOption:@"overlay"] isEqualToString:@"off"]) [settings setOption:@"overlay" value:overlay];
        [editor changed];
        [weakSelf reload];
    }];
}

@end

#pragma mark - Templates

@implementation SCTemplatesPage

- (NSArray<SCFormSection *> *)buildSections {
    SCTweakSettings *settings = self.editor.settings;
    SCLayoutTemplate *current = settings.currentTemplate;
    __weak SCTemplatesPage *weakSelf = self;
    NSMutableArray<SCRow *> *rows = [NSMutableArray array];
    for (SCLayoutTemplate *template in [SCTweakSettings templates]) {
        SCRow *row = [SCRow title:template.title value:nil action:^(UIView *source) {
            void (^use)(void) = ^{
                [settings useTemplate:template];
                [weakSelf.editor changed];
                [weakSelf.navigationController popViewControllerAnimated:YES];
            };
            if (settings.currentTemplate) use();
            else [weakSelf confirm:[NSString stringWithFormat:SCText(@"换成“%@”？", @"Change to “%@”?"), template.title]
                           message:SCText(@"你自己改过的布局会被替换。陀螺仪、动作层、震动等其他设置不变。",
                                          @"The layout you changed yourself is replaced. Gyro, layers, rumble and the other settings stay as they are.")
                            action:SCText(@"换", @"Change") destructive:YES then:use];
        }];
        row.detail = template.detail;
        row.checked = template == current;
        [rows addObject:row];
    }
    return @[[SCFormSection header:nil footer:SCText(@"选一个最接近的开始，再改成自己的。", @"Start with the closest one and make it your own.") rows:rows]];
}

@end

#pragma mark - Choices

@implementation SCChoicePage {
    NSArray<NSString *> *_choices, *_details;
    NSInteger _selected;
    void (^_chosen)(NSInteger);
}

- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title choices:(NSArray<NSString *> *)choices
                       details:(NSArray<NSString *> *)details selected:(NSInteger)selected chosen:(void (^)(NSInteger))chosen {
    if ((self = [super initWithEditor:editor title:title])) {
        _choices = choices;
        _details = details;
        _selected = selected;
        _chosen = [chosen copy];
    }
    return self;
}

- (NSArray<SCFormSection *> *)buildSections {
    __weak SCChoicePage *weakSelf = self;
    NSMutableArray<SCRow *> *rows = [NSMutableArray array];
    [_choices enumerateObjectsUsingBlock:^(NSString *title, NSUInteger i, BOOL *stop) {
        SCRow *row = [SCRow title:title value:nil action:^(UIView *source) {
            SCChoicePage *page = weakSelf;
            if (!page) return;
            page->_chosen((NSInteger)i);
            if (!page.staysOpen) [page.navigationController popViewControllerAnimated:YES];
        }];
        row.detail = i < self->_details.count ? self->_details[i] : nil;
        row.checked = (NSInteger)i == self->_selected;
        row.leads = self.staysOpen;
        [rows addObject:row];
    }];
    NSArray<SCFormSection *> *choices = @[[SCFormSection header:nil footer:nil rows:rows]];
    return self.more ? [choices arrayByAddingObjectsFromArray:self.more(self)] : choices;
}

@end

#pragma mark - Options

@implementation SCOptionsPage {
    SCOptionSection *_section;
}

- (instancetype)initWithEditor:(SCEditor *)editor section:(SCOptionSection *)section {
    if ((self = [super initWithEditor:editor title:section.title])) _section = section;
    return self;
}

// Whether the option does anything with the others as they are.
- (BOOL)applies:(NSString *)key {
    SCTweakSettings *settings = self.editor.settings;
    if ([key isEqualToString:@"rumbleStrength"]) return [settings valueOfOption:@"rumble"].boolValue;
    if ([key isEqualToString:@"padHapticStrength"] || [key isEqualToString:@"padTickDistance"]) return [settings valueOfOption:@"padHaptics"].boolValue;
    if ([key isEqualToString:@"setNotice"]) return settings.hasSets && ![[settings valueOfOption:@"overlay"] isEqualToString:@"off"];
    return YES;
}

- (NSArray<SCFormSection *> *)buildSections {
    NSMutableArray<SCRow *> *rows = [NSMutableArray array];
    for (SCOption *option in _section.options) if ([self applies:option.key]) [rows addObject:optionRow(self, option)];
    return @[[SCFormSection header:nil footer:_section.footer rows:rows]];
}

@end

#pragma mark - Sources

@implementation SCSourcesPage {
    NSArray<NSNumber *> *_sources;
}

- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title sources:(NSArray<NSNumber *> *)sources {
    if ((self = [super initWithEditor:editor title:title])) _sources = sources;
    return self;
}

- (SCFormSection *)header:(NSString *)header footer:(NSString *)footer inputs:(NSArray<NSNumber *> *)inputs {
    NSMutableArray<SCRow *> *rows = [NSMutableArray array];
    for (NSNumber *input in inputs) [rows addObjectsFromArray:SCInputRows(self, (SCInput)input.intValue)];
    return [SCFormSection header:header footer:footer rows:rows];
}

- (NSArray<SCFormSection *> *)buttonSections {
    return @[
        [self header:SCText(@"主按键", @"Face Buttons") footer:nil inputs:@[@(SCInputA), @(SCInputB), @(SCInputX), @(SCInputY)]],
        [self header:SCText(@"肩键", @"Bumpers") footer:nil inputs:@[@(SCInputLB), @(SCInputRB)]],
        [self header:SCText(@"背键", @"Back Buttons")
              footer:SCText(@"默认是背键自己的信号（Elite 手柄的拨片），很多游戏不认识。",
                            @"By default they send signals of their own, the paddles of an Elite controller, which many games do not know.")
              inputs:@[@(SCInputL4), @(SCInputR4), @(SCInputL5), @(SCInputR5)]],
        [self header:SCText(@"握把", @"Grips") footer:SCText(@"手掌贴着握把时就算按下。", @"Pressed while a hand is on the grip.") inputs:@[@(SCInputLGrip), @(SCInputRGrip)]],
        [self header:SCText(@"菜单键", @"Menu Buttons")
              footer:SCText(@"“…”键默认打开和收起游戏里的悬浮菜单。", @"By default the “…” button opens and closes the floating menu in a game.")
              inputs:@[@(SCInputView), @(SCInputMenu), @(SCInputSteam), @(SCInputQAM)]],
    ];
}

// The layers of the set that are about this source alone: what Steam calls its mode shifts.
- (NSArray<SCRow *> *)modeShiftsOf:(SCSource)source {
    SCEditor *editor = self.editor;
    SCTweakSettings *settings = editor.settings;
    const SCActionSet *set = settings.profile->sets[settings.set];
    NSMutableArray<SCRow *> *rows = [NSMutableArray array];
    __weak SCSourcesPage *weakSelf = self;
    for (int layer = 0; settings.layer < 0 && layer < set->layerCount; layer++) {
        if ([settings onlySourceOfLayer:layer inSet:settings.set] != source) continue;
        SCPlace place = { settings.set, layer };
        const SCLayer *changes = set->layers[layer];
        SCBehavior behavior = (SCBehavior)(changes->ownBehavior[source] ? changes->layout.behavior[source] : set->layout.behavior[source]);
        NSString *held = SCLayerHolders(settings, place);
        SCRow *row = [SCRow title:held ? [NSString stringWithFormat:SCText(@"按住 %@ 时", @"While %@ Is Held"), held] : SCLayerTitle(settings.profile, place.set, layer)
                            value:SCBehaviorTitle(source, behavior) opens:^{
            SCSourcesPage *page = [[SCSourcesPage alloc] initWithEditor:editor title:SCSourceTitle(source) sources:@[@(source)]];
            page.place = place;
            return page;
        } from:self];
        row.detail = held ? SCLayerTitle(settings.profile, place.set, layer) : nil;
        row.hasGear = YES;
        row.gearAction = ^(UIView *view) { [weakSelf push:[[SCLayerPage alloc] initWithEditor:editor place:place]]; };
        row.identifier = [NSString stringWithFormat:@"%s.layer%d", SCSourceKey(source), layer + 1];
        [rows addObject:row];
    }
    return rows;
}

- (SCFormSection *)sectionOf:(SCSource)source {
    SCTweakSettings *settings = self.editor.settings;
    SCBehavior behavior = (SCBehavior)settings.layout->behavior[source];
    NSMutableArray<SCRow *> *rows = [NSMutableArray arrayWithObject:behaviorRow(self, source, SCText(@"用法", @"Behavior"))];
    // What belongs to this behavior first, then the click, the touch and the ring.
    NSMutableArray<NSNumber *> *inputs = [NSMutableArray array];
    NSUInteger own = 0;
    for (int input = 0; input < SCInputCount; input++) {
        if (SCInputSource((SCInput)input) != source || !SCInputExists((SCInput)input, behavior)) continue;
        if (SCInputExists((SCInput)input, SCBehaviorJoystick)) [inputs addObject:@(input)];
        else [inputs insertObject:@(input) atIndex:own++];
    }
    for (NSNumber *input in inputs) [rows addObjectsFromArray:SCInputRows(self, (SCInput)input.intValue)];
    [rows addObjectsFromArray:[self modeShiftsOf:source]];
    NSString *footer = nil;
    if (settings.layer >= 0 && _sources.count == 1) footer = SCLayerSummary(settings, self.place);
    return [SCFormSection header:_sources.count > 1 ? SCSourceTitle(source) : nil footer:footer rows:rows];
}

- (SCFormSection *)swapSection:(NSString *)title footer:(NSString *)footer {
    __weak SCSourcesPage *weakSelf = self;
    SCSource source = (SCSource)_sources[0].intValue;
    SCRow *swap = [SCRow button:title action:^(UIView *view) {
        [weakSelf.editor.settings swapSidesOf:source];
        [weakSelf.editor changed];
        [weakSelf reload];
    }];
    swap.identifier = @"swap";
    return [SCFormSection header:nil footer:footer rows:@[swap]];
}

- (NSArray<SCFormSection *> *)buildSections {
    if (_sources[0].intValue == SCSourceButtons) {
        return [[self buttonSections] arrayByAddingObject:[self swapSection:SCText(@"左右对调", @"Swap Left and Right")
                                                                     footer:SCText(@"左右两边的肩键、背键和握把互换各自的指令。", @"The bumpers, back buttons and grips of the two sides exchange their commands.")]];
    }
    NSMutableArray<SCFormSection *> *sections = [NSMutableArray array];
    for (NSNumber *source in _sources) [sections addObject:[self sectionOf:(SCSource)source.intValue]];
    if (_sources.count > 1) {
        [sections addObject:[self swapSection:SCText(@"左右对调", @"Swap Left and Right")
                                       footer:SCText(@"左右两边互换用法、设置和指令。", @"The two sides exchange their behavior, settings and commands.")]];
    }
    if (_sources[0].intValue == SCSourceGyro) {
        [sections addObject:[SCFormSection header:SCText(@"体感", @"Motion")
                                           footer:SCText(@"不管上面选什么，读取手柄体感的游戏都能直接收到它。推摇杆默认关闭：自带陀螺仪瞄准的游戏不需要，两样同时用反而会打架。",
                                                         @"Whatever is chosen above, games that read the controller's motion get it. Pushing a stick is off by default: games with gyro aiming do not need it, and the two would get in each other's way.")
                                             rows:@[optionRow(self, [SCTweakSettings optionForKey:kMotionOption])]]];
    }
    return sections;
}

@end

#pragma mark - The settings of a source

@implementation SCSourceSettingsPage {
    SCSource _source;
    SCSurfaceView *_picture;
}

- (instancetype)initWithEditor:(SCEditor *)editor source:(SCSource)source {
    if ((self = [super initWithEditor:editor title:[NSString stringWithFormat:SCText(@"%@的设置", @"%@ Settings"), SCSourceTitle(source)]])) {
        _source = source;
        _picture = [[SCSurfaceView alloc] initWithSource:source controls:editor.controls];
    }
    return self;
}

// The setting the picture goes with: it stands above the group that has it.
- (SCSettingID)pictureSetting {
    const SCLayout *layout = self.editor.settings.layout;
    switch (layout->behavior[_source]) {
        case SCBehaviorTrigger:        return SCSetTriggerThreshold;
        case SCBehaviorDirectionalPad: return SCSetDeadZone;
        case SCBehaviorButtonPad:      return SCSetButtonRadius;
        case SCBehaviorAsJoystick:     return SCSetEdgeRadius;
        case SCBehaviorWheel:          return SCSetWheelStep;
        case SCBehaviorFlickStick:     return SCSetFlickRadius;
        case SCBehaviorSwipe:          return SCSetSwipeDistance;
        default:                       return SCSettingApplies(layout, _source, SCSetFloatingRange) ? SCSetFloatingRange : SCSetDeadZoneSource;
    }
}

- (void)updatePicture { [_picture showLayout:self.editor.settings.layout stickDeadZone:[self.editor.settings valueOfOption:@"stickDeadZone"].doubleValue]; }

// Turns once around, to see whether the turning speed is the game's.
- (SCRow *)calibrationRow {
    __weak SCSourceSettingsPage *weakSelf = self;
    SCSource source = _source;
    SCRow *row = [SCRow button:SCText(@"试转一圈", @"Turn Once Around") action:^(UIView *view) {
        id<SCEditorHost> host = weakSelf.editor.host;
        if ([host editorTurnCamera:source degrees:360]) return;
        SCRawState state;
        NSString *why = SCText(@"游戏里正在用的动作集或动作层，不是你在编辑的这个。先用手柄换过去，再试一次。",
                               @"The game is using another action set or layer than the one you are editing. Change to it with the controller, then try again.");
        if ([host respondsToSelector:@selector(editorCopyControls:)] && ![host editorCopyControls:&state]) why = SCText(@"手柄没有连接。先连上手柄，再试一次。", @"The controller is not connected. Connect it, then try again.");
        [weakSelf alert:SCText(@"现在转不了", @"It Cannot Turn Now") message:why];
    }];
    row.detail = SCText(@"视角应该正好转一圈，回到原来的方向。没转够就把上面的速度调低，转过头就调高", @"The view should end up where it was. If it falls short, lower the speed above, if it goes too far, raise it");
    row.identifier = @"calibrate";
    return row;
}

- (NSArray<SCFormSection *> *)buildSections {
    SCEditor *editor = self.editor;
    SCTweakSettings *settings = editor.settings;
    SCLayout *layout = settings.layout;
    SCSource source = _source;
    BOOL calibrates = editor.inGame && [editor.host respondsToSelector:@selector(editorTurnCamera:degrees:)];
    __weak SCSourceSettingsPage *weakSelf = self;
    CGFloat height = [SCSurfaceView heightForSource:source layout:layout];
    SCSettingID pictured = [self pictureSetting];
    [self updatePicture];
    NSMutableArray<SCFormSection *> *sections = [NSMutableArray array];
    NSInteger changes = 0;
    for (SCSettingGroup *group in SCSettingGroups(source)) {
        NSMutableArray<SCRow *> *rows = [NSMutableArray array];
        BOOL hasPicture = NO;
        for (NSNumber *number in group.settings) {
            SCSettingID setting = (SCSettingID)number.intValue;
            if (!SCSettingApplies(layout, source, setting)) continue;
            SCRow *row = settingRow(self, source, setting, ^{ [weakSelf updatePicture]; });
            changes += row.changed;
            hasPicture = hasPicture || setting == pictured;
            [rows addObject:row];
            if (setting == SCSetTurnSpeed && calibrates) [rows addObject:[self calibrationRow]];
        }
        if (hasPicture && height > 0) [rows insertObject:[SCRow view:_picture height:height] atIndex:0];
        if (rows.count) [sections addObject:[SCFormSection header:group.title footer:nil rows:rows]];
    }
    if (changes) {
        SCRow *all = [SCRow button:settings.layer < 0 ? SCText(@"全部恢复默认", @"Reset All to Default") : SCText(@"全部和动作集一样", @"Make All as in the Set") action:^(UIView *view) {
            // Which settings matter depends on their values: decided before the first one changes.
            BOOL shown[SCSettingCount];
            const SCLayout *usual = settings.usual;
            for (int setting = 0; setting < SCSettingCount; setting++) shown[setting] = SCSettingApplies(layout, source, (SCSettingID)setting);
            for (int setting = 0; setting < SCSettingCount; setting++) {
                if (shown[setting]) SCLayoutSetValue(layout, source, (SCSettingID)setting, usual->values[source][setting]);
            }
            [editor changed];
            [weakSelf reload];
        }];
        all.destructive = YES;
        [sections addObject:[SCFormSection header:nil footer:nil rows:@[all]]];
    }
    return sections;
}

@end
