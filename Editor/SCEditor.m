// SCEditor — see SCEditor.h.

#import "SCEditor.h"

#import "SCCommandPages.h"
#import "SCLanguage.h"
#import "SCLayoutTitles.h"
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

// What some sources do: their behavior and the commands of their inputs.
@interface SCSourcesPage : SCEditorPage
- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title sources:(NSArray<NSNumber *> *)sources;
@end

@interface SCSourceSettingsPage : SCEditorPage
- (instancetype)initWithEditor:(SCEditor *)editor source:(SCSource)source;
@end

#pragma mark - The editor

static NSString *homeTitle(void) { return SCText(@"手柄映射", @"Controller Layout"); }

@implementation SCEditor

- (instancetype)initWithSettings:(SCTweakSettings *)settings inGame:(BOOL)inGame host:(id<SCEditorHost>)host {
    if ((self = [super init])) {
        _settings = settings;
        _inGame = inGame;
        _host = host;
        SCLanguageChoose([settings valueOfOption:@"language"]);
    }
    return self;
}

- (SCFormController *)homePage { return [[SCHomePage alloc] initWithEditor:self title:homeTitle()]; }

- (void)changed { [self changing:YES]; }
- (void)changing:(BOOL)finished {
    SCLanguageChoose([_settings valueOfOption:@"language"]);
    [_host editorChangedSettings:finished];
}

- (void)changeCommandsOf:(SCInput)input with:(void (^)(SCCommandList *))change {
    SCCommandList list;
    SCLayoutGetCommands(_settings.layout, input, &list);
    change(&list);
    SCLayoutSetCommands(_settings.layout, input, &list);
    [self changed];
}

- (BOOL (^)(SCRawState *))controls {
    if (![_host respondsToSelector:@selector(editorCopyControls:)]) return nil;
    __weak id<SCEditorHost> host = _host;
    return ^BOOL(SCRawState *state) { return [host editorCopyControls:state]; };
}

@end

@implementation SCEditorPage

- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title {
    if ((self = [super init])) {
        _editor = editor;
        self.title = title;
    }
    return self;
}

- (void)willType { if ([_editor.host respondsToSelector:@selector(editorWillType)]) [_editor.host editorWillType]; }
- (void)didType { if ([_editor.host respondsToSelector:@selector(editorDidType)]) [_editor.host editorDidType]; }

@end

#pragma mark - Rows several pages have

static UIViewController *behaviorPage(SCEditor *editor, SCSource source) {
    SCBehavior behaviors[SCBehaviorCount];
    int count = SCSourceBehaviors(source, behaviors, SCBehaviorCount);
    NSMutableArray<NSString *> *titles = [NSMutableArray array], *details = [NSMutableArray array];
    NSMutableArray<NSNumber *> *values = [NSMutableArray array];
    NSInteger selected = 0;
    for (int i = 0; i < count; i++) {
        if (behaviors[i] == editor.settings.layout->behavior[source]) selected = i;
        [titles addObject:SCBehaviorTitle(source, behaviors[i])];
        [details addObject:SCBehaviorDetail(source, behaviors[i])];
        [values addObject:@(behaviors[i])];
    }
    return [[SCChoicePage alloc] initWithEditor:editor title:[NSString stringWithFormat:SCText(@"%@的用法", @"%@ Behavior"), SCSourceTitle(source)]
                                        choices:titles details:details selected:selected chosen:^(NSInteger index) {
        SCLayoutSetBehavior(editor.settings.layout, source, (SCBehavior)values[(NSUInteger)index].intValue);
        [editor changed];
    }];
}

static BOOL hasSettings(const SCLayout *layout, SCSource source) {
    for (int setting = 0; setting < SCSettingCount; setting++) if (SCSettingApplies(layout, source, (SCSettingID)setting)) return YES;
    return NO;
}

static SCRow *behaviorRow(SCEditorPage *page, SCSource source, NSString *title) {
    SCEditor *editor = page.editor;
    SCLayout *layout = editor.settings.layout;
    SCRow *row = [SCRow title:title value:SCBehaviorTitle(source, (SCBehavior)layout->behavior[source])
                        opens:^{ return behaviorPage(editor, source); } from:page];
    row.changed = layout->behavior[source] != SCSourceDefaultBehavior(source);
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
    SCLayout *layout = editor.settings.layout;
    const SCSettingInfo *info = SCSettingInfoFor(setting);
    int value = layout->values[source][setting], usual = SCSettingDefault(source, setting);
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
    } else {
        row = [SCRow title:title number:value from:info->minimum to:info->maximum step:info->step
                      text:^(double number) { return SCSettingValueText(setting, (int)number); }
                      slid:^(double number, BOOL finished) {
            SCLayoutSetValue(layout, source, setting, (int)lround(number));
            [editor changing:finished];
            if (moved) moved();
            if (finished) [weakPage reload];
        }];
    }
    row.identifier = [NSString stringWithFormat:@"%s%s", SCSourceKey(source), info->key];
    row.detail = SCSettingDetail(source, setting);
    row.changed = value != usual;
    row.reset = ^{
        SCLayoutSetValue(layout, source, setting, usual);
        [editor changed];
    };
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

static NSString *changesText(NSInteger changes) {
    if (!changes) return nil;
    return changes == 1 ? SCText(@"1 处改动", @"1 Change") : [NSString stringWithFormat:SCText(@"%ld 处改动", @"%ld Changes"), (long)changes];
}

@implementation SCHomePage

- (SCRow *)pageRow:(NSString *)title symbol:(NSString *)symbol detail:(NSString *)detail sources:(NSArray<NSNumber *> *)sources {
    SCEditor *editor = self.editor;
    NSInteger changes = 0;
    for (NSNumber *source in sources) changes += [editor.settings changesOfSource:(SCSource)source.intValue];
    SCRow *row = [SCRow title:title value:changesText(changes)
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
    for (SCOption *option in section.options) changes += ![[editor.settings valueOfOption:option.key] isEqualToString:option.defaultValue];
    SCRow *row = [SCRow title:section.title value:changesText(changes)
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

- (NSArray<SCFormSection *> *)buildSections {
    SCEditor *editor = self.editor;
    SCTweakSettings *settings = editor.settings;
    id<SCEditorHost> host = editor.host;
    self.title = homeTitle();       // the language is changed on this page
    NSMutableArray<SCFormSection *> *sections = [NSMutableArray array];
    if ([host respondsToSelector:@selector(editorTopSections:)]) [sections addObjectsFromArray:[host editorTopSections:self]];

    NSMutableArray<SCRow *> *quick = [NSMutableArray array];
    SCLayoutTemplate *template = settings.currentTemplate;
    SCRow *templates = [SCRow title:SCText(@"模板", @"Template") value:template ? template.title : SCText(@"自己改过的", @"Your Own")
                              opens:^{ return [[SCTemplatesPage alloc] initWithEditor:editor title:SCText(@"模板", @"Templates")]; } from:self];
    templates.identifier = @"templates";
    [quick addObject:templates];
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
        [self optionsRow:2 symbol:@"gyroscope" detail:SCText(@"独立的体感输入", @"Motion input of its own")],
        [self laterRow:SCText(@"虚拟菜单", @"Virtual Menus") symbol:@"circle.grid.3x3"],
        [self laterRow:SCText(@"动作集", @"Action Sets") symbol:@"square.stack.3d.up"],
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
    [sections addObject:[SCFormSection header:SCText(@"搬到别处", @"Take Them Elsewhere") footer:nil rows:@[copy, paste]]];
    if ([host respondsToSelector:@selector(editorBottomSections:)]) [sections addObjectsFromArray:[host editorBottomSections:self]];
    return sections;
}

- (void)paste {
    NSString *text = [UIPasteboard generalPasteboard].string;
    NSMutableArray<NSString *> *problems = [NSMutableArray array];
    SCTweakSettings *pasted = [SCTweakSettings new];
    if (text.length) [pasted applyConfigurationText:text problems:problems];
    // Text that is something else altogether has no line that is understood.
    BOOL ours = [text containsString:@"SCTweak"] || ![pasted isEqualToSettings:[SCTweakSettings new]];
    if (!text.length || !ours) {
        [self alert:SCText(@"剪贴板里没有手柄设置", @"No Controller Settings on the Clipboard")
            message:SCText(@"先在测试 App 或别的游戏的悬浮菜单里选“复制全部设置”。",
                           @"Choose “Copy All Settings” in the test app or in the floating menu of another game first.")];
        return;
    }
    NSString *message = SCText(@"现在的全部设置会被替换。", @"All present settings are replaced.");
    if (problems.count) {
        NSArray *shown = problems.count > 5 ? [problems subarrayWithRange:NSMakeRange(0, 5)] : problems;
        message = [message stringByAppendingFormat:SCText(@"\n有 %lu 行没看懂，会跳过：\n%@", @"\nLines that are not understood and are left out: %lu\n%@"), (unsigned long)problems.count, [shown componentsJoinedByString:@"\n"]];
    }
    __weak SCHomePage *weakSelf = self;
    [self confirm:SCText(@"使用剪贴板里的设置？", @"Use the Settings on the Clipboard?") message:message action:SCText(@"使用", @"Use") destructive:NO then:^{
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
                           message:SCText(@"你自己改过的布局会被替换。陀螺仪、震动等其他设置不变。",
                                          @"The layout you changed yourself is replaced. Gyro, rumble and the other settings stay as they are.")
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
            [page.navigationController popViewControllerAnimated:YES];
        }];
        row.detail = i < self->_details.count ? self->_details[i] : nil;
        row.checked = (NSInteger)i == self->_selected;
        [rows addObject:row];
    }];
    return @[[SCFormSection header:nil footer:nil rows:rows]];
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
    if ([key hasPrefix:@"gyroStick"] && ![key isEqualToString:@"gyroStick"]) {
        NSString *mode = [settings valueOfOption:@"gyroStick"];
        if ([mode isEqualToString:@"off"]) return NO;
        return ![key isEqualToString:@"gyroStickButton"] || ![mode isEqualToString:@"always"];
    }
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

- (SCFormSection *)sectionOf:(SCSource)source {
    SCLayout *layout = self.editor.settings.layout;
    SCBehavior behavior = (SCBehavior)layout->behavior[source];
    NSMutableArray<SCRow *> *rows = [NSMutableArray arrayWithObject:behaviorRow(self, source, SCText(@"用法", @"Behavior"))];
    // The directions first, then the click, the touch and the ring.
    NSMutableArray<NSNumber *> *inputs = [NSMutableArray array];
    NSUInteger directions = 0;
    for (int input = 0; input < SCInputCount; input++) {
        if (SCInputSource((SCInput)input) != source || !SCInputExists((SCInput)input, behavior)) continue;
        BOOL direction = source != SCSourceDpad && !SCInputExists((SCInput)input, SCBehaviorJoystick) && SCInputExists((SCInput)input, SCBehaviorButtonPad);
        if (direction) [inputs insertObject:@(input) atIndex:directions++];
        else [inputs addObject:@(input)];
    }
    for (NSNumber *input in inputs) [rows addObjectsFromArray:SCInputRows(self, (SCInput)input.intValue)];
    return [SCFormSection header:_sources.count > 1 ? SCSourceTitle(source) : nil footer:nil rows:rows];
}

- (NSArray<SCFormSection *> *)buildSections {
    if (_sources.count == 1 && _sources[0].intValue == SCSourceButtons) return [self buttonSections];
    NSMutableArray<SCFormSection *> *sections = [NSMutableArray array];
    for (NSNumber *source in _sources) [sections addObject:[self sectionOf:(SCSource)source.intValue]];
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
        default:                       return SCSettingApplies(layout, _source, SCSetFloatingRange) ? SCSetFloatingRange : SCSetDeadZoneSource;
    }
}

- (void)updatePicture { [_picture showLayout:self.editor.settings.layout stickDeadZone:[self.editor.settings valueOfOption:@"stickDeadZone"].doubleValue]; }

- (NSArray<SCFormSection *> *)buildSections {
    SCEditor *editor = self.editor;
    SCLayout *layout = editor.settings.layout;
    SCSource source = _source;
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
        }
        if (hasPicture && height > 0) [rows insertObject:[SCRow view:_picture height:height] atIndex:0];
        if (rows.count) [sections addObject:[SCFormSection header:group.title footer:nil rows:rows]];
    }
    if (changes) {
        SCRow *all = [SCRow button:SCText(@"全部恢复默认", @"Reset All to Default") action:^(UIView *view) {
            // Which settings matter depends on their values: decided before the first one changes.
            BOOL shown[SCSettingCount];
            for (int setting = 0; setting < SCSettingCount; setting++) shown[setting] = SCSettingApplies(layout, source, (SCSettingID)setting);
            for (int setting = 0; setting < SCSettingCount; setting++) {
                if (shown[setting]) SCLayoutSetValue(layout, source, (SCSettingID)setting, SCSettingDefault(source, (SCSettingID)setting));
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
