// SCCommandPages — see SCCommandPages.h.

#import "SCCommandPages.h"

#import "SCLayoutTitles.h"
#include "SCEngine.h"

static NSString *inputName(SCInput input) {
    SCSource source = SCInputSource(input);
    return source == SCSourceButtons ? SCInputTitle(input) : [NSString stringWithFormat:@"%@ · %@", SCSourceTitle(source), SCInputTitle(input)];
}

static BOOL isHeld(uint8_t type) { return type == SCPressRegular || type == SCPressLong || type == SCPressDouble; }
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
    [page ask:@"指令的名称" message:@"给自己看的，例如“换弹”。留空就显示它按的键。" text:@(list.commands[index].name) numeric:NO done:^(NSString *text) {
        NSString *name = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        [editor changeCommandsOf:input with:^(SCCommandList *commands) {
            if (index >= commands->count) return;
            // As much of it as fits, without splitting a character.
            char bytes[SC_NAME_BYTES] = "";
            [name getBytes:bytes maxLength:SC_NAME_BYTES - 1 usedLength:NULL encoding:NSUTF8StringEncoding options:0
                     range:NSMakeRange(0, name.length) remainingRange:NULL];
            memcpy(commands->commands[index].name, bytes, SC_NAME_BYTES);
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

static UIMenu *commandMenu(SCEditorPage *page, SCInput input, NSInteger index, const SCCommandList *list) {
    SCEditor *editor = page.editor;
    __weak SCEditorPage *weakPage = page;
    const SCCommand *command = &list->commands[index];
    NSMutableArray<UIMenuElement *> *types = [NSMutableArray array];
    for (int type = 0; type < SCPressTypeCount; type++) {
        UIAction *choose = item(SCPressTitle((SCPressType)type), nil, 0, ^{
            [editor changeCommandsOf:input with:^(SCCommandList *commands) {
                if (index < commands->count) SCCommandSetType(&commands->commands[index], input, (SCPressType)type);
            }];
            [weakPage reload];
        });
        choose.state = command->type == type ? UIMenuElementStateOn : UIMenuElementStateOff;
        [types addObject:choose];
    }
    UIMenuElementAttributes full = list->count >= SC_MAX_COMMANDS ? UIMenuElementAttributesDisabled : 0;
    UIMenuElementAttributes many = command->targetCount >= SC_MAX_TARGETS ? UIMenuElementAttributesDisabled : 0;
    NSMutableArray<UIMenuElement *> *edit = [NSMutableArray arrayWithArray:@[
        item(@"设置…", @"slider.horizontal.3", 0, ^{ [weakPage push:[[SCCommandPage alloc] initWithEditor:editor input:input index:index]]; }),
        item(@"命名…", @"character.cursor.ibeam", 0, ^{ if (weakPage) renameCommand(weakPage, input, index); }),
    ]];
    NSArray<UIMenuElement *> *add = @[
        item(@"再加一个指令…", @"plus.square.on.square", full, ^{ if (weakPage) addCommand(weakPage, input); }),
        item(@"同时再按一个键…", @"plus.circle", many, ^{
            [weakPage push:[[SCTargetsPage alloc] initWithEditor:editor input:input index:index mode:SCTargetsAdd]];
        }),
        item(@"看按下时的效果…", @"timeline.selection", 0, ^{ [weakPage push:[[SCTimingPage alloc] initWithEditor:editor input:input]]; }),
    ];
    NSMutableArray<UIMenuElement *> *end = [NSMutableArray array];
    if (editor.settings.layout->custom[input]) {
        [end addObject:item([SCInputTitle(input) stringByAppendingString:@" 恢复默认"], @"arrow.counterclockwise", 0, ^{
            SCLayoutResetCommands(editor.settings.layout, input);
            [editor changed];
            [weakPage reload];
        })];
    }
    [end addObject:item(@"移除这个指令", @"trash", UIMenuElementAttributesDestructive, ^{
        removeCommand(editor, input, index);
        [weakPage reload];
    })];
    UIMenu *(^group)(NSArray<UIMenuElement *> *) = ^(NSArray<UIMenuElement *> *children) {
        return [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:children];
    };
    UIMenu *type = [UIMenu menuWithTitle:[@"按下方式：" stringByAppendingString:SCPressTitle((SCPressType)command->type)]
                                   image:[UIImage systemImageNamed:@"hand.tap"] identifier:nil options:0 children:types];
    return [UIMenu menuWithTitle:@"" children:@[type, group(edit), group(add), group(end)]];
}

SCRow *SCCommandRow(SCEditorPage *page, SCInput input, NSInteger index) {
    SCEditor *editor = page.editor;
    SCCommandList list;
    SCLayoutGetCommands(editor.settings.layout, input, &list);
    BOOL none = index >= list.count;
    __weak SCEditorPage *weakPage = page;
    SCRow *row = [SCRow title:SCInputTitle(input) value:none ? @"添加指令" : SCCommandTitle(&list.commands[index]) action:^(UIView *source) {
        [weakPage push:[[SCTargetsPage alloc] initWithEditor:editor input:input index:index mode:SCTargetsReplace]];
    }];
    NSString *notes = none ? nil : SCCommandNotes(input, &list.commands[index]);
    row.detail = notes ?: (index == 0 ? SCInputDetail(input) : nil);
    row.placeholder = none;
    row.changed = editor.settings.layout->custom[input] != 0;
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
    SCInput _input;
    NSInteger _index;
    SCTargetsMode _mode;
    BOOL _several;                      // picks are added and taken away one by one
    NSMutableDictionary<NSNumber *, UIButton *> *_keys;
    UILayoutGuide *_key;                // as wide as a key: narrower where two crosses would not fit side by side
    NSMutableArray<NSLayoutConstraint *> *_widths;      // what refers to it
    UILabel *_now;
}

- (instancetype)initWithEditor:(SCEditor *)editor input:(SCInput)input index:(NSInteger)index mode:(SCTargetsMode)mode {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _editor = editor;
        _input = input;
        _index = index;
        _mode = mode;
        _keys = [NSMutableDictionary dictionary];
        self.title = inputName(input);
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

    NSMutableArray<UIView *> *parts = [NSMutableArray arrayWithObject:_now];
    if (_mode == SCTargetsReplace) {
        UILabel *text = [UILabel new];
        text.text = @"同时按多个键";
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
              with:[self cross:@[@(SCTargetY), @(SCTargetX), @0, @(SCTargetB), @(SCTargetA)]] title:@"十字键" and:@"主按键"],
        [self pair:[self cross:@[@(SCTargetLStickUp), @(SCTargetLStickLeft), @(SCTargetL3), @(SCTargetLStickRight), @(SCTargetLStickDown)]]
              with:[self cross:@[@(SCTargetRStickUp), @(SCTargetRStickLeft), @(SCTargetR3), @(SCTargetRStickRight), @(SCTargetRStickDown)]]
             title:@"左摇杆" and:@"右摇杆"],
        [self line:@[@(SCTargetView), @(SCTargetSteam), @(SCTargetMenu)]],
        [self group:@"背键自己的信号（很多游戏不认识）" view:[self line:@[@(SCTargetPaddleL4), @(SCTargetPaddleL5), @(SCTargetPaddleR5), @(SCTargetPaddleR4)]]],
        [self group:@"插件" view:[self line:@[@(SCTargetOverlay)]]],
    ]];
    if (exists && _mode == SCTargetsReplace) {
        UIButton *none = [UIButton buttonWithType:UIButtonTypeSystem];
        [none setTitle:@"移除这个指令" forState:UIControlStateNormal];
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
    [self showChosen];
}

#pragma mark The picture of a controller

- (UIView *)key:(NSNumber *)target {
    SCTarget t = (SCTarget)target.intValue;
    UIButton *key = [UIButton buttonWithType:UIButtonTypeSystem];
    key.tag = t;
    key.accessibilityLabel = SCTargetTitle(t);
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

- (void)showChosen {
    SCCommand command;
    BOOL exists = [self getCommand:&command];
    command.name[0] = 0;
    _now.text = _mode == SCTargetsAdd ? [NSString stringWithFormat:@"除了 %@，还要按：", SCCommandTitle(&command)]
              : exists ? [NSString stringWithFormat:@"现在：%@", SCCommandTitle(&command)] : @"选一个要按的键";
    for (NSNumber *target in _keys) {
        BOOL chosen = NO;
        for (int i = 0; exists && i < command.targetCount; i++) chosen = chosen || command.targets[i] == target.intValue;
        UIButton *key = _keys[target];
        UIButtonConfiguration *look = chosen ? [UIButtonConfiguration filledButtonConfiguration] : [UIButtonConfiguration grayButtonConfiguration];
        look.title = SCTargetShortTitle((SCTarget)target.intValue);
        look.titleLineBreakMode = NSLineBreakByTruncatingTail;      // one line
        look.titleTextAttributesTransformer = ^(NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *own = [attributes mutableCopy];
            // Larger with larger text, as far as "R3" fits on a key.
            own[NSFontAttributeName] = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:17] maximumPointSize:21];
            return own;
        };
        look.contentInsets = NSDirectionalEdgeInsetsMake(4, 4, 4, 4);
        look.cornerStyle = UIButtonConfigurationCornerStyleMedium;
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

- (void)picked:(UIButton *)key {
    uint8_t target = (uint8_t)key.tag;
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
    if (several && !adding) [self showChosen];
    else [self.navigationController popViewControllerAnimated:YES];
}

- (void)removeTapped { removeAndLeave(self, _editor, _input, _index); }

@end

#pragma mark - The settings of a command

@implementation SCCommandPage {
    SCInput _input;
    NSInteger _index;
}

- (instancetype)initWithEditor:(SCEditor *)editor input:(SCInput)input index:(NSInteger)index {
    if ((self = [super initWithEditor:editor title:inputName(input)])) {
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
    SCRow *row = [SCRow title:title number:value from:minimum to:maximum step:10 text:^(double n) { return [NSString stringWithFormat:@"%g 毫秒", n]; }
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
    SCRow *type = [SCRow title:@"按下方式" value:SCPressTitle((SCPressType)command.type) opens:^UIViewController *{
        NSMutableArray<NSString *> *titles = [NSMutableArray array], *details = [NSMutableArray array];
        for (int i = 0; i < SCPressTypeCount; i++) { [titles addObject:SCPressTitle((SCPressType)i)]; [details addObject:SCPressDetail((SCPressType)i)]; }
        return [[SCChoicePage alloc] initWithEditor:editor title:@"按下方式" choices:titles details:details selected:command.type chosen:^(NSInteger chosen) {
            [editor changeCommandsOf:input with:^(SCCommandList *commands) {
                if (index < commands->count) SCCommandSetType(&commands->commands[index], input, (SCPressType)chosen);
            }];
        }];
    } from:self];
    type.detail = SCPressDetail((SCPressType)command.type);
    [what addObject:type];
    if (isTimed(command.type)) {
        [what addObject:[self time:command.type == SCPressLong ? @"长按时间" : @"两次按下的间隔" detail:command.type == SCPressLong ? @"按住这么久才算长按" : @"第二下要在这段时间内按下"
                             value:command.pressTime from:100 to:1500 typedFrom:50 to:5000 usual:usual.pressTime
                               set:^(SCCommand *c, uint16_t v) { c->pressTime = v; }]];
    }
    SCCommand plain = command;
    plain.name[0] = 0;
    SCRow *targets = [SCRow title:@"按什么" value:SCCommandTitle(&plain) opens:^{
        return [[SCTargetsPage alloc] initWithEditor:editor input:input index:index mode:SCTargetsReplace];
    } from:self];
    [what addObject:targets];
    SCRow *name = [SCRow title:@"名称" value:command.name[0] ? @(command.name) : @"没有" action:^(UIView *source) { if (weakSelf) renameCommand(weakSelf, input, index); }];
    name.placeholder = !command.name[0];
    [what addObject:name];

    NSMutableArray<SCRow *> *when = [NSMutableArray arrayWithArray:@[
        [self time:@"开始延迟" detail:@"按下后过这么久才触发" value:command.startDelay from:0 to:500 typedFrom:0 to:2000 usual:0 set:^(SCCommand *c, uint16_t v) { c->startDelay = v; }],
        [self time:@"结束延迟" detail:@"松开后再多按这么久" value:command.endDelay from:0 to:500 typedFrom:0 to:2000 usual:0 set:^(SCCommand *c, uint16_t v) { c->endDelay = v; }],
        [SCRow title:@"看按下时的效果" value:nil opens:^{ return [[SCTimingPage alloc] initWithEditor:editor input:input]; } from:self],
    ]];

    NSMutableArray<SCRow *> *how = [NSMutableArray array];
    BOOL triggerRepeats = (input >= SCInputLTSoft && input <= SCInputRTFull) && layout->values[SCInputSource(input)][SCSetTriggerRepeat];
    if (isHeld(command.type)) {
        SCRow *repeat = [self toggle:@"连发" detail:triggerRepeats ? @"现在由扳机自己的“连发”决定" : @"按住时反复按下" on:command.repeat || triggerRepeats
                                 set:^(SCCommand *c, BOOL on) { c->repeat = on; }];
        repeat.dimmed = triggerRepeats;
        [how addObject:repeat];
        if (command.repeat && !triggerRepeats) {
            [how addObject:[self time:@"连发间隔" detail:@"从一次按下到下一次按下" value:command.repeatInterval from:40 to:500 typedFrom:40 to:2000 usual:usual.repeatInterval
                                  set:^(SCCommand *c, uint16_t v) { c->repeatInterval = v; }]];
        }
    }
    [how addObject:[self toggle:@"按一下保持" detail:@"按一次开始，再按一次结束" on:command.toggle set:^(SCCommand *c, BOOL on) { c->toggle = on; }]];
    if (command.targetCount > 1) {
        [how addObject:[self toggle:@"轮流按" detail:@"每次触发按下一个键，而不是同时按" on:command.cycle set:^(SCCommand *c, BOOL on) { c->cycle = on; }]];
    }
    if (command.type == SCPressRegular || command.type == SCPressRelease) {
        [how addObject:[self toggle:@"让长按和双击先判断" detail:@"同一个键还有长按或双击时，等确定不是它们才触发；关闭后总是立即触发" on:command.interruptable
                                set:^(SCCommand *c, BOOL on) { c->interruptable = on; }]];
    }
    [how addObject:[self toggle:@"没按时触发" detail:@"反过来：松开时按着，按住时放开" on:command.invert set:^(SCCommand *c, BOOL on) { c->invert = on; }]];

    SCSource source = SCInputSource(input);
    BOOL decided = SCSettingApplies(layout, source, SCSetHaptics) && layout->values[source][SCSetHaptics] != SCOverrideCommand;
    SCRow *haptics = [SCRow title:@"震感" value:SCHapticLevelTitle((SCHapticLevel)command.haptics) opens:^UIViewController *{
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        for (int i = 0; i < SCHapticLevelCount; i++) [titles addObject:SCHapticLevelTitle((SCHapticLevel)i)];
        return [[SCChoicePage alloc] initWithEditor:editor title:@"震感" choices:titles details:nil selected:command.haptics chosen:^(NSInteger chosen) {
            [editor changeCommandsOf:input with:^(SCCommandList *commands) { if (index < commands->count) commands->commands[index].haptics = (uint8_t)chosen; }];
        }];
    } from:self];
    haptics.changed = command.haptics != usual.haptics;
    haptics.detail = decided ? [NSString stringWithFormat:@"现在由“%@”的设置统一决定：%@", SCSourceTitle(source),
                                                          SCSettingChoiceTitle(SCSetHaptics, layout->values[source][SCSetHaptics])]
                             : @"触发和结束时，手柄轻震一下";

    SCRow *remove = [SCRow button:@"移除这个指令" action:^(UIView *view) { if (weakSelf) removeAndLeave(weakSelf, editor, input, index); }];
    remove.destructive = YES;
    return @[
        [SCFormSection header:nil footer:nil rows:what],
        [SCFormSection header:@"时间" footer:nil rows:when],
        [SCFormSection header:@"方式" footer:nil rows:how],
        [SCFormSection header:@"手感" footer:nil rows:@[haptics]],
        [SCFormSection header:nil footer:nil rows:@[remove]],
    ];
}

@end

#pragma mark - What the commands do over time

// Lanes with bars: when each command is on.
@interface SCTimelineView : UIView
// `spans` has for each lane the ranges (NSRange, in ms) in which it is on.
- (void)showTitles:(NSArray<NSString *> *)titles spans:(NSArray<NSArray<NSValue *> *> *)spans length:(NSUInteger)length;
@end

static const CGFloat kLane = 44, kAxis = 18;

@implementation SCTimelineView {
    NSArray<NSString *> *_titles;
    NSArray<NSArray<NSValue *> *> *_spans;
    NSUInteger _length;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        self.contentMode = UIViewContentModeRedraw;
        self.isAccessibilityElement = YES;
    }
    return self;
}

- (void)showTitles:(NSArray<NSString *> *)titles spans:(NSArray<NSArray<NSValue *> *> *)spans length:(NSUInteger)length {
    _titles = titles;
    _spans = spans;
    _length = MAX(length, 1);
    NSMutableArray<NSString *> *said = [NSMutableArray array];
    [titles enumerateObjectsUsingBlock:^(NSString *title, NSUInteger i, BOOL *stop) {
        NSMutableArray<NSString *> *times = [NSMutableArray array];
        for (NSValue *span in spans[i]) [times addObject:[NSString stringWithFormat:@"%lu 到 %lu 毫秒", (unsigned long)span.rangeValue.location, (unsigned long)NSMaxRange(span.rangeValue)]];
        [said addObject:[NSString stringWithFormat:@"%@：%@", title, times.count ? [times componentsJoinedByString:@"，"] : @"不触发"]];
    }];
    self.accessibilityLabel = [said componentsJoinedByString:@"；"];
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
        [(i == 0 ? [UIColor secondaryLabelColor] : self.tintColor) setFill];
        for (NSValue *span in self->_spans[i]) {
            CGFloat from = at(span.rangeValue.location), to = at(NSMaxRange(span.rangeValue));
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(from, top + 20, MAX(to - from, 2), 14) cornerRadius:4] fill];
        }
    }];
}

@end

@implementation SCTimingPage {
    SCInput _input;
    NSInteger _way;             // 0 a short press, 1 a long one, 2 two
    UISegmentedControl *_ways;
    SCTimelineView *_timeline;
}

- (instancetype)initWithEditor:(SCEditor *)editor input:(SCInput)input {
    if ((self = [super initWithEditor:editor title:[inputName(input) stringByAppendingString:@" 的效果"]])) {
        _input = input;
        _ways = [[UISegmentedControl alloc] initWithItems:@[@"短按", @"长按", @"按两下"]];
        _ways.selectedSegmentIndex = 0;
        [_ways addTarget:self action:@selector(wayChanged) forControlEvents:UIControlEventValueChanged];
        _timeline = [SCTimelineView new];
    }
    return self;
}

- (void)wayChanged { _way = _ways.selectedSegmentIndex; [self reload]; }

// Lets the engine itself play the commands: each presses a button of its own, on a layout
// that has nothing else.
static NSArray<NSArray<NSValue *> *> *play(const SCCommandList *list, NSArray<NSValue *> *presses, NSUInteger length) {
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
        state.buttons = down ? SC_BTN_L4 : 0;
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
    for (int i = 0; i < list.count; i++) {
        const SCCommand *c = &list.commands[i];
        if (c->type == SCPressLong) longest = MAX(longest, c->pressTime);
        if (c->type == SCPressDouble) apart = c->pressTime;
        delays = MAX(delays, (NSUInteger)c->startDelay + c->endDelay);
    }
    NSArray<NSValue *> *presses;
    if (_way == 0) presses = @[[NSValue valueWithRange:NSMakeRange(100, 100)]];
    else if (_way == 1) presses = @[[NSValue valueWithRange:NSMakeRange(100, MAX(longest, 400) + 300)]];
    else presses = @[[NSValue valueWithRange:NSMakeRange(100, MIN(80, apart / 4))], [NSValue valueWithRange:NSMakeRange(100 + MIN(200, apart * 2 / 3), 150)]];
    NSUInteger length = NSMaxRange(presses.lastObject.rangeValue) + delays + MAX(apart, 200) + 100;
    length = (length + 199) / 200 * 200;

    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithObject:[NSString stringWithFormat:@"手按住 %@", inputName(_input)]];
    for (int i = 0; i < list.count; i++) {
        SCCommand *c = &list.commands[i];
        [titles addObject:[NSString stringWithFormat:@"%@：%@", SCPressTitle((SCPressType)c->type), SCCommandTitle(c)]];
    }
    NSMutableArray<NSArray<NSValue *> *> *spans = [NSMutableArray arrayWithObject:presses];
    [spans addObjectsFromArray:play(&list, presses, length)];
    [_timeline showTitles:titles spans:spans length:length];

    NSMutableArray<SCFormSection *> *sections = [NSMutableArray array];
    [sections addObject:[SCFormSection header:nil footer:@"横轴是毫秒。蓝色是每个指令按着的时间，用插件自己的判断逻辑算出来的，和游戏里一样。" rows:@[
        [SCRow view:_ways height:32], [SCRow view:_timeline height:titles.count * kLane + kAxis],
    ]]];
    NSMutableArray<SCRow *> *rows = [NSMutableArray array];
    __weak SCTimingPage *weakSelf = self;
    SCEditor *editor = self.editor;
    SCInput input = _input;
    for (int i = 0; i < list.count; i++) {
        SCCommand *c = &list.commands[i];
        int index = i;
        SCRow *row = [SCRow title:SCCommandTitle(c) value:SCPressTitle((SCPressType)c->type) opens:^{
            return [[SCCommandPage alloc] initWithEditor:editor input:input index:index];
        } from:self];
        row.detail = SCCommandNotes(input, c);
        [rows addObject:row];
    }
    SCRow *add = [SCRow button:@"再加一个指令…" action:^(UIView *source) { if (weakSelf) addCommand(weakSelf, input); }];
    if (list.count < SC_MAX_COMMANDS) [rows addObject:add];
    [sections addObject:[SCFormSection header:@"指令" footer:nil rows:rows]];
    return sections;
}

@end
