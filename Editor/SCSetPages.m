// SCSetPages — see SCSetPages.h.

#import "SCSetPages.h"

#import "SCCommandPages.h"
#import "SCLanguage.h"
#import "SCLayoutTitles.h"

NSString *const SCSetSymbol = @"square.stack.3d.up", *const SCLayerSymbol = @"square.2.stack.3d";

#pragma mark - In words

NSString *SCSetsText(const SCProfile *profile) {
    int sets = profile->setCount, layers = 0;
    for (int i = 0; i < sets; i++) layers += profile->sets[i]->layerCount;
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    if (sets > 1) [texts addObject:[NSString stringWithFormat:SCText(@"%d 个动作集", @"%d Sets"), sets]];
    if (layers) [texts addObject:layers == 1 ? SCText(@"1 个动作层", @"1 Layer") : [NSString stringWithFormat:SCText(@"%d 个动作层", @"%d Layers"), layers]];
    return texts.count ? [texts componentsJoinedByString:SCText(@"，", @", ")] : nil;
}

// "L4、R4": what presses `target` in the set, or nil.
static NSString *controlsPressing(SCTweakSettings *settings, SCTarget target, int set) {
    NSMutableOrderedSet<NSString *> *titles = [NSMutableOrderedSet orderedSet];
    [settings eachCommandInSet:set pressing:target do:^(SCInput input, int index, const SCCommand *command) { [titles addObject:SCControlTitle(input)]; }];
    return titles.count ? [titles.array componentsJoinedByString:SCText(@"、", @" or ")] : nil;
}

NSString *SCLayerHolders(SCTweakSettings *settings, SCPlace place) {
    return controlsPressing(settings, (SCTarget)(SCTargetHoldLayer + place.layer), place.set);
}

static NSString *whenLayerIsOn(SCTweakSettings *settings, SCPlace place) {
    NSString *held = SCLayerHolders(settings, place);
    if (held) return [NSString stringWithFormat:SCText(@"按住 %@ 时起作用", @"On while %@ is held"), held];
    SCTarget add = (SCTarget)(SCTargetAddLayer + place.layer);
    NSString *added = controlsPressing(settings, add, place.set);
    if (added) return [NSString stringWithFormat:SCText(@"用 %@ 打开", @"Turned on with %@"), added];
    if (SCActionSetPresses(settings.profile->sets[place.set], add)) return SCText(@"在别的动作层里打开", @"Turned on in another layer");
    return SCText(@"还没有按键打开它", @"No button turns it on yet");
}

NSString *SCLayerSummary(SCTweakSettings *settings, SCPlace place) {
    return [NSString stringWithFormat:SCText(@"%@。没有改过的，都和动作集一样。", @"%@. What you do not change is as in the action set."), whenLayerIsOn(settings, place)];
}

static NSString *whenSetIsUsed(SCTweakSettings *settings, int set) {
    if (set == 0) return SCText(@"游戏开始时用它", @"In use when a game starts");
    const SCProfile *profile = settings.profile;
    SCTarget target = (SCTarget)(SCTargetSet + set);
    NSString *controls = nil;
    BOOL presses = NO;
    for (int from = 0; from < profile->setCount && !controls; from++) {
        if (from == set) continue;
        controls = controlsPressing(settings, target, from);
        presses = presses || SCActionSetPresses(profile->sets[from], target);
    }
    if (controls) return [NSString stringWithFormat:SCText(@"用 %@ 换到它", @"Changed to with %@"), controls];
    return presses ? SCText(@"在动作层里换到它", @"Changed to in a layer") : SCText(@"还没有按键换到它", @"No button changes to it yet");
}

#pragma mark - What the pages share

static void noRoom(SCEditorPage *page, SCInput input) {
    [page alert:SCText(@"没有位置了", @"There Is No Room Left")
        message:[NSString stringWithFormat:SCText(@"%@ 已经有 %d 个指令。先移除一个。", @"%@ has %d commands already. Remove one first."), SCControlTitle(input), SC_MAX_COMMANDS]];
}

// The page in place of `page`, which the player does not want to come back to.
static void goOnTo(UIViewController *page, UIViewController *next) {
    NSMutableArray<UIViewController *> *pages = [page.navigationController.viewControllers mutableCopy];
    [pages removeObject:page];
    [pages addObject:next];
    [page.navigationController setViewControllers:pages animated:YES];
}

// The name of a set or a layer.
static SCRow *nameRow(SCEditorPage *page, NSString *message) {
    SCEditor *editor = page.editor;
    SCPlace place = page.place;
    const SCActionSet *set = editor.settings.profile->sets[place.set];
    NSString *name = @(place.layer < 0 ? set->name : set->layers[place.layer]->name);
    __weak SCEditorPage *weakPage = page;
    SCRow *row = [SCRow title:SCText(@"名称", @"Name") value:name.length ? name : SCText(@"没有", @"None") action:^(UIView *source) {
        [weakPage ask:SCText(@"名称", @"Name") message:message text:name numeric:NO done:^(NSString *text) {
            [editor.settings setName:text ofSet:place.set layer:place.layer];
            [editor changed];
            [weakPage reload];
        }];
    }];
    row.placeholder = !name.length;
    row.identifier = @"name";
    return row;
}

// Leads to the settings of a command of set `from`.
static SCRow *commandRow(SCEditorPage *page, int from, SCInput input, int index, NSString *value, NSString *detail) {
    SCEditor *editor = page.editor;
    SCRow *row = [SCRow title:SCControlTitle(input) value:value opens:^UIViewController *{
        SCCommandPage *next = [[SCCommandPage alloc] initWithEditor:editor input:input index:index];
        next.place = (SCPlace){ from, -1 };
        return next;
    } from:page];
    row.detail = detail;
    return row;
}

// Asks for a control that can have a command in one of the sets that are `asked`.
static UIViewController *controlPage(SCEditor *editor, NSString *title, BOOL (^asked)(int set), BOOL (^add)(SCInput input)) {
    return [[SCControlsPage alloc] initWithEditor:editor title:title selected:SCInputCount allowed:^BOOL(SCInput input) {
        const SCProfile *profile = editor.settings.profile;
        for (int set = 0; set < profile->setCount; set++) {
            if (asked(set) && SCInputExists(input, (SCBehavior)profile->sets[set]->layout.behavior[SCInputSource(input)])) return YES;
        }
        return NO;
    } chosen:^(SCControlsPage *page, SCInput input) {
        if (!add(input)) { noRoom(page, input); return; }
        [editor changed];
        [page.navigationController popViewControllerAnimated:YES];
    }];
}

static SCRow *addRow(NSString *title, NSString *identifier, SCRowAction action) {
    SCRow *row = [SCRow button:title action:action];
    row.symbol = @"plus";
    row.identifier = identifier;
    return row;
}

static SCRow *editRow(SCEditorPage *page, NSString *title) {
    __weak SCEditorPage *weakPage = page;
    SCRow *row = [SCRow button:title action:^(UIView *source) { if (weakPage) [weakPage.editor edit:weakPage.place from:weakPage]; }];
    row.identifier = @"edit";
    return row;
}

#pragma mark - All sets

@implementation SCSetsPage

- (instancetype)initWithEditor:(SCEditor *)editor { return [super initWithEditor:editor title:SCText(@"动作集", @"Action Sets")]; }

- (SCPlace)place { return self.editor.place; }
- (BOOL)namesPlace { return NO; }

- (SCRow *)rowOf:(SCPlace)place title:(NSString *)title detail:(NSString *)detail {
    SCEditor *editor = self.editor;
    SCPlace chosen = editor.place;
    BOOL set = place.layer < 0;
    __weak SCSetsPage *weakSelf = self;
    SCRow *row = [SCRow title:title value:nil action:^(UIView *source) { if (weakSelf) [editor edit:place from:weakSelf]; }];
    row.symbol = set ? SCSetSymbol : SCLayerSymbol;
    row.detail = detail;
    row.checked = place.set == chosen.set && place.layer == chosen.layer;
    row.hasGear = YES;
    row.gearAction = ^(UIView *source) {
        [weakSelf push:set ? [[SCSetPage alloc] initWithEditor:editor place:place] : [[SCLayerPage alloc] initWithEditor:editor place:place]];
    };
    row.identifier = set ? [NSString stringWithFormat:@"set%d", place.set + 1] : [NSString stringWithFormat:@"set%d.layer%d", place.set + 1, place.layer + 1];
    return row;
}

// What a new set starts from.
- (UIViewController *)startPage {
    SCEditor *editor = self.editor;
    const SCProfile *profile = editor.settings.profile;
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (int set = 0; set < profile->setCount; set++) [titles addObject:[NSString stringWithFormat:SCText(@"和“%@”一样", @"A Copy of “%@”"), SCSetTitle(profile, set)]];
    [titles addObject:SCText(@"默认的布局", @"The Default Layout")];
    __block __weak SCChoicePage *weakPage;
    SCChoicePage *page = [[SCChoicePage alloc] initWithEditor:editor title:SCText(@"新动作集从哪里开始", @"Start the New Set From") choices:titles details:nil selected:-1
                                                       chosen:^(NSInteger index) {
        int set = [editor.settings addSetLike:index + 1 < (NSInteger)titles.count ? (int)index : -1 name:nil];
        if (set < 0 || !weakPage) return;
        [editor changed];
        goOnTo(weakPage, [[SCSetPage alloc] initWithEditor:editor place:(SCPlace){ set, -1 }]);
    }];
    page.staysOpen = YES;
    weakPage = page;
    return page;
}

- (NSArray<SCFormSection *> *)buildSections {
    SCEditor *editor = self.editor;
    SCTweakSettings *settings = editor.settings;
    const SCProfile *profile = settings.profile;
    // In a game: what is on at the moment.
    int used = -1;
    uint8_t on = 0;
    if ([editor.host respondsToSelector:@selector(editorCurrentSet:)]) used = [editor.host editorCurrentSet:&on];
    __weak SCSetsPage *weakSelf = self;
    NSMutableArray<SCFormSection *> *sections = [NSMutableArray array];
    for (int set = 0; set < profile->setCount; set++) {
        SCRow *row = [self rowOf:(SCPlace){ set, -1 } title:SCSetTitle(profile, set) detail:whenSetIsUsed(settings, set)];
        if (set == used && profile->setCount > 1) row.value = SCText(@"正在用", @"In Use");
        NSMutableArray<SCRow *> *rows = [NSMutableArray arrayWithObject:row];
        int layers = profile->sets[set]->layerCount;
        for (int layer = 0; layer < layers; layer++) {
            SCPlace place = { set, layer };
            NSString *changes = SCChangesText([settings changesOfLayer:layer inSet:set]) ?: SCText(@"还没有改动", @"No Changes Yet");
            row = [self rowOf:place title:SCLayerTitle(profile, set, layer) detail:[NSString stringWithFormat:@"%@ · %@", whenLayerIsOn(settings, place), changes]];
            if (set == used && on >> layer & 1) row.value = SCText(@"开着", @"On");
            [rows addObject:row];
        }
        if (layers < SC_MAX_LAYERS) {
            [rows addObject:addRow(SCText(@"添加动作层", @"Add a Layer"), [NSString stringWithFormat:@"set%d.addLayer", set + 1], ^(UIView *source) {
                int layer = [settings addLayerTo:set like:-1 name:nil];
                if (layer < 0) return;
                [editor changed];
                [weakSelf push:[[SCLayerPage alloc] initWithEditor:editor place:(SCPlace){ set, layer }]];
            })];
        }
        [sections addObject:[SCFormSection header:nil footer:nil rows:rows]];
    }
    SCRow *add = addRow(SCText(@"添加动作集", @"Add an Action Set"), @"addSet", ^(UIView *source) { if (weakSelf) [weakSelf push:[weakSelf startPage]]; });
    [sections addObject:[SCFormSection header:nil
                                       footer:SCText(@"点名称就编辑它，点齿轮改名、选按键、复制或删除。\n\n动作集是一整套布局，同一时间只用一套，用按键切换，例如走路和开车各一套。\n\n动作层叠在动作集上面，只改其中几样，例如按住瞄准键时灵敏度低一些。",
                                                     @"Tap a name to edit it, and the gear to rename it, choose its buttons, copy or delete it.\n\nAn action set is a whole layout. One is in use at a time, and buttons change between them: one for walking and one for driving, for example.\n\nA layer lies on top of its set and changes only some of it, such as a lower sensitivity while you hold the button for aiming.")
                                         rows:profile->setCount < SC_MAX_SETS ? @[add] : @[]]];
    return sections;
}

@end

#pragma mark - One set

@implementation SCSetPage

- (instancetype)initWithEditor:(SCEditor *)editor place:(SCPlace)place {
    if ((self = [super initWithEditor:editor title:SCSetTitle(editor.settings.profile, place.set)])) self.place = place;
    return self;
}

- (BOOL)namesPlace { return NO; }

- (NSArray<SCFormSection *> *)buildSections {
    SCEditor *editor = self.editor;
    SCTweakSettings *settings = editor.settings;
    const SCProfile *profile = settings.profile;
    int set = self.place.set;
    if (set >= profile->setCount) return @[];
    self.title = SCSetTitle(profile, set);
    __weak SCSetPage *weakSelf = self;
    NSMutableArray<SCFormSection *> *sections = [NSMutableArray array];
    [sections addObject:[SCFormSection header:nil footer:nil rows:@[
        nameRow(self, SCText(@"给自己看的，例如“驾驶”。", @"For your own eyes, “Driving” for example.")), editRow(self, SCText(@"编辑这个动作集", @"Edit This Action Set")),
    ]]];

    if (profile->setCount > 1) {
        NSMutableArray<SCRow *> *switches = [NSMutableArray array];
        for (int from = 0; from < profile->setCount; from++) {
            if (from == set) continue;
            [settings eachCommandInSet:from pressing:(SCTarget)(SCTargetSet + set) do:^(SCInput input, int index, const SCCommand *command) {
                NSString *notes = SCCommandNotes(input, command, profile, from), *where = [NSString stringWithFormat:SCText(@"在“%@”里", @"In “%@”"), SCSetTitle(profile, from)];
                [switches addObject:commandRow(self, from, input, index, nil, notes ? [NSString stringWithFormat:@"%@ · %@", where, notes] : where)];
            }];
        }
        [switches addObject:addRow(SCText(@"添加按键", @"Add a Button"), @"addSwitch", ^(UIView *source) {
            [weakSelf push:controlPage(editor, SCText(@"用哪个键切换", @"Change With Which Button"), ^BOOL(int from) { return from != set; },
                                       ^BOOL(SCInput input) { return [settings addSwitchToSet:set with:input]; })];
        })];
        [sections addObject:[SCFormSection header:SCText(@"换到它的按键", @"Buttons That Change to It")
                                           footer:set ? SCText(@"按一下换到这个动作集，再按一下回到第一个动作集。已经有别的作用的键要长按。",
                                                               @"One press changes to this set, the next one back to the first. A button that does something else already takes a long press.")
                                                      : SCText(@"从别的动作集回到这里。已经有别的作用的键要长按。", @"Back here from the other sets. A button that does something else already takes a long press.")
                                             rows:switches]];
    }
    [sections addObject:[SCFormSection header:SCText(@"用它的时候", @"While It Is in Use") footer:nil rows:SCInputRows(self, SCInputAlways)]];

    NSMutableArray<SCRow *> *last = [NSMutableArray array];
    if (profile->setCount < SC_MAX_SETS) {
        SCRow *copy = [SCRow button:SCText(@"复制这个动作集", @"Copy This Action Set") action:^(UIView *source) {
            int added = [settings addSetLike:set name:nil];
            if (added < 0 || !weakSelf) return;
            [editor changed];
            goOnTo(weakSelf, [[SCSetPage alloc] initWithEditor:editor place:(SCPlace){ added, -1 }]);
        }];
        copy.identifier = @"copy";
        [last addObject:copy];
    }
    if (profile->setCount > 1) {
        SCRow *remove = [SCRow button:SCText(@"删除这个动作集", @"Delete This Action Set") action:^(UIView *source) {
            [weakSelf confirm:[NSString stringWithFormat:SCText(@"删除“%@”？", @"Delete “%@”?"), weakSelf.title]
                      message:SCText(@"它的动作层一起删除，换到它的按键不再起作用。", @"Its layers are deleted with it, and the buttons that change to it no longer do.")
                       action:SCText(@"删除", @"Delete") destructive:YES then:^{
                [editor remove:(SCPlace){ set, -1 }];
                [weakSelf.navigationController popViewControllerAnimated:YES];
            }];
        }];
        remove.destructive = YES;
        remove.identifier = @"delete";
        [last addObject:remove];
    }
    if (last.count) [sections addObject:[SCFormSection header:nil footer:nil rows:last]];
    return sections;
}

@end

#pragma mark - One layer

@implementation SCLayerPage

- (instancetype)initWithEditor:(SCEditor *)editor place:(SCPlace)place {
    if ((self = [super initWithEditor:editor title:SCLayerTitle(editor.settings.profile, place.set, place.layer)])) self.place = place;
    return self;
}

- (BOOL)namesPlace { return NO; }

- (NSArray<SCFormSection *> *)buildSections {
    SCEditor *editor = self.editor;
    SCTweakSettings *settings = editor.settings;
    const SCProfile *profile = settings.profile;
    SCPlace place = self.place;
    int set = place.set, layer = place.layer;
    if (set >= profile->setCount || layer >= profile->sets[set]->layerCount) return @[];
    self.title = SCLayerTitle(profile, set, layer);
    SCShowPlace(self, [editor titleOfPlace:(SCPlace){ set, -1 }]);
    __weak SCLayerPage *weakSelf = self;
    NSMutableArray<SCFormSection *> *sections = [NSMutableArray array];
    [sections addObject:[SCFormSection header:nil footer:nil rows:@[
        nameRow(self, SCText(@"给自己看的，例如“瞄准”。", @"For your own eyes, “Aiming” for example.")), editRow(self, SCText(@"编辑这个动作层", @"Edit This Layer")),
    ]]];

    NSMutableArray<SCRow *> *switches = [NSMutableArray array];
    const struct { SCTarget first; NSString *title; } ways[] = {
        { SCTargetHoldLayer, SCText(@"按住时用", @"While Held") }, { SCTargetAddLayer, SCText(@"打开", @"Turns It On") }, { SCTargetRemoveLayer, SCText(@"关闭", @"Turns It Off") },
    };
    for (int way = 0; way < 3; way++) {
        NSString *title = ways[way].title;
        [settings eachCommandInSet:set pressing:(SCTarget)(ways[way].first + layer) do:^(SCInput input, int index, const SCCommand *command) {
            [switches addObject:commandRow(self, set, input, index, title, SCCommandNotes(input, command, profile, set))];
        }];
    }
    [switches addObject:addRow(SCText(@"添加按键", @"Add a Button"), @"addSwitch", ^(UIView *source) {
        [weakSelf push:controlPage(editor, SCText(@"按住哪个键", @"While Which Button Is Held"), ^BOOL(int in) { return in == set; }, ^BOOL(SCInput input) {
            return [settings addTarget:(SCTarget)(SCTargetHoldLayer + layer) to:input type:SCPressRegular inSet:set];
        })];
    })];
    [sections addObject:[SCFormSection header:SCText(@"打开它的按键", @"Buttons That Turn It On")
                                       footer:SCText(@"按住时用动作层，松开就关闭；这个键本来的作用不变。想按一下打开、再按一下关闭，就在按键的指令里选“打开”和“关闭”。",
                                                     @"The layer is on while the button is held. What the button does already stays. To turn a layer on with one press and off with another, choose that in the commands of a button.")
                                         rows:switches]];

    NSMutableArray<SCRow *> *changed = [NSMutableArray array];
    for (int source = 0; source < SCSourceCount; source++) {
        NSString *changes = SCChangesText([settings changesOfSource:(SCSource)source]);
        if (!changes) continue;
        NSString *title = SCSourceTitle((SCSource)source);
        SCRow *row = [SCRow title:title value:changes opens:^{ return [[SCSourcesPage alloc] initWithEditor:editor title:title sources:@[@(source)]]; } from:self];
        row.changed = YES;
        row.identifier = @(SCSourceKey((SCSource)source));
        [changed addObject:row];
    }
    [sections addObject:[SCFormSection header:SCText(@"它改了什么", @"What It Changes")
                                       footer:changed.count ? nil : SCText(@"还没有改动。选上面的“编辑这个动作层”，在第一页里改。", @"Nothing yet. Choose “Edit This Layer” above, and change things from the first page.")
                                         rows:changed]];
    [sections addObject:[SCFormSection header:SCText(@"用它的时候", @"While It Is On") footer:nil rows:SCInputRows(self, SCInputAlways)]];

    NSMutableArray<SCRow *> *last = [NSMutableArray array];
    if (profile->sets[set]->layerCount < SC_MAX_LAYERS) {
        SCRow *copy = [SCRow button:SCText(@"复制这个动作层", @"Copy This Layer") action:^(UIView *source) {
            int added = [settings addLayerTo:set like:layer name:nil];
            if (added < 0 || !weakSelf) return;
            [editor changed];
            goOnTo(weakSelf, [[SCLayerPage alloc] initWithEditor:editor place:(SCPlace){ set, added }]);
        }];
        copy.identifier = @"copy";
        [last addObject:copy];
    }
    SCRow *remove = [SCRow button:SCText(@"删除这个动作层", @"Delete This Layer") action:^(UIView *source) {
        [weakSelf confirm:[NSString stringWithFormat:SCText(@"删除“%@”？", @"Delete “%@”?"), weakSelf.title]
                  message:SCText(@"打开它的按键不再起作用。", @"The buttons that turn it on no longer do.")
                   action:SCText(@"删除", @"Delete") destructive:YES then:^{
            [editor remove:place];
            [weakSelf.navigationController popViewControllerAnimated:YES];
        }];
    }];
    remove.destructive = YES;
    remove.identifier = @"delete";
    [last addObject:remove];
    [sections addObject:[SCFormSection header:nil footer:nil rows:last]];
    return sections;
}

@end

#pragma mark - Picking a control

@implementation SCControlsPage {
    BOOL _several;
    int _mask;
    SCInput _selected;
    BOOL (^_allowed)(SCInput);
    void (^_chosen)(SCControlsPage *, SCInput);
    void (^_changed)(int);
}

- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title selected:(SCInput)selected
                       allowed:(BOOL (^)(SCInput))allowed chosen:(void (^)(SCControlsPage *, SCInput))chosen {
    if ((self = [super initWithEditor:editor title:title])) {
        _selected = selected;
        _allowed = [allowed copy];
        _chosen = [chosen copy];
    }
    return self;
}

- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title mask:(int)mask changed:(void (^)(int))changed {
    if ((self = [super initWithEditor:editor title:title])) {
        _several = YES;
        _mask = mask;
        _changed = [changed copy];
    }
    return self;
}

- (void)setMask:(int)mask {
    _mask = mask;
    _changed(mask);
    [self reload];
}

- (SCFormSection *)header:(NSString *)header inputs:(NSArray<NSNumber *> *)inputs {
    __weak SCControlsPage *weakSelf = self;
    NSMutableArray<SCRow *> *rows = [NSMutableArray array];
    for (NSNumber *number in inputs) {
        SCInput input = (SCInput)number.intValue;
        if (_allowed && !_allowed(input)) continue;
        SCRow *row = [SCRow title:SCControlTitle(input) value:nil action:^(UIView *source) {
            SCControlsPage *page = weakSelf;
            if (!page) return;
            if (page->_several) [page setMask:page->_mask ^ SCHoldMask(input)];
            else page->_chosen(page, input);
        }];
        row.checked = _several ? (_mask & SCHoldMask(input)) != 0 : input == _selected;
        row.identifier = [@"control." stringByAppendingString:@(SCInputKey(input))];
        [rows addObject:row];
    }
    return [SCFormSection header:header footer:nil rows:rows];
}

- (NSArray<SCFormSection *> *)buildSections {
    NSMutableArray<SCFormSection *> *sections = [NSMutableArray array];
    if (_several) {
        __weak SCControlsPage *weakSelf = self;
        SCRow *none = [SCRow title:SCText(@"不用按键，始终起作用", @"No Button, Always On") value:nil action:^(UIView *source) { [weakSelf setMask:0]; }];
        none.checked = !_mask;
        none.identifier = @"control.none";
        [sections addObject:[SCFormSection header:nil footer:SCText(@"下面的可以选好几个。", @"Below you can choose several.") rows:@[none]]];
    }
    [sections addObjectsFromArray:@[
        [self header:SCText(@"背键", @"Back Buttons") inputs:@[@(SCInputL4), @(SCInputR4), @(SCInputL5), @(SCInputR5)]],
        [self header:SCText(@"握把", @"Grips") inputs:@[@(SCInputLGrip), @(SCInputRGrip)]],
        [self header:SCText(@"肩键和扳机", @"Bumpers and Triggers")
              inputs:@[@(SCInputLB), @(SCInputRB), @(SCInputLTSoft), @(SCInputRTSoft), @(SCInputLTFull), @(SCInputRTFull)]],
        [self header:SCText(@"触控板", @"Trackpads") inputs:@[@(SCInputLPadTouch), @(SCInputRPadTouch), @(SCInputLPadClick), @(SCInputRPadClick)]],
        [self header:SCText(@"摇杆", @"Sticks") inputs:@[@(SCInputLStickTouch), @(SCInputRStickTouch), @(SCInputLStickClick), @(SCInputRStickClick)]],
        [self header:SCText(@"主按键", @"Face Buttons") inputs:@[@(SCInputA), @(SCInputB), @(SCInputX), @(SCInputY)]],
        [self header:SCText(@"菜单键", @"Menu Buttons") inputs:@[@(SCInputView), @(SCInputMenu), @(SCInputSteam), @(SCInputQAM)]],
    ]];
    [sections filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SCFormSection *section, NSDictionary *bindings) { return section.rows.count > 0; }]];
    return sections;
}

@end

#pragma mark - Picking a set or a layer

@implementation SCSwitchesPage {
    BOOL (^_isChosen)(SCTarget);
    void (^_picked)(SCSwitchesPage *, SCTarget);
}

- (instancetype)initWithEditor:(SCEditor *)editor chosen:(BOOL (^)(SCTarget))chosen picked:(void (^)(SCSwitchesPage *, SCTarget))picked {
    if ((self = [super initWithEditor:editor title:SCText(@"动作集和动作层", @"Action Sets and Layers")])) {
        _isChosen = [chosen copy];
        _picked = [picked copy];
    }
    return self;
}

- (SCRow *)rowOf:(SCTarget)target title:(NSString *)title symbol:(NSString *)symbol {
    __weak SCSwitchesPage *weakSelf = self;
    SCRow *row = [SCRow title:title value:nil action:^(UIView *source) {
        SCSwitchesPage *page = weakSelf;
        if (page) page->_picked(page, target);
    }];
    row.symbol = symbol;
    row.checked = _isChosen(target);
    row.identifier = [@"target." stringByAppendingString:@(SCTargetName(target))];
    return row;
}

- (NSArray<SCFormSection *> *)buildSections {
    SCTweakSettings *settings = self.editor.settings;
    const SCProfile *profile = settings.profile;
    int set = settings.set, layers = profile->sets[set]->layerCount;
    NSMutableArray<SCFormSection *> *sections = [NSMutableArray array];
    NSMutableArray<SCRow *> *sets = [NSMutableArray array];
    for (int other = 0; other < profile->setCount; other++) {
        if (other != set) [sets addObject:[self rowOf:(SCTarget)(SCTargetSet + other) title:SCSetTitle(profile, other) symbol:SCSetSymbol]];
    }
    if (sets.count) {
        [sections addObject:[SCFormSection header:SCText(@"换到动作集", @"Change to an Action Set")
                                           footer:SCText(@"一直用它，直到换到别的动作集。所以那边也要有一个键换回来。", @"It stays in use until you change again. So there has to be a button in it that leads back.") rows:sets]];
    }
    const struct { SCTarget first; NSString *header, *footer; } ways[] = {
        { SCTargetHoldLayer, SCText(@"按住时用动作层", @"Layer While Held"), SCText(@"按住时起作用，松开就关闭。", @"On for as long as the button is held.") },
        { SCTargetAddLayer, SCText(@"打开动作层", @"Turn a Layer On"), SCText(@"一直开着，直到关闭它或换动作集。", @"It stays on until it is turned off or the action set changes.") },
        { SCTargetRemoveLayer, SCText(@"关闭动作层", @"Turn a Layer Off"), nil },
    };
    for (int way = 0; layers && way < 3; way++) {
        NSMutableArray<SCRow *> *rows = [NSMutableArray array];
        for (int layer = 0; layer < layers; layer++) {
            [rows addObject:[self rowOf:(SCTarget)(ways[way].first + layer) title:SCLayerTitle(profile, set, layer) symbol:SCLayerSymbol]];
        }
        [sections addObject:[SCFormSection header:ways[way].header footer:ways[way].footer rows:rows]];
    }
    if (!sections.count) {
        [sections addObject:[SCFormSection header:SCText(@"还没有可以切换的", @"There Is Nothing to Change To Yet")
                                           footer:SCText(@"先在第一页的“动作集”里添加动作集或动作层。", @"Add an action set or a layer under “Action Sets” on the first page.") rows:@[]]];
    }
    return sections;
}

@end
