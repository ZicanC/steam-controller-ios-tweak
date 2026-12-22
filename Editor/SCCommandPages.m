// SCCommandPages — see SCCommandPages.h.

#import "SCCommandPages.h"

#import "SCLanguage.h"
#import "SCLayoutTitles.h"
#import "SCSetPages.h"
#include "SCEngine.h"

static BOOL isHeld(uint8_t type) { return type == SCPressRegular || type == SCPressLong || type == SCPressDouble || type == SCPressChord; }
static BOOL isTimed(uint8_t type) { return type == SCPressLong || type == SCPressDouble; }

#pragma mark - Rows and the gear's menu

static UIAction *item(NSString *title, NSString *symbol, UIMenuElementAttributes attributes, void (^action)(void)) {
    UIAction *a = [UIAction actionWithTitle:title image:symbol ? [UIImage systemImageNamed:symbol] : nil identifier:nil
                                    handler:^(UIAction *chosen) { action(); }];
    a.attributes = attributes;
    return a;
}

static void addCommand(SCEditorPage *page, SCInput input) {
    SCCommandList list;
    SCLayoutGetCommands(page.editor.settings.layout, input, &list);
    [page push:[[SCTargetsPage alloc] initWithEditor:page.editor input:input index:list.count mode:SCTargetsReplace]];
}

static void renameCommand(SCEditorPage *page, SCInput input, NSInteger index) {
    SCEditor *editor = page.editor;
    SCCommandList list;
    SCLayoutGetCommands(editor.settings.layout, input, &list);
    __weak SCEditorPage *weakPage = page;
    [page ask:SCText(@"指令的名称", @"Name of the Command")
      message:SCText(@"给自己看的，例如“换弹”。留空就显示它按的键。", @"For your own eyes, “Reload” for example. If it is empty, the buttons it presses are shown.")
         text:@(list.commands[index].name) numeric:NO done:^(NSString *text) {
        [editor changeCommandsOf:input with:^(SCCommandList *commands) {
            if (index < commands->count) SCNameTake(commands->commands[index].name, text);
        }];
        [weakPage reload];
    }];
}

static void removeCommand(SCEditor *editor, SCInput input, NSInteger index) {
    [editor changeCommandsOf:input with:^(SCCommandList *list) {
        if (index >= list->count) return;
        for (int i = (int)index; i + 1 < list->count; i++) list->commands[i] = list->commands[i + 1];
        list->count--;
    }];
}

// The same from a page about the command. Every page about a command of this input goes with
// it: they know a command by its place in the list, which is now that of the next one.
static void removeAndLeave(UIViewController *page, SCEditor *editor, SCInput input, NSInteger index) {
    UINavigationController *navigation = page.navigationController;
    if (navigation.topViewController != page) return;       // tapped twice; it is on its way out
    removeCommand(editor, input, index);
    NSArray<UIViewController *> *pages = navigation.viewControllers;
    NSUInteger first = [pages indexOfObjectPassingTest:^BOOL(UIViewController *each, NSUInteger i, BOOL *stop) { return [each isKindOfClass:[SCCommandPage class]]; }];
    if (first == NSNotFound || first == 0) [navigation popViewControllerAnimated:YES];
    else [navigation popToViewController:pages[first - 1] animated:YES];
}

// The button that is held first, for a chord.
static UIViewController *partnerPage(SCEditor *editor, SCInput input, NSInteger index) {
    SCCommandList list;
    SCLayoutGetCommands(editor.settings.layout, input, &list);
    return [[SCControlsPage alloc] initWithEditor:editor title:SCText(@"先按住哪个键", @"Which Button Is Held First")
                                         selected:index < list.count ? (SCInput)list.commands[index].partner : SCInputCount
                                          allowed:^BOOL(SCInput other) { return other != input; }
                                           chosen:^(SCControlsPage *chooser, SCInput partner) {
        [editor changeCommandsOf:input with:^(SCCommandList *commands) { if (index < commands->count) commands->commands[index].partner = (uint8_t)partner; }];
        [chooser.navigationController popViewControllerAnimated:YES];
    }];
}

static void setType(SCEditor *editor, SCInput input, NSInteger index, SCPressType type) {
    [editor changeCommandsOf:input with:^(SCCommandList *commands) {
        if (index < commands->count && commands->commands[index].type != type) SCCommandSetType(&commands->commands[index], input, type);
    }];
}

static UIMenu *commandMenu(SCEditorPage *page, SCInput input, NSInteger index, const SCCommandList *list) {
    SCEditor *editor = page.editor;
    __weak SCEditorPage *weakPage = page;
    const SCCommand *command = &list->commands[index];
    NSMutableArray<UIMenuElement *> *types = [NSMutableArray array];
    for (int type = 0; type < SCPressTypeCount; type++) {
        UIAction *choose = item(SCPressTitle((SCPressType)type), nil, 0, ^{
            setType(editor, input, index, (SCPressType)type);
            [weakPage reload];
            if (type == SCPressChord) [weakPage push:partnerPage(editor, input, index)];
        });
        choose.state = command->type == type ? UIMenuElementStateOn : UIMenuElementStateOff;
        [types addObject:choose];
    }
    UIMenuElementAttributes full = list->count >= SC_MAX_COMMANDS ? UIMenuElementAttributesDisabled : 0;
    UIMenuElementAttributes many = command->targetCount >= SC_MAX_TARGETS ? UIMenuElementAttributesDisabled : 0;
    NSMutableArray<UIMenuElement *> *edit = [NSMutableArray arrayWithArray:@[
        item(SCText(@"设置…", @"Settings…"), @"slider.horizontal.3", 0, ^{ [weakPage push:[[SCCommandPage alloc] initWithEditor:editor input:input index:index]]; }),
        item(SCText(@"命名…", @"Rename…"), @"character.cursor.ibeam", 0, ^{ if (weakPage) renameCommand(weakPage, input, index); }),
    ]];
    NSArray<UIMenuElement *> *add = @[
        item(SCText(@"再加一个指令…", @"Add an Extra Command…"), @"plus.square.on.square", full, ^{ if (weakPage) addCommand(weakPage, input); }),
        item(SCText(@"同时再按一个键…", @"Press One More Button…"), @"plus.circle", many, ^{
            [weakPage push:[[SCTargetsPage alloc] initWithEditor:editor input:input index:index mode:SCTargetsAdd]];
        }),
        item(SCText(@"看按下时的效果…", @"Show It Over Time…"), @"timeline.selection", 0, ^{ [weakPage push:[[SCTimingPage alloc] initWithEditor:editor input:input]]; }),
    ];
    NSMutableArray<UIMenuElement *> *end = [NSMutableArray array];
    if ([editor.settings hasOwnCommands:input]) {
        NSString *back = editor.settings.layer < 0 ? SCText(@"%@ 恢复默认", @"Reset %@ to Default") : SCText(@"%@ 和动作集一样", @"Make %@ as in the Set");
        [end addObject:item([NSString stringWithFormat:back, SCInputTitle(input)], @"arrow.counterclockwise", 0, ^{
            [editor.settings resetCommands:input];
            [editor changed];
            [weakPage reload];
        })];
    }
    [end addObject:item(SCText(@"移除这个指令", @"Remove This Command"), @"trash", UIMenuElementAttributesDestructive, ^{
        removeCommand(editor, input, index);
        [weakPage reload];
    })];
    UIMenu *(^group)(NSArray<UIMenuElement *> *) = ^(NSArray<UIMenuElement *> *children) {
        return [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:children];
    };
    UIMenu *type = [UIMenu menuWithTitle:[NSString stringWithFormat:SCText(@"按下方式：%@", @"Press Type: %@"), SCPressTitle((SCPressType)command->type)]
                                   image:[UIImage systemImageNamed:@"hand.tap"] identifier:nil options:0 children:types];
    return [UIMenu menuWithTitle:@"" children:@[type, group(edit), group(add), group(end)]];
}

SCRow *SCCommandRow(SCEditorPage *page, SCInput input, NSInteger index) {
    SCEditor *editor = page.editor;
    SCCommandList list;
    SCLayoutGetCommands(editor.settings.layout, input, &list);
    BOOL none = index >= list.count;
    __weak SCEditorPage *weakPage = page;
    SCRow *row = [SCRow title:SCInputTitle(input) value:none ? SCText(@"添加指令", @"Add Command") : [editor titleOfCommand:&list.commands[index]] action:^(UIView *source) {
        [weakPage push:[[SCTargetsPage alloc] initWithEditor:editor input:input index:index mode:SCTargetsReplace]];
    }];
    NSString *notes = none ? nil : [editor notesOfCommand:&list.commands[index] on:input];
    row.detail = notes ?: (index == 0 ? SCInputDetail(input, editor.settings.layout) : nil);
    row.placeholder = none;
    row.changed = [editor.settings hasOwnCommands:input];
    row.hasGear = YES;
    row.gearMenu = none ? nil : commandMenu(page, input, index, &list);
    row.identifier = index ? [NSString stringWithFormat:@"%s.%ld", SCInputKey(input), (long)index] : @(SCInputKey(input));
    return row;
}

NSArray<SCRow *> *SCInputRows(SCEditorPage *page, SCInput input) {
    SCCommandList list;
    SCLayoutGetCommands(page.editor.settings.layout, input, &list);
    NSMutableArray<SCRow *> *rows = [NSMutableArray array];
    for (NSInteger i = 0; i < MAX(list.count, 1); i++) [rows addObject:SCCommandRow(page, input, i)];
    return rows;
}

#pragma mark - Picking a button

static const CGFloat kKeyWidth = 50, kKeyHeight = 44, kKeyGap = 6, kPairGap = 16, kEdge = 12;

@implementation SCTargetsPage {
    SCEditor *_editor;
    SCPlace _place;                     // as in SCEditorPage
    SCInput _input;
    NSInteger _index;
    SCTargetsMode _mode;
    BOOL _several;                      // picks are added and taken away one by one
    NSMutableDictionary<NSNumber *, UIButton *> *_keys;
    UILayoutGuide *_key;                // as wide as a key: narrower where two crosses would not fit side by side
    NSMutableArray<NSLayoutConstraint *> *_widths;      // what refers to it
    UIButton *_switches;                // leads to the action sets and layers
    UILabel *_now;
}

- (instancetype)initWithEditor:(SCEditor *)editor input:(SCInput)input index:(NSInteger)index mode:(SCTargetsMode)mode {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _editor = editor;
        _place = (SCPlace){ editor.settings.set, editor.settings.layer };
        _input = input;
        _index = index;
        _mode = mode;
        _keys = [NSMutableDictionary dictionary];
        self.title = SCControlTitle(input);
    }
    return self;
}

- (BOOL)getCommand:(SCCommand *)command {
    SCCommandList list;
    SCLayoutGetCommands(_editor.settings.layout, _input, &list);
    if (_index >= list.count) { *command = SCCommandMake(_input, SCPressRegular); return NO; }
    *command = list.commands[_index];
    return YES;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [_editor.settings editSet:_place.set layer:_place.layer];
    SCShowPlace(self, [_editor titleOfPlace:_place]);
    [self showChosen];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    SCCommand command;
    BOOL exists = [self getCommand:&command];
    _several = _mode == SCTargetsReplace && command.targetCount > 1;
    _key = [UILayoutGuide new];
    [self.view addLayoutGuide:_key];
    _widths = [NSMutableArray array];

    _now = [UILabel new];
    _now.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _now.textColor = [UIColor secondaryLabelColor];
    _now.textAlignment = NSTextAlignmentCenter;
    _now.numberOfLines = 0;

    _switches = [UIButton buttonWithType:UIButtonTypeSystem];
    _switches.accessibilityIdentifier = @"target.switches";
    [_switches addTarget:self action:@selector(switchesTapped) forControlEvents:UIControlEventTouchUpInside];
    [_switches.heightAnchor constraintEqualToConstant:kKeyHeight].active = YES;

    NSMutableArray<UIView *> *parts = [NSMutableArray arrayWithObject:_now];
    if (_mode == SCTargetsReplace) {
        UILabel *text = [UILabel new];
        text.text = SCText(@"同时按多个键", @"Several Buttons at Once");
        UISwitch *several = [UISwitch new];
        several.on = _several;
        several.accessibilityLabel = text.text;
        [several addTarget:self action:@selector(severalToggled:) forControlEvents:UIControlEventValueChanged];
        UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:@[text, several]];
        line.spacing = 12;
        line.alignment = UIStackViewAlignmentCenter;
        [parts addObject:line];
    }
    [parts addObjectsFromArray:@[
        [self pair:[self line:@[@(SCTargetLT), @(SCTargetLB)]] with:[self line:@[@(SCTargetRB), @(SCTargetRT)]] title:nil and:nil],
        [self pair:[self cross:@[@(SCTargetDpadUp), @(SCTargetDpadLeft), @0, @(SCTargetDpadRight), @(SCTargetDpadDown)]]
              with:[self cross:@[@(SCTargetY), @(SCTargetX), @0, @(SCTargetB), @(SCTargetA)]] title:SCSourceTitle(SCSourceDpad) and:SCText(@"主按键", @"Face Buttons")],
        [self pair:[self cross:@[@(SCTargetLStickUp), @(SCTargetLStickLeft), @(SCTargetL3), @(SCTargetLStickRight), @(SCTargetLStickDown)]]
              with:[self cross:@[@(SCTargetRStickUp), @(SCTargetRStickLeft), @(SCTargetR3), @(SCTargetRStickRight), @(SCTargetRStickDown)]]
             title:SCSourceTitle(SCSourceLeftStick) and:SCSourceTitle(SCSourceRightStick)],
        [self line:@[@(SCTargetView), @(SCTargetSteam), @(SCTargetMenu)]],
        [self group:SCText(@"背键自己的信号（很多游戏不认识）", @"The Back Buttons' Own Signals (Unknown to Many Games)")
               view:[self line:@[@(SCTargetPaddleL4), @(SCTargetPaddleL5), @(SCTargetPaddleR5), @(SCTargetPaddleR4)]]],
        [self group:SCText(@"动作集和动作层", @"Action Sets and Layers") view:_switches],
        [self group:SCText(@"插件", @"The Tweak") view:[self line:@[@(SCTargetOverlay)]]],
    ]];
    if (exists && _mode == SCTargetsReplace) {
        UIButton *none = [UIButton buttonWithType:UIButtonTypeSystem];
        [none setTitle:SCText(@"移除这个指令", @"Remove This Command") forState:UIControlStateNormal];
        none.tintColor = [UIColor systemRedColor];
        [none addTarget:self action:@selector(removeTapped) forControlEvents:UIControlEventTouchUpInside];
        [parts addObject:none];
    }

    UIStackView *all = [[UIStackView alloc] initWithArrangedSubviews:parts];
    all.axis = UILayoutConstraintAxisVertical;
    all.alignment = UIStackViewAlignmentCenter;
    all.spacing = 20;
    all.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    [scroll addSubview:all];
    [self.view addSubview:scroll];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [all.centerXAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.centerXAnchor],
        [all.widthAnchor constraintLessThanOrEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-2 * kEdge],
        [all.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16],
        [all.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
        [scroll.contentLayoutGuide.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
    ]];
    // Six keys across, with their gaps.
    NSLayoutConstraint *usual = [_key.widthAnchor constraintEqualToConstant:kKeyWidth];
    usual.priority = UILayoutPriorityDefaultHigh;
    [_widths addObject:usual];
    [_widths addObject:[_key.widthAnchor constraintLessThanOrEqualToAnchor:self.view.widthAnchor multiplier:1 / 6.0
                                                                  constant:-(4 * kKeyGap + kPairGap + 2 * kEdge) / 6]];
    [NSLayoutConstraint activateConstraints:_widths];
}

#pragma mark The picture of a controller

- (UIView *)key:(NSNumber *)target {
    SCTarget t = (SCTarget)target.intValue;
    UIButton *key = [UIButton buttonWithType:UIButtonTypeSystem];
    key.tag = t;
    key.accessibilityLabel = SCTargetTitle(t, NULL, 0);
    key.accessibilityIdentifier = [@"target." stringByAppendingString:@(SCTargetName(t))];
    [key addTarget:self action:@selector(picked:) forControlEvents:UIControlEventTouchUpInside];
    [_widths addObject:[key.widthAnchor constraintGreaterThanOrEqualToAnchor:_key.widthAnchor]];
    [key.heightAnchor constraintEqualToConstant:kKeyHeight].active = YES;
    _keys[target] = key;
    return key;
}

- (UIStackView *)line:(NSArray<NSNumber *> *)targets {
    UIStackView *line = [UIStackView new];
    line.spacing = kKeyGap;
    for (NSNumber *target in targets) [line addArrangedSubview:[self key:target]];
    return line;
}

// `targets`: up, left, centre, right, down; 0 leaves the centre empty.
- (UIView *)cross:(NSArray<NSNumber *> *)targets {
    UIView *cross = [UIView new];
    static const int row[] = { 0, 1, 1, 1, 2 };
    for (NSUInteger i = 0; i < 5; i++) {
        if (targets[i].intValue == 0) continue;
        UIView *key = [self key:targets[i]];
        key.translatesAutoresizingMaskIntoConstraints = NO;
        [cross addSubview:key];
        [_widths addObject:[key.widthAnchor constraintEqualToAnchor:_key.widthAnchor]];
        [key.topAnchor constraintEqualToAnchor:cross.topAnchor constant:row[i] * (kKeyHeight + kKeyGap)].active = YES;
        if (i == 1) [key.leadingAnchor constraintEqualToAnchor:cross.leadingAnchor].active = YES;
        else if (i == 3) [key.trailingAnchor constraintEqualToAnchor:cross.trailingAnchor].active = YES;
        else [key.centerXAnchor constraintEqualToAnchor:cross.centerXAnchor].active = YES;
    }
    [_widths addObject:[cross.widthAnchor constraintEqualToAnchor:_key.widthAnchor multiplier:3 constant:2 * kKeyGap]];
    [cross.heightAnchor constraintEqualToConstant:3 * kKeyHeight + 2 * kKeyGap].active = YES;
    return cross;
}

- (UIView *)group:(NSString *)title view:(UIView *)view {
    UILabel *caption = [UILabel new];
    caption.text = title;
    caption.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    caption.textColor = [UIColor secondaryLabelColor];
    caption.textAlignment = NSTextAlignmentCenter;
    caption.numberOfLines = 0;
    UIStackView *group = [[UIStackView alloc] initWithArrangedSubviews:@[caption, view]];
    group.axis = UILayoutConstraintAxisVertical;
    group.alignment = UIStackViewAlignmentCenter;
    group.spacing = 6;
    return group;
}

- (UIView *)pair:(UIView *)left with:(UIView *)right title:(NSString *)leftTitle and:(NSString *)rightTitle {
    UIStackView *pair = [[UIStackView alloc] initWithArrangedSubviews:@[leftTitle ? [self group:leftTitle view:left] : left,
                                                                        rightTitle ? [self group:rightTitle view:right] : right]];
    pair.spacing = kPairGap;
    if (!leftTitle) {
        // The shoulders stand above the crosses, which are three keys wide.
        for (UIStackView *line in @[left, right]) {
            line.distribution = UIStackViewDistributionFillEqually;
            [_widths addObject:[line.widthAnchor constraintEqualToAnchor:_key.widthAnchor multiplier:3 constant:2 * kKeyGap]];
        }
    }
    return pair;
}

static UIButtonConfiguration *lookOf(NSString *title, BOOL chosen) {
    UIButtonConfiguration *look = chosen ? [UIButtonConfiguration filledButtonConfiguration] : [UIButtonConfiguration grayButtonConfiguration];
    look.title = title;
    look.titleLineBreakMode = NSLineBreakByTruncatingTail;      // one line
    look.titleTextAttributesTransformer = ^(NSDictionary<NSAttributedStringKey, id> *attributes) {
        NSMutableDictionary<NSAttributedStringKey, id> *own = [attributes mutableCopy];
        // Larger with larger text, as far as "R3" fits on a key.
        own[NSFontAttributeName] = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:17] maximumPointSize:21];
        return own;
    };
    look.contentInsets = NSDirectionalEdgeInsetsMake(4, 4, 4, 4);
    look.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    return look;
}

- (BOOL)isChosen:(SCTarget)target {
    SCCommand command;
    if (![self getCommand:&command]) return NO;
    for (int i = 0; i < command.targetCount; i++) if (command.targets[i] == target) return YES;
    return NO;
}

- (void)showChosen {
    SCCommand command;
    BOOL exists = [self getCommand:&command];
    command.name[0] = 0;
    NSString *title = [_editor titleOfCommand:&command];
    _now.text = _mode == SCTargetsAdd ? [NSString stringWithFormat:SCText(@"除了 %@，还要按：", @"Besides %@, also press:"), title]
              : exists ? [NSString stringWithFormat:SCText(@"现在：%@", @"Now: %@"), title] : SCText(@"选一个要按的键", @"Choose a button to press");
    // The first of its sets and layers stands for them on the button that leads there.
    SCCommand change = command;
    change.targetCount = 0;
    for (int i = 0; exists && i < command.targetCount && !change.targetCount; i++) if (command.targets[i] >= SCTargetSet) change.targets[change.targetCount++] = command.targets[i];
    UIButtonConfiguration *look = lookOf(change.targetCount ? [_editor titleOfCommand:&change] : SCText(@"选择…", @"Choose…"), change.targetCount > 0);
    look.contentInsets = NSDirectionalEdgeInsetsMake(4, 16, 4, 16);
    if (!change.targetCount) look.baseForegroundColor = [UIColor labelColor];
    _switches.configuration = look;
    _switches.accessibilityLabel = [NSString stringWithFormat:SCText(@"动作集和动作层：%@", @"Action Sets and Layers: %@"), look.title];
    for (NSNumber *target in _keys) {
        BOOL chosen = [self isChosen:(SCTarget)target.intValue];
        UIButton *key = _keys[target];
        look = lookOf(SCTargetShortTitle((SCTarget)target.intValue), chosen);
        if (!chosen) {
            UIColor *color = target.intValue == SCTargetA ? [UIColor systemGreenColor] : target.intValue == SCTargetB ? [UIColor systemRedColor]
                           : target.intValue == SCTargetX ? [UIColor systemBlueColor] : target.intValue == SCTargetY ? [UIColor systemOrangeColor] : [UIColor labelColor];
            look.baseForegroundColor = color;
        }
        key.configuration = look;
        key.accessibilityTraits = chosen ? UIAccessibilityTraitButton | UIAccessibilityTraitSelected : UIAccessibilityTraitButton;
        key.enabled = !(_mode == SCTargetsAdd && chosen);
    }
}

- (void)severalToggled:(UISwitch *)several { _several = several.on; }

- (void)picked:(UIButton *)key { if (![self pick:(SCTarget)key.tag]) [self.navigationController popViewControllerAnimated:YES]; }

- (void)switchesTapped {
    __weak SCTargetsPage *weakSelf = self;
    SCSwitchesPage *page = [[SCSwitchesPage alloc] initWithEditor:_editor chosen:^BOOL(SCTarget target) { return [weakSelf isChosen:target]; }
                                                           picked:^(SCSwitchesPage *switches, SCTarget target) {
        SCTargetsPage *targets = weakSelf;
        if (!targets) return;
        if ([targets pick:target]) { [switches reload]; return; }
        // This page is done with, too.
        NSArray<UIViewController *> *pages = targets.navigationController.viewControllers;
        NSUInteger at = [pages indexOfObject:targets];
        if (at != NSNotFound && at > 0) [targets.navigationController popToViewController:pages[at - 1] animated:YES];
    }];
    [self.navigationController pushViewController:page animated:YES];
}

// Whether there may be more to pick.
- (BOOL)pick:(SCTarget)chosen {
    uint8_t target = (uint8_t)chosen;
    SCInput input = _input;
    NSInteger index = _index;
    BOOL adding = _mode == SCTargetsAdd, several = _several;
    [_editor changeCommandsOf:input with:^(SCCommandList *list) {
        if (index >= list->count) {
            if (list->count == SC_MAX_COMMANDS) return;
            // A second regular press would do the same as the first; a long one is what is meant most often.
            list->commands[list->count] = SCCommandMake(input, list->count ? SCPressLong : SCPressRegular);
            list->count++;
        }
        SCCommand *command = &list->commands[MIN(index, list->count - 1)];
        int at = -1;
        for (int i = 0; i < command->targetCount; i++) if (command->targets[i] == target) at = i;
        if (!adding && !several) {
            command->targetCount = 1;
            command->targets[0] = target;
        } else if (at < 0) {
            if (command->targetCount < SC_MAX_TARGETS) command->targets[command->targetCount++] = target;
        } else if (several) {
            for (int i = at; i + 1 < command->targetCount; i++) command->targets[i] = command->targets[i + 1];
            command->targetCount--;
        }
        if (command->targetCount < 2) command->cycle = false;
    }];
    if (adding || !several) return NO;
    [self showChosen];
    return YES;
}

- (void)removeTapped { removeAndLeave(self, _editor, _input, _index); }

@end

#pragma mark - The settings of a command

@implementation SCCommandPage {
    SCInput _input;
    NSInteger _index;
}

- (instancetype)initWithEditor:(SCEditor *)editor input:(SCInput)input index:(NSInteger)index {
    if ((self = [super initWithEditor:editor title:SCControlTitle(input)])) {
        _input = input;
        _index = index;
    }
    return self;
}

- (void)change:(BOOL)finished with:(void (^)(SCCommand *command))change {
    SCLayout *layout = self.editor.settings.layout;
    SCCommandList list;
    SCLayoutGetCommands(layout, _input, &list);
    if (_index >= list.count) return;
    change(&list.commands[_index]);
    SCLayoutSetCommands(layout, _input, &list);
    [self.editor changing:finished];
    if (finished) [self reload];
}

- (SCRow *)time:(NSString *)title detail:(NSString *)detail value:(int)value from:(int)minimum to:(int)maximum
      typedFrom:(int)lowest to:(int)highest usual:(int)usual set:(void (^)(SCCommand *command, uint16_t value))set {
    __weak SCCommandPage *weakSelf = self;
    SCRow *row = [SCRow title:title number:value from:minimum to:maximum step:10 text:^(double n) { return [NSString stringWithFormat:SCText(@"%g 毫秒", @"%g ms"), n]; }
                         slid:^(double n, BOOL finished) { [weakSelf change:finished with:^(SCCommand *command) { set(command, (uint16_t)lround(n)); }]; }];
    row.typedMinimum = lowest;
    row.typedMaximum = highest;
    row.detail = detail;
    row.changed = value != usual;
    row.reset = ^{ [weakSelf change:NO with:^(SCCommand *command) { set(command, (uint16_t)usual); }]; };
    return row;
}

- (SCRow *)toggle:(NSString *)title detail:(NSString *)detail on:(BOOL)on set:(void (^)(SCCommand *command, BOOL on))set {
    __weak SCCommandPage *weakSelf = self;
    SCRow *row = [SCRow title:title on:on toggled:^(BOOL now) { [weakSelf change:YES with:^(SCCommand *command) { set(command, now); }]; }];
    row.detail = detail;
    return row;
}

- (NSArray<SCFormSection *> *)buildSections {
    SCEditor *editor = self.editor;
    const SCLayout *layout = editor.settings.layout;
    SCInput input = _input;
    NSInteger index = _index;
    SCCommandList list;
    SCLayoutGetCommands(layout, input, &list);
    if (index >= list.count) return @[];
    SCCommand command = list.commands[index], usual = SCCommandMake(input, (SCPressType)command.type);
    __weak SCCommandPage *weakSelf = self;

    NSMutableArray<SCRow *> *what = [NSMutableArray array];
    NSString *pressType = SCText(@"按下方式", @"Press Type");
    SCRow *type = [SCRow title:pressType value:SCPressTitle((SCPressType)command.type) opens:^UIViewController *{
        NSMutableArray<NSString *> *titles = [NSMutableArray array], *details = [NSMutableArray array];
        for (int i = 0; i < SCPressTypeCount; i++) { [titles addObject:SCPressTitle((SCPressType)i)]; [details addObject:SCPressDetail((SCPressType)i)]; }
        return [[SCChoicePage alloc] initWithEditor:editor title:pressType choices:titles details:details selected:command.type chosen:^(NSInteger chosen) {
            setType(editor, input, index, (SCPressType)chosen);
        }];
    } from:self];
    type.detail = SCPressDetail((SCPressType)command.type);
    [what addObject:type];
    if (command.type == SCPressChord) {
        SCRow *partner = [SCRow title:SCText(@"先按住", @"Held Button") value:SCControlTitle((SCInput)command.partner)
                                opens:^{ return partnerPage(editor, input, index); } from:self];
        partner.detail = [NSString stringWithFormat:SCText(@"按住它的时候，再按 %@ 才触发", @"Pressing %@ while it is held starts the command"), SCControlTitle(input)];
        partner.identifier = @"partner";
        [what addObject:partner];
    }
    if (isTimed(command.type)) {
        [what addObject:[self time:command.type == SCPressLong ? SCText(@"长按时间", @"Long Press Time") : SCText(@"两次按下的间隔", @"Double Press Time")
                            detail:command.type == SCPressLong ? SCText(@"按住这么久才算长按", @"Held this long, it is a long press")
                                                               : SCText(@"第二下要在这段时间内按下", @"The second press has to come within this time")
                             value:command.pressTime from:100 to:1500 typedFrom:50 to:5000 usual:usual.pressTime
                               set:^(SCCommand *c, uint16_t v) { c->pressTime = v; }]];
    }
    SCCommand plain = command;
    plain.name[0] = 0;
    SCRow *targets = [SCRow title:SCText(@"按什么", @"Presses") value:[editor titleOfCommand:&plain] opens:^{
        return [[SCTargetsPage alloc] initWithEditor:editor input:input index:index mode:SCTargetsReplace];
    } from:self];
    [what addObject:targets];
    SCRow *name = [SCRow title:SCText(@"名称", @"Name") value:command.name[0] ? @(command.name) : SCText(@"没有", @"None") action:^(UIView *source) { if (weakSelf) renameCommand(weakSelf, input, index); }];
    name.placeholder = !command.name[0];
    [what addObject:name];

    NSMutableArray<SCRow *> *when = [NSMutableArray arrayWithArray:@[
        [self time:SCText(@"开始延迟", @"Start Delay") detail:SCText(@"按下后过这么久才触发", @"Starts this long after the press")
             value:command.startDelay from:0 to:500 typedFrom:0 to:2000 usual:0 set:^(SCCommand *c, uint16_t v) { c->startDelay = v; }],
        [self time:SCText(@"结束延迟", @"End Delay") detail:SCText(@"松开后再多按这么久", @"Stays on this long after you let go")
             value:command.endDelay from:0 to:500 typedFrom:0 to:2000 usual:0 set:^(SCCommand *c, uint16_t v) { c->endDelay = v; }],
        [SCRow title:SCText(@"看按下时的效果", @"Show It Over Time") value:nil opens:^{ return [[SCTimingPage alloc] initWithEditor:editor input:input]; } from:self],
    ]];

    NSMutableArray<SCRow *> *how = [NSMutableArray array];
    BOOL triggerRepeats = (input >= SCInputLTSoft && input <= SCInputRTFull) && layout->values[SCInputSource(input)][SCSetTriggerRepeat];
    if (isHeld(command.type)) {
        SCRow *repeat = [self toggle:SCText(@"连发", @"Turbo") detail:triggerRepeats ? SCText(@"现在由扳机自己的“连发”决定", @"At present the trigger's own “Turbo” decides")
                                                                          : SCText(@"按住时反复按下", @"Pressed again and again while held")
                                  on:command.repeat || triggerRepeats
                                 set:^(SCCommand *c, BOOL on) { c->repeat = on; }];
        repeat.dimmed = triggerRepeats;
        [how addObject:repeat];
        if (command.repeat && !triggerRepeats) {
            [how addObject:[self time:SCText(@"连发间隔", @"Turbo Interval") detail:SCText(@"从一次按下到下一次按下", @"From one press to the next") value:command.repeatInterval from:40 to:500 typedFrom:40 to:2000 usual:usual.repeatInterval
                                  set:^(SCCommand *c, uint16_t v) { c->repeatInterval = v; }]];
        }
    }
    [how addObject:[self toggle:SCText(@"按一下保持", @"Toggle") detail:SCText(@"按一次开始，再按一次结束", @"One press turns it on, the next one off") on:command.toggle set:^(SCCommand *c, BOOL on) { c->toggle = on; }]];
    if (command.targetCount > 1) {
        [how addObject:[self toggle:SCText(@"轮流按", @"Cycle") detail:SCText(@"每次触发按下一个键，而不是同时按", @"Presses the next of the buttons each time instead of all at once") on:command.cycle set:^(SCCommand *c, BOOL on) { c->cycle = on; }]];
    }
    if (command.type == SCPressRegular || command.type == SCPressRelease) {
        [how addObject:[self toggle:SCText(@"给别的按法让路", @"Give Way to Other Presses")
                          detail:SCText(@"同一个键还有长按、双击或组合键时，等确定不是它们才触发；关闭后总是立即触发",
                                        @"If the same button has a long press, a double press or a chord too, this one waits until it is sure to be none of them. Off: always at once")
                              on:command.interruptable
                                set:^(SCCommand *c, BOOL on) { c->interruptable = on; }]];
    }
    [how addObject:[self toggle:SCText(@"没按时触发", @"Inverted") detail:SCText(@"反过来：松开时按着，按住时放开", @"The other way round: on while you do not press, off while you do") on:command.invert set:^(SCCommand *c, BOOL on) { c->invert = on; }]];

    SCSource source = SCInputSource(input);
    BOOL decided = SCSettingApplies(layout, source, SCSetHaptics) && layout->values[source][SCSetHaptics] != SCOverrideCommand;
    NSString *feel = SCText(@"震感", @"Haptics");
    SCRow *haptics = [SCRow title:feel value:SCHapticLevelTitle((SCHapticLevel)command.haptics) opens:^UIViewController *{
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        for (int i = 0; i < SCHapticLevelCount; i++) [titles addObject:SCHapticLevelTitle((SCHapticLevel)i)];
        return [[SCChoicePage alloc] initWithEditor:editor title:feel choices:titles details:nil selected:command.haptics chosen:^(NSInteger chosen) {
            [editor changeCommandsOf:input with:^(SCCommandList *commands) { if (index < commands->count) commands->commands[index].haptics = (uint8_t)chosen; }];
        }];
    } from:self];
    haptics.changed = command.haptics != usual.haptics;
    haptics.detail = decided ? [NSString stringWithFormat:SCText(@"现在由“%@”的设置统一决定：%@", @"At present the settings of “%@” decide: %@"), SCSourceTitle(source),
                                                          SCSettingChoiceTitle(SCSetHaptics, layout->values[source][SCSetHaptics])]
                             : SCText(@"触发和结束时，手柄轻震一下", @"A light pulse when it starts and when it ends");

    SCRow *remove = [SCRow button:SCText(@"移除这个指令", @"Remove This Command") action:^(UIView *view) { if (weakSelf) removeAndLeave(weakSelf, editor, input, index); }];
    remove.destructive = YES;
    return @[
        [SCFormSection header:nil footer:nil rows:what],
        [SCFormSection header:SCText(@"时间", @"Timing") footer:nil rows:when],
        [SCFormSection header:SCText(@"方式", @"How It Is Pressed") footer:nil rows:how],
        [SCFormSection header:SCText(@"手感", @"Feel") footer:nil rows:@[haptics]],
        [SCFormSection header:nil footer:nil rows:@[remove]],
    ];
}

@end

#pragma mark - What the commands do over time

// Lanes with bars: when each command is on.
@interface SCTimelineView : UIView
// `spans` has for each lane the ranges (NSRange, in ms) in which it is on. The first `hands`
// lanes are what the player does.
- (void)showTitles:(NSArray<NSString *> *)titles spans:(NSArray<NSArray<NSValue *> *> *)spans hands:(NSUInteger)hands length:(NSUInteger)length;
@end

static const CGFloat kLane = 44, kAxis = 18;

@implementation SCTimelineView {
    NSArray<NSString *> *_titles;
    NSArray<NSArray<NSValue *> *> *_spans;
    NSUInteger _hands, _length;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        self.contentMode = UIViewContentModeRedraw;
        self.isAccessibilityElement = YES;
    }
    return self;
}

- (void)showTitles:(NSArray<NSString *> *)titles spans:(NSArray<NSArray<NSValue *> *> *)spans hands:(NSUInteger)hands length:(NSUInteger)length {
    _titles = titles;
    _spans = spans;
    _hands = hands;
    _length = MAX(length, 1);
    NSMutableArray<NSString *> *said = [NSMutableArray array];
    [titles enumerateObjectsUsingBlock:^(NSString *title, NSUInteger i, BOOL *stop) {
        NSMutableArray<NSString *> *times = [NSMutableArray array];
        for (NSValue *span in spans[i]) [times addObject:[NSString stringWithFormat:SCText(@"%lu 到 %lu 毫秒", @"%lu to %lu ms"), (unsigned long)span.rangeValue.location, (unsigned long)NSMaxRange(span.rangeValue)]];
        [said addObject:[NSString stringWithFormat:SCText(@"%@：%@", @"%@: %@"), title, times.count ? [times componentsJoinedByString:SCText(@"，", @", ")] : SCText(@"不触发", @"not at all")]];
    }];
    self.accessibilityLabel = [said componentsJoinedByString:SCText(@"；", @"; ")];
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    CGFloat width = self.bounds.size.width, bottom = _titles.count * kLane;
    UIFont *font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    NSDictionary *plain = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: [UIColor labelColor] };
    NSDictionary *faint = @{ NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightRegular],
                             NSForegroundColorAttributeName: [UIColor secondaryLabelColor] };
    CGFloat (^at)(NSUInteger) = ^(NSUInteger ms) { return width * MIN(ms, self->_length) / self->_length; };
    NSUInteger step = _length > 1600 ? 500 : 200;
    for (NSUInteger ms = 0; ms <= _length; ms += step) {
        [[UIColor separatorColor] setFill];
        UIRectFill(CGRectMake(MIN(at(ms), width - 1), 0, 1, bottom));
        NSString *text = [NSString stringWithFormat:@"%lu", (unsigned long)ms];
        CGSize size = [text sizeWithAttributes:faint];
        [text drawAtPoint:CGPointMake(MIN(MAX(at(ms) - size.width / 2, 0), width - size.width), bottom + 3) withAttributes:faint];
    }
    [_titles enumerateObjectsUsingBlock:^(NSString *title, NSUInteger i, BOOL *stop) {
        CGFloat top = i * kLane;
        [title drawInRect:CGRectMake(0, top + 2, width, 16) withAttributes:plain];
        [(i < self->_hands ? [UIColor secondaryLabelColor] : self.tintColor) setFill];
        for (NSValue *span in self->_spans[i]) {
            CGFloat from = at(span.rangeValue.location), to = at(NSMaxRange(span.rangeValue));
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(from, top + 20, MAX(to - from, 2), 14) cornerRadius:4] fill];
        }
    }];
}

@end

@implementation SCTimingPage {
    SCInput _input;
    NSInteger _way;             // 0 a short press, 1 a long one, 2 two, 3 with a chord's other button held
    UISegmentedControl *_ways;
    SCTimelineView *_timeline;
}

- (instancetype)initWithEditor:(SCEditor *)editor input:(SCInput)input {
    // A title has room for some 38 letters. Next to the longest name of a control there is none for anything else.
    NSString *control = SCControlTitle(input), *title = [NSString stringWithFormat:SCText(@"%@ 的效果", @"%@ Over Time"), control];
    if ((self = [super initWithEditor:editor title:title.length > 36 ? control : title])) {
        _input = input;
        _ways = [[UISegmentedControl alloc] initWithItems:SCText((@[@"短按", @"长按", @"按两下"]), (@[@"Short", @"Long", @"Double"]))];
        _ways.selectedSegmentIndex = 0;
        [_ways addTarget:self action:@selector(wayChanged) forControlEvents:UIControlEventValueChanged];
        _timeline = [SCTimelineView new];
    }
    return self;
}

- (void)wayChanged { _way = _ways.selectedSegmentIndex; [self reload]; }

// Lets the engine itself play the commands: each presses a button of its own, on a layout
// that has nothing else. L4 stands in for the input and R4 for `held`, the other button of a
// chord, which is pressed all the time (SCInputCount: none is).
static NSArray<NSArray<NSValue *> *> *play(const SCCommandList *list, NSArray<NSValue *> *presses, SCInput held, NSUInteger length) {
    static const struct { SCTarget target; uint32_t bit; } lanes[SC_MAX_COMMANDS] = {
        { SCTargetA, SC_BTN_A }, { SCTargetB, SC_BTN_B }, { SCTargetX, SC_BTN_X }, { SCTargetY, SC_BTN_Y }, { SCTargetLB, SC_BTN_LB }, { SCTargetRB, SC_BTN_RB },
    };
    NSMutableArray<NSMutableArray<NSValue *> *> *spans = [NSMutableArray array];
    for (int i = 0; i < list->count; i++) [spans addObject:[NSMutableArray array]];
    SCCommandList stand = *list;
    for (int i = 0; i < stand.count; i++) {
        stand.commands[i].targetCount = 1;
        stand.commands[i].targets[0] = (uint8_t)lanes[i].target;
        stand.commands[i].cycle = false;
        if (stand.commands[i].type == SCPressChord) stand.commands[i].partner = stand.commands[i].partner == held ? SCInputR4 : SCInputL5;
    }
    NSMutableData *storage = [NSMutableData dataWithLength:sizeof(SCLayout)];
    SCLayout *layout = storage.mutableBytes;
    SCLayoutSetDefaults(layout);
    SCLayoutSetCommands(layout, SCInputL4, &stand);
    SCEngine *engine = SCEngineCreate(layout, (SCEngineOptions){ 0 });
    if (!engine) return spans;
    SCRawState state;
    memset(&state, 0, sizeof(state));
    NSInteger from[SC_MAX_COMMANDS];
    for (int i = 0; i < SC_MAX_COMMANDS; i++) from[i] = -1;
    const NSUInteger step = 4;
    for (NSUInteger ms = 0; ms <= length; ms += step) {
        BOOL down = NO;
        for (NSValue *press in presses) down = down || NSLocationInRange(ms, press.rangeValue);
        state.seq++;
        state.buttons = (down ? SC_BTN_L4 : 0) | (held != SCInputCount ? SC_BTN_R4 : 0);
        SCEngineOutput out;
        SCEngineUpdate(engine, &state, 1 + ms / 1000.0, &out);
        for (int i = 0; i < list->count; i++) {
            BOOL on = (out.buttons & lanes[i].bit) != 0;
            if (on && from[i] < 0) from[i] = (NSInteger)ms;
            if (from[i] >= 0 && (!on || ms + step > length)) {
                [spans[(NSUInteger)i] addObject:[NSValue valueWithRange:NSMakeRange((NSUInteger)from[i], ms - (NSUInteger)from[i])]];
                from[i] = -1;
            }
        }
    }
    SCEngineFree(engine);
    return spans;
}

- (NSArray<SCFormSection *> *)buildSections {
    SCCommandList list;
    SCLayoutGetCommands(self.editor.settings.layout, _input, &list);
    NSUInteger longest = 0, delays = 0, apart = 300;
    SCInput partner = SCInputCount;     // the one of the first chord
    for (int i = 0; i < list.count; i++) {
        const SCCommand *c = &list.commands[i];
        if (c->type == SCPressLong) longest = MAX(longest, c->pressTime);
        if (c->type == SCPressDouble) apart = c->pressTime;
        if (c->type == SCPressChord && partner == SCInputCount) partner = (SCInput)c->partner;
        delays = MAX(delays, (NSUInteger)c->startDelay + c->endDelay);
    }
    if (partner != SCInputCount && _ways.numberOfSegments == 3) [_ways insertSegmentWithTitle:SCText(@"组合键", @"Chord") atIndex:3 animated:NO];
    if (partner == SCInputCount && _ways.numberOfSegments == 4) {
        [_ways removeSegmentAtIndex:3 animated:NO];
        if (_way == 3) _ways.selectedSegmentIndex = _way = 0;
    }
    SCInput held = _way == 3 ? partner : SCInputCount;
    NSArray<NSValue *> *presses;
    if (_way == 0) presses = @[[NSValue valueWithRange:NSMakeRange(100, 100)]];
    else if (_way == 1) presses = @[[NSValue valueWithRange:NSMakeRange(100, MAX(longest, 400) + 300)]];
    else if (_way == 3) presses = @[[NSValue valueWithRange:NSMakeRange(200, 300)]];
    else presses = @[[NSValue valueWithRange:NSMakeRange(100, MIN(80, apart / 4))], [NSValue valueWithRange:NSMakeRange(100 + MIN(200, apart * 2 / 3), 150)]];
    NSUInteger length = NSMaxRange(presses.lastObject.rangeValue) + delays + MAX(apart, 200) + 100;
    length = (length + 199) / 200 * 200;

    NSString *hand = SCText(@"手按住 %@", @"You hold %@");
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithObject:[NSString stringWithFormat:hand, SCControlTitle(_input)]];
    NSMutableArray<NSArray<NSValue *> *> *spans = [NSMutableArray arrayWithObject:presses];
    if (held != SCInputCount) {
        [titles insertObject:[NSString stringWithFormat:hand, SCControlTitle(held)] atIndex:0];
        [spans insertObject:@[[NSValue valueWithRange:NSMakeRange(0, length)]] atIndex:0];
    }
    NSUInteger hands = titles.count;
    for (int i = 0; i < list.count; i++) {
        SCCommand *c = &list.commands[i];
        [titles addObject:[NSString stringWithFormat:SCText(@"%@：%@", @"%@: %@"), SCPressTitle((SCPressType)c->type), [self.editor titleOfCommand:c]]];
    }
    [spans addObjectsFromArray:play(&list, presses, held, length)];
    [_timeline showTitles:titles spans:spans hands:hands length:length];

    NSMutableArray<SCFormSection *> *sections = [NSMutableArray array];
    [sections addObject:[SCFormSection header:nil footer:SCText(@"横轴是毫秒。蓝色是每个指令按着的时间，用插件自己的判断逻辑算出来的，和游戏里一样。",
                                                                     @"The scale is in milliseconds. Blue is when each command is on, worked out by the tweak itself, as in a game.") rows:@[
        [SCRow view:_ways height:32], [SCRow view:_timeline height:titles.count * kLane + kAxis],
    ]]];
    NSMutableArray<SCRow *> *rows = [NSMutableArray array];
    __weak SCTimingPage *weakSelf = self;
    SCEditor *editor = self.editor;
    SCInput input = _input;
    for (int i = 0; i < list.count; i++) {
        SCCommand *c = &list.commands[i];
        int index = i;
        SCRow *row = [SCRow title:[editor titleOfCommand:c] value:SCPressTitle((SCPressType)c->type) opens:^{
            return [[SCCommandPage alloc] initWithEditor:editor input:input index:index];
        } from:self];
        row.detail = [editor notesOfCommand:c on:input];
        [rows addObject:row];
    }
    SCRow *add = [SCRow button:SCText(@"再加一个指令…", @"Add an Extra Command…") action:^(UIView *source) { if (weakSelf) addCommand(weakSelf, input); }];
    if (list.count < SC_MAX_COMMANDS) [rows addObject:add];
    [sections addObject:[SCFormSection header:SCText(@"指令", @"Commands") footer:nil rows:rows]];
    return sections;
}

@end
