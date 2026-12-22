// SCTweakSettings — see SCTweakSettings.h.

#import "SCTweakSettings.h"

#import "SCLanguage.h"
#include "SCOptions.h"

#pragma mark - Options

@interface SCOption ()
@property (nonatomic, readwrite) NSString *key, *title, *defaultValue, *unit;
@property (nonatomic, readwrite, nullable) NSString *detail;
@property (nonatomic, readwrite) SCOptionKind kind;
@property (nonatomic, readwrite) NSArray<NSString *> *choices, *choiceTitles;
@property (nonatomic, readwrite) double lowest, highest, minimum, maximum, step;
@property (nonatomic, readwrite) BOOL needsRestart;
@end

@implementation SCOption
- (NSString *)titleForValue:(NSString *)value {
    switch (self.kind) {
        case SCOptionChoice: {
            NSUInteger index = [self.choices indexOfObject:value];
            return index == NSNotFound ? value : self.choiceTitles[index];
        }
        case SCOptionSwitch: return value.boolValue ? SCText(@"开", @"On") : SCText(@"关", @"Off");
        case SCOptionNumber: return [value stringByAppendingString:self.unit];
    }
    return value;
}
@end

@interface SCOptionSection ()
@property (nonatomic, readwrite) NSString *title;
@property (nonatomic, readwrite, nullable) NSString *footer;
@property (nonatomic, readwrite) NSArray<SCOption *> *options;
@end

@implementation SCOptionSection
@end

static SCOption *option(SCOptionKind kind, NSString *key, NSString *title, NSString *detail, NSString *defaultValue) {
    SCOption *o = [SCOption new];
    o.kind = kind; o.key = key; o.title = title; o.detail = detail; o.defaultValue = defaultValue;
    o.choices = @[]; o.choiceTitles = @[]; o.unit = @"";
    return o;
}

// `pairs`: a value and its title, by turns.
static SCOption *choice(NSString *key, NSString *title, NSString *detail, NSString *defaultValue, NSArray<NSString *> *pairs) {
    SCOption *o = option(SCOptionChoice, key, title, detail, defaultValue);
    NSMutableArray *values = [NSMutableArray array], *titles = [NSMutableArray array];
    for (NSUInteger i = 0; i + 1 < pairs.count; i += 2) { [values addObject:pairs[i]]; [titles addObject:pairs[i + 1]]; }
    o.choices = values; o.choiceTitles = titles;
    return o;
}

static SCOption *number(NSString *key, NSString *title, NSString *detail, NSString *defaultValue, double lowest, double highest,
                        double minimum, double maximum, double step, NSString *unit) {
    SCOption *o = option(SCOptionNumber, key, title, detail, defaultValue);
    o.lowest = lowest; o.highest = highest;
    o.minimum = minimum; o.maximum = maximum; o.step = step; o.unit = unit;
    return o;
}

static SCOption *onOff(NSString *key, NSString *title, NSString *detail, BOOL defaultValue) {
    return option(SCOptionSwitch, key, title, detail, defaultValue ? @"1" : @"0");
}

static SCOption *atStart(SCOption *o) { o.needsRestart = YES; return o; }

static SCOptionSection *section(NSString *title, NSString *footer, NSArray<SCOption *> *options) {
    SCOptionSection *s = [SCOptionSection new];
    s.title = title; s.footer = footer; s.options = options;
    return s;
}

static NSArray<SCOptionSection *> *makeOptionSections(void) {
    NSString *off = SCText(@"关闭", @"Off"), *always = SCText(@"始终", @"Always");
    return @[
        section(SCText(@"手柄", @"Controller"),
                SCText(@"很多游戏只认 Xbox 手柄和 DualSense，图标不对时可以换一个试试。",
                       @"Many games only know the Xbox controller and the DualSense. If a game shows the wrong button icons, try another one."), @[
            atStart(choice(@"identity", SCText(@"游戏里显示为", @"Shown to Games As"),
                           SCText(@"决定游戏看到的手柄名称和按键图标", @"The controller name and button icons a game shows"), @"xbox",
                           @[@"xbox", SCText(@"Xbox 手柄", @"Xbox Controller"), @"dualsense", @"DualSense", @"steam", @"Steam Controller",
                             @"mfi", SCText(@"通用 MFi 手柄", @"Generic MFi Controller")])),
            atStart(onOff(@"swapMenuView", SCText(@"交换 Menu 和 View", @"Swap Menu and View"), nil, NO)),
            number(@"stickDeadZone", SCText(@"摇杆统一死区", @"Dead Zone of the Sticks"),
                   SCText(@"没有自己选死区的摇杆都用它", @"For each stick that has no dead zone of its own"), @"0.08", SC_STICK_DEAD_ZONE_LIMITS, 0.0, 0.3, 0.01, @""),
            choice(@"overlay", SCText(@"游戏里的悬浮菜单", @"Floating Menu in Games"),
                   SCText(@"在游戏里直接改映射，也能看手柄电量", @"Changes the mapping inside a game, and shows the battery"), @"button",
                   @[@"button", SCText(@"悬浮按钮和“…”键", @"Floating Button and “…”"), @"qam", SCText(@"只用“…”键", @"Only the “…” Button"), @"off", off]),
            onOff(@"setNotice", SCText(@"切换动作集时提示", @"Announce Action Set Changes"),
                  SCText(@"在屏幕上方显示换到了哪个动作集", @"Shows at the top of the screen which action set it is now"), YES),
        ]),
        section(SCText(@"震动", @"Rumble and Haptics"),
                SCText(@"关掉键盘模式后，手柄不再自己给触控板震感，由插件来模拟按下和滑动的手感。",
                       @"With its keyboard mode off, the controller no longer gives the trackpads a feel of its own. The tweak does it instead, for clicks and slides."), @[
            onOff(@"rumble", SCText(@"游戏震动", @"Game Rumble"), SCText(@"游戏发出的震动转到手柄的两个马达", @"Rumble from the game goes to the controller's two motors"), YES),
            number(@"rumbleStrength", SCText(@"游戏震动强度", @"Game Rumble Strength"), nil, @"1", SC_RUMBLE_STRENGTH_LIMITS, 0.0, 2.0, 0.1, @""),
            onOff(@"padHaptics", SCText(@"触控板震感", @"Trackpad Haptics"),
                  SCText(@"按下、滑动和指令的震感总开关", @"The main switch for the haptics of clicks, slides and commands"), YES),
            number(@"padHapticStrength", SCText(@"触控板震感强度", @"Trackpad Haptics Strength"), nil, @"1", SC_PAD_HAPTIC_STRENGTH_LIMITS, 0.1, 3.0, 0.1, @""),
            number(@"padTickDistance", SCText(@"滑动震感的间距", @"Distance Between Slide Ticks"),
                   SCText(@"占触控板半宽的比例，越小越密", @"As a fraction of half the trackpad's width. Smaller is denser"), @"0.1", SC_PAD_TICK_DISTANCE_LIMITS, 0.02, 0.5, 0.01, @""),
        ]),
        section(SCText(@"体感", @"Motion"), nil, @[
            atStart(choice(@"cm", SCText(@"替换 iPad 自身的陀螺仪", @"Replace the iPad's Own Gyro"),
                           SCText(@"给只读取 iPad 陀螺仪的游戏用", @"For games that only read the gyro of the iPad"), @"whenConnected",
                           @[@"whenConnected", SCText(@"手柄陀螺仪工作时", @"While the Controller's Works"), @"always", always, @"off", SCText(@"不替换", @"Never")])),
        ]),
        section(SCText(@"语言", @"Language"), nil, @[
            // Whoever cannot read the one finds the way by the other.
            choice(@"language", SCText(@"语言 Language", @"Language 语言"), nil, @"auto",
                   @[@"auto", SCText(@"跟随系统", @"Same as the System"), @"zh", @"中文", @"en", @"English"]),
        ]),
    ];
}

#pragma mark - Templates

@interface SCLayoutTemplate ()
@property (nonatomic, readwrite) NSString *title, *detail, *text;
@end

@implementation SCLayoutTemplate
@end

static SCLayoutTemplate *template(NSString *title, NSString *detail, NSString *text) {
    SCLayoutTemplate *t = [SCLayoutTemplate new];
    t.title = title; t.detail = detail; t.text = text;
    return t;
}

static NSArray<SCLayoutTemplate *> *makeTemplates(void) {
    return @[
        template(SCText(@"默认", @"Default"),
                 SCText(@"和 Steam 一样：右触控板滑动转视角，按下是 R3；左触控板是十字键",
                        @"As on Steam: sliding on the right trackpad turns the view and clicking it is R3. The left trackpad is a d-pad"), @""),
        template(SCText(@"浮动右摇杆", @"Floating Right Stick"),
                 SCText(@"右触控板是摇杆，手指落在哪里，哪里就是中心；和 0.1.0 版相同",
                        @"The right trackpad is a stick whose center is wherever the thumb lands, as in version 0.1.0"),
                 @"rightPad = floating\nmapRPadClick = none\n"),
        template(SCText(@"背键当 ABXY", @"Back Buttons as ABXY"),
                 SCText(@"上排 L4 是 X、R4 是 Y，下排 L5 是 A、R5 是 B；其余同默认",
                        @"In the upper row L4 is X and R4 is Y, in the lower row L5 is A and R5 is B. Everything else as in Default"),
                 @"mapL4 = x\nmapR4 = y\nmapL5 = a\nmapR5 = b\n"),
        template(SCText(@"触控板当双摇杆", @"Trackpads as Two Sticks"),
                 SCText(@"左触控板是左摇杆，右触控板是右摇杆，都以手指落下处为中心",
                        @"The left trackpad is the left stick and the right one the right stick, each with its center where the thumb lands"),
                 @"leftPad = floating\nrightPad = floating\n"),
    ];
}

#pragma mark - The settings

void SCNameTake(char name[SC_NAME_BYTES], NSString *text) {
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    memset(name, 0, SC_NAME_BYTES);
    [text getBytes:name maxLength:SC_NAME_BYTES - 1 usedLength:NULL encoding:NSUTF8StringEncoding options:0 range:NSMakeRange(0, text.length) remainingRange:NULL];
}

// `below` with the behaviors of `layout`, and nothing else of it.
static void getUsual(const SCLayout *layout, const SCLayout *below, SCLayout *usual) {
    *usual = *below;
    for (int source = 0; source < SCSourceCount; source++) {
        if (layout->behavior[source] != below->behavior[source]) SCLayoutStartBehavior(usual, (SCSource)source, (SCBehavior)layout->behavior[source]);
    }
}

static BOOL sameCommands(const SCLayout *a, const SCLayout *b, SCInput input) {
    SCCommandList ofA, ofB;
    SCLayoutGetCommands(a, input, &ofA);
    SCLayoutGetCommands(b, input, &ofB);
    return SCCommandListEqual(&ofA, &ofB);
}

@implementation SCTweakSettings {
    SCProfile *_profile;
    SCLayout _layout;           // what is being edited; -takeOver puts it where it belongs
    SCLayout _usual;
    NSMutableDictionary<NSString *, NSString *> *_options;     // those that differ from their default
}

// Made once for each language.
+ (NSArray<SCOptionSection *> *)optionSections {
    static NSArray<SCOptionSection *> *made[SCLanguageCount];
    SCLanguage language = SCLanguageNow();
    if (!made[language]) made[language] = makeOptionSections();
    return made[language];
}

+ (SCOption *)optionForKey:(NSString *)key {
    for (SCOptionSection *s in [self optionSections]) {
        for (SCOption *o in s.options) if ([o.key caseInsensitiveCompare:key] == NSOrderedSame) return o;
    }
    return nil;
}

+ (NSArray<SCLayoutTemplate *> *)templates {
    static NSArray<SCLayoutTemplate *> *made[SCLanguageCount];
    SCLanguage language = SCLanguageNow();
    if (!made[language]) made[language] = makeTemplates();
    return made[language];
}

- (instancetype)init {
    if ((self = [super init])) {
        if (!(_profile = SCProfileCreate())) return nil;
        _options = [NSMutableDictionary dictionary];
        _layer = -1;
        [self lookUp];
    }
    return self;
}

- (void)dealloc { SCProfileFree(_profile); }

- (id)copyWithZone:(NSZone *)zone {
    [self takeOver];
    SCTweakSettings *copy = [[SCTweakSettings allocWithZone:zone] init];
    SCProfile *profile = SCProfileCopy(_profile);
    if (!copy || !profile) return nil;
    SCProfileFree(copy->_profile);
    copy->_profile = profile;
    copy->_set = _set;
    copy->_layer = _layer;
    [copy lookUp];
    [copy->_options setDictionary:_options];
    return copy;
}

- (void)resetToDefaults {
    SCProfileSetDefaults(_profile);
    [self lookUp];
    [_options removeAllObjects];
    _startsOver = YES;
}

- (BOOL)useProfile:(const SCProfile *)profile {
    SCProfile *copy = SCProfileCopy(profile);
    if (!copy) return NO;
    SCProfileFree(_profile);
    _profile = copy;
    _set = 0;
    _layer = -1;
    [self lookUp];
    _startsOver = YES;
    return YES;
}

- (BOOL)isEqualToSettings:(SCTweakSettings *)other { return SCProfileEqual(self.profile, other.profile) && [_options isEqualToDictionary:other->_options]; }

#pragma mark What is being edited

// The layout being edited is a copy. This puts it back; whoever reads the profile does it first.
- (void)takeOver {
    SCActionSet *set = _profile->sets[_set];
    if (_layer < 0) set->layout = _layout;
    else SCLayerTake(set->layers[_layer], &set->layout, &_layout);
}

// ... and this takes it out again after the profile was changed.
- (void)lookUp {
    if (_set >= _profile->setCount) { _set = 0; _layer = -1; }
    if (_layer >= _profile->sets[_set]->layerCount) _layer = -1;
    _layout = _profile->sets[_set]->layout;
    if (_layer >= 0) SCLayerPutOn(_profile->sets[_set]->layers[_layer], &_layout);
}

- (const SCProfile *)profile {
    [self takeOver];
    return _profile;
}

- (SCLayout *)layout { return &_layout; }

- (BOOL)editSet:(int)set layer:(int)layer {
    if (set < 0 || set >= _profile->setCount || layer < -1 || layer >= _profile->sets[set]->layerCount) return NO;
    [self takeOver];
    _set = set;
    _layer = layer;
    [self lookUp];
    return YES;
}

- (const SCLayout *)usual {
    SCLayout below;
    if (_layer < 0) SCLayoutSetDefaults(&below);
    else below = _profile->sets[_set]->layout;
    getUsual(&_layout, &below, &_usual);
    return &_usual;
}

- (BOOL)hasOwnBehavior:(SCSource)source {
    return _layout.behavior[source] != (_layer < 0 ? SCSourceDefaultBehavior(source) : (SCBehavior)_profile->sets[_set]->layout.behavior[source]);
}

- (BOOL)hasOwnValue:(SCSettingID)setting of:(SCSource)source { return _layout.values[source][setting] != self.usual->values[source][setting]; }
- (BOOL)hasOwnCommands:(SCInput)input { return !sameCommands(&_layout, self.usual, input); }

- (void)setBehavior:(SCBehavior)behavior of:(SCSource)source {
    if (behavior == _layout.behavior[source]) return;
    if (_layer < 0) { SCLayoutSetBehavior(&_layout, source, behavior); return; }
    SCLayoutStartBehavior(&_layout, source, behavior);
    const SCLayout *below = &_profile->sets[_set]->layout;
    if (behavior != below->behavior[source]) return;
    for (int input = 0; input < SCInputCount; input++) {
        if (SCInputSource((SCInput)input) != source) continue;
        SCCommandList list;
        SCLayoutGetCommands(below, (SCInput)input, &list);
        SCLayoutSetCommands(&_layout, (SCInput)input, &list);
    }
}

- (void)resetBehaviorOf:(SCSource)source {
    [self setBehavior:_layer < 0 ? SCSourceDefaultBehavior(source) : (SCBehavior)_profile->sets[_set]->layout.behavior[source] of:source];
}

- (void)resetCommands:(SCInput)input {
    SCCommandList list;
    SCLayoutGetCommands(self.usual, input, &list);
    SCLayoutSetCommands(&_layout, input, &list);
}

- (void)swapSidesOf:(SCSource)source {
    if (_layer >= 0) { SCLayoutSwapSides(&_layout, source); return; }
    [self takeOver];
    SCProfileSwapSides(_profile, _set, source);
    [self lookUp];
}

- (NSInteger)changesOfSource:(SCSource)source {
    SCBehavior behavior = (SCBehavior)_layout.behavior[source];
    const SCLayout *usual = self.usual;
    NSInteger changes = [self hasOwnBehavior:source];
    for (int setting = 0; setting < SCSettingCount; setting++) {
        changes += SCSettingApplies(&_layout, source, (SCSettingID)setting) && _layout.values[source][setting] != usual->values[source][setting];
    }
    for (int input = 0; input < SCInputCount; input++) {
        if (input == SCInputAlways || SCInputSource((SCInput)input) != source || !SCInputExists((SCInput)input, behavior)) continue;
        changes += !sameCommands(&_layout, usual, (SCInput)input);
    }
    return changes;
}

#pragma mark Templates

// The gyro of a layout, which no template is about.
static void copyGyro(const SCLayout *from, SCLayout *to) {
    to->behavior[SCSourceGyro] = from->behavior[SCSourceGyro];
    memcpy(to->values[SCSourceGyro], from->values[SCSourceGyro], sizeof(to->values[SCSourceGyro]));
    for (int input = 0; input < SCInputCount; input++) {
        if (SCInputSource((SCInput)input) != SCSourceGyro) continue;
        to->custom[input] = from->custom[input];
        to->commands[input] = from->commands[input];
    }
}

- (void)useTemplate:(SCLayoutTemplate *)template {
    [self editSet:_set layer:-1];
    SCTweakSettings *made = [SCTweakSettings new];
    [made applyConfigurationText:template.text problems:nil];
    copyGyro(&_layout, &made->_layout);
    _layout = made->_layout;
}

- (SCLayoutTemplate *)currentTemplate {
    if (_layer >= 0) return nil;
    for (SCLayoutTemplate *template in [SCTweakSettings templates]) {
        SCTweakSettings *made = [SCTweakSettings new];
        [made applyConfigurationText:template.text problems:nil];
        copyGyro(&_layout, &made->_layout);
        if (SCLayoutEqual(&_layout, &made->_layout)) return template;
    }
    return nil;
}

#pragma mark Action sets and layers

- (BOOL)hasSets { return _profile->setCount > 1; }

- (int)addSetLike:(int)like name:(NSString *)name {
    [self takeOver];
    int set = SCProfileAddSet(_profile, like);
    if (set >= 0) SCNameTake(_profile->sets[set]->name, name);
    return set;
}

- (int)addLayerTo:(int)set like:(int)like name:(NSString *)name {
    if (set < 0 || set >= _profile->setCount) return -1;
    [self takeOver];
    int layer = SCProfileAddLayer(_profile, set, like);
    if (layer >= 0) SCNameTake(_profile->sets[set]->layers[layer]->name, name);
    return layer;
}

- (void)removeSet:(int)set {
    if (_profile->setCount < 2 || set < 0 || set >= _profile->setCount) return;
    [self takeOver];
    SCProfileRemoveSet(_profile, set);
    if (_set == set) _layer = -1;
    if (_set > set || _set == _profile->setCount) _set--;
    [self lookUp];
}

- (void)removeLayer:(int)layer ofSet:(int)set {
    if (set < 0 || set >= _profile->setCount || layer < 0 || layer >= _profile->sets[set]->layerCount) return;
    [self takeOver];
    SCProfileRemoveLayer(_profile, set, layer);
    if (_set == set && _layer == layer) _layer = -1;
    else if (_set == set && _layer > layer) _layer--;
    [self lookUp];
}

- (void)setName:(NSString *)name ofSet:(int)set layer:(int)layer {
    if (set < 0 || set >= _profile->setCount || layer < -1 || layer >= _profile->sets[set]->layerCount) return;
    SCNameTake(layer < 0 ? _profile->sets[set]->name : _profile->sets[set]->layers[layer]->name, name);
}

- (NSInteger)changesOfLayer:(int)layer inSet:(int)set {
    const SCLayer *l = self.profile->sets[set]->layers[layer];
    NSInteger changes = 0;
    for (int source = 0; source < SCSourceCount; source++) {
        changes += l->ownBehavior[source];
        for (int setting = 0; setting < SCSettingCount; setting++) changes += l->ownValue[source][setting];
    }
    for (int input = 0; input < SCInputCount; input++) changes += l->ownCommands[input];
    return changes;
}

- (SCSource)onlySourceOfLayer:(int)layer inSet:(int)set {
    const SCLayer *l = self.profile->sets[set]->layers[layer];
    SCSource only = SCSourceCount;
    for (int source = 0; source < SCSourceCount; source++) {
        BOOL changes = l->ownBehavior[source];
        for (int setting = 0; setting < SCSettingCount; setting++) changes = changes || l->ownValue[source][setting];
        for (int input = 0; input < SCInputCount; input++) changes = changes || (l->ownCommands[input] && SCInputSource((SCInput)input) == (SCSource)source);
        if (!changes) continue;
        if (only != SCSourceCount || source == SCSourceButtons) return SCSourceCount;
        only = (SCSource)source;
    }
    return only;
}

static BOOL exists(const SCLayout *layout, SCInput input) { return SCInputExists(input, (SCBehavior)layout->behavior[SCInputSource(input)]); }

static BOOL presses(const SCCommand *command, SCTarget target) {
    for (int i = 0; i < command->targetCount; i++) if (command->targets[i] == target) return YES;
    return NO;
}

- (void)eachCommandInSet:(int)set pressing:(SCTarget)target do:(void (NS_NOESCAPE ^)(SCInput, int, const SCCommand *))visit {
    const SCLayout *layout = &self.profile->sets[set]->layout;
    for (int input = 0; input < SCInputCount; input++) {
        if (!exists(layout, (SCInput)input)) continue;
        SCCommandList list;
        SCLayoutGetCommands(layout, (SCInput)input, &list);
        for (int i = 0; i < list.count; i++) if (presses(&list.commands[i], target)) visit((SCInput)input, i, &list.commands[i]);
    }
}

// What the input does already when a command is added.
static void getOccupied(const SCLayout *layout, SCInput input, SCCommandList *list) {
    SCLayoutGetCommands(layout, input, list);
    if (layout->custom[input] || list->count != 1 || list->commands[0].targetCount != 1) return;
    SCTarget target = (SCTarget)list->commands[0].targets[0];
    if (target >= SCTargetPaddleL4 && target <= SCTargetPaddleR5) list->count = 0;
}

- (BOOL)addTarget:(SCTarget)target to:(SCInput)input type:(SCPressType)type inSet:(int)set {
    if (set < 0 || set >= _profile->setCount) return NO;
    [self takeOver];
    SCLayout *layout = &_profile->sets[set]->layout;
    SCCommandList list;
    getOccupied(layout, input, &list);
    if (list.count == SC_MAX_COMMANDS) return NO;
    SCCommand command = SCCommandMake(input, type);
    command.targets[command.targetCount++] = (uint8_t)target;
    list.commands[list.count++] = command;
    SCLayoutSetCommands(layout, input, &list);
    [self lookUp];
    return YES;
}

- (BOOL)addSwitchToSet:(int)set with:(SCInput)input {
    if (set < 0 || set >= _profile->setCount) return NO;
    [self takeOver];
    // Where it is missing, and how it has to be pressed there; first only looked at.
    SCPressType types[SC_MAX_SETS];
    BOOL missing[SC_MAX_SETS] = { NO };
    for (int from = 0; from < _profile->setCount; from++) {
        const SCLayout *layout = &_profile->sets[from]->layout;
        if ((from == set && set == 0) || !exists(layout, input)) continue;
        SCCommandList list;
        getOccupied(layout, input, &list);
        missing[from] = YES;
        for (int i = 0; i < list.count; i++) if (presses(&list.commands[i], (SCTarget)(SCTargetSet + (from == set ? 0 : set)))) missing[from] = NO;
        if (missing[from] && list.count == SC_MAX_COMMANDS) return NO;
        types[from] = list.count ? SCPressLong : SCPressRegular;
    }
    for (int from = 0; from < _profile->setCount; from++) {
        if (missing[from]) [self addTarget:(SCTarget)(SCTargetSet + (from == set ? 0 : set)) to:input type:types[from] inSet:from];
    }
    return YES;
}

- (int)addModeShiftOf:(SCSource)source to:(SCBehavior)behavior heldBy:(SCInput)input {
    int layer = [self addLayerTo:_set like:-1 name:nil];
    if (layer < 0) return -1;
    if (![self addTarget:(SCTarget)(SCTargetHoldLayer + layer) to:input type:SCPressRegular inSet:_set]) {
        [self removeLayer:layer ofSet:_set];
        return -1;
    }
    int before = _layer;
    [self editSet:_set layer:layer];
    [self setBehavior:behavior of:source];
    [self editSet:_set layer:before];
    return layer;
}

#pragma mark Options

- (NSString *)valueOfOption:(NSString *)key {
    SCOption *o = [SCTweakSettings optionForKey:key];
    return _options[o.key ?: key] ?: o.defaultValue ?: @"";
}

// The canonical form of `value`, or nil when it is not allowed.
static NSString *normalized(SCOption *option, NSString *value) {
    NSString *text = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    switch (option.kind) {
        case SCOptionChoice:
            for (NSString *choice in option.choices) if ([choice caseInsensitiveCompare:text] == NSOrderedSame) return choice;
            return nil;
        case SCOptionSwitch: {
            NSString *lower = text.lowercaseString;
            if ([@[@"1", @"true", @"yes", @"on"] containsObject:lower]) return @"1";
            if ([@[@"0", @"false", @"no", @"off"] containsObject:lower]) return @"0";
            return nil;
        }
        case SCOptionNumber: {
            NSScanner *scanner = [NSScanner scannerWithString:text];
            double parsed = 0;
            if (![scanner scanDouble:&parsed] || !scanner.isAtEnd || !isfinite(parsed)) return nil;
            if (parsed < option.lowest || parsed > option.highest) return nil;
            return [NSString stringWithFormat:@"%.10g", round(parsed * 1e6) / 1e6];
        }
    }
    return nil;
}

- (BOOL)setOption:(NSString *)key value:(NSString *)value {
    SCOption *o = [SCTweakSettings optionForKey:key];
    if (!o) return NO;
    NSString *canonical = value ? normalized(o, value) : o.defaultValue;
    if (!canonical) return NO;
    if ([canonical isEqualToString:o.defaultValue]) [_options removeObjectForKey:o.key];
    else _options[o.key] = canonical;
    return YES;
}

#pragma mark Text

// The "..." button of version 0.1.0: today it is mapped like any other.
static NSString *const kOldQAMKey = @"qamButton";

static void addLine(void *context, const char *key, const char *value) {
    [(__bridge NSMutableString *)context appendFormat:@"%@ = %@\n", @(key), @(value) ?: @""];
}

- (NSString *)configurationText {
    NSMutableString *text = [NSMutableString stringWithString:@"# Made with the SCTweak editor. Only settings that differ from the defaults are listed.\n"];
    SCProfileWrite(self.profile, addLine, (__bridge void *)text);
    for (SCOptionSection *s in [SCTweakSettings optionSections]) {
        for (SCOption *o in s.options) if (_options[o.key]) [text appendFormat:@"%@ = %@\n", o.key, _options[o.key]];
    }
    return text;
}

- (NSString *)textOverBase:(SCTweakSettings *)base {
    NSMutableString *text = [NSMutableString string];
    if (!SCProfileEqual(self.profile, base.profile)) {
        [text appendString:@"layout = new\n"];
        SCProfileWrite(_profile, addLine, (__bridge void *)text);
    }
    for (SCOptionSection *s in [SCTweakSettings optionSections]) {
        for (SCOption *o in s.options) {
            NSString *value = [self valueOfOption:o.key];
            if (![value isEqualToString:[base valueOfOption:o.key]]) [text appendFormat:@"%@ = %@\n", o.key, value];
        }
    }
    return text.length ? text : nil;
}

static void addProblem(void *context, const char *key, const char *value, const char *problem) {
    [(__bridge NSMutableArray *)context addObject:[NSString stringWithFormat:@"%@ = %@", @(key), @(value) ?: @""]];
}

- (void)applyKeys:(NSArray<NSString *> *)keys values:(NSArray<NSString *> *)values problems:(NSMutableArray<NSString *> *)problems {
    NSMutableArray<NSString *> *layoutKeys = [NSMutableArray array], *layoutValues = [NSMutableArray array];
    for (NSUInteger i = 0; i < keys.count; i++) {
        NSString *key = keys[i], *value = values[i];
        if ([key caseInsensitiveCompare:kOldQAMKey] == NSOrderedSame) {
            NSDictionary *mapped = @{ @"home": @"steam", @"leftbumper": @"lb", @"rightbumper": @"rb", @"none": @"" };
            NSString *target = mapped[value.lowercaseString];
            if (!target) [problems addObject:[NSString stringWithFormat:@"%@ = %@", key, value]];
            if (target.length) { [layoutKeys addObject:@"mapQAM"]; [layoutValues addObject:target]; }
        } else if (SCProfileOwnsKey(key.UTF8String)) {
            [layoutKeys addObject:key];
            [layoutValues addObject:value];
        } else if (![self setOption:key value:value.length ? value : nil]) {
            // The default, as in the tweak, and not what a place below says.
            [self setOption:key value:nil];
            [problems addObject:[NSString stringWithFormat:@"%@ = %@", key, value]];
        }
    }
    if (!layoutKeys.count) return;
    const char **k = calloc(layoutKeys.count, sizeof(*k)), **v = calloc(layoutKeys.count, sizeof(*v));
    if (k && v) {
        for (NSUInteger i = 0; i < layoutKeys.count; i++) { k[i] = layoutKeys[i].UTF8String; v[i] = layoutValues[i].UTF8String; }
        [self takeOver];
        SCProfileApplyAll(_profile, k, v, (int)layoutKeys.count, problems ? addProblem : NULL, (__bridge void *)problems);
        [self lookUp];
    }
    free(k);
    free(v);
}

// The lines that say something, without their comments, and what each one sets. `key` is nil
// for a line that is no "key = value".
static void eachLine(NSString *text, void (^take)(NSString *line, NSString *key, NSString *value)) {
    NSString *unified = [[text stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"]
                         stringByReplacingOccurrencesOfString:@";" withString:@"\n"];
    NSCharacterSet *blanks = [NSCharacterSet whitespaceCharacterSet];
    for (NSString *raw in [unified componentsSeparatedByString:@"\n"]) {
        NSRange hash = [raw rangeOfString:@"#"];
        NSString *line = [(hash.location == NSNotFound ? raw : [raw substringToIndex:hash.location]) stringByTrimmingCharactersInSet:blanks];
        if (!line.length) continue;
        NSRange equals = [line rangeOfString:@"="];
        if (equals.location == NSNotFound || equals.location == 0) { take(line, nil, nil); continue; }
        take(line, [[line substringToIndex:equals.location] stringByTrimmingCharactersInSet:blanks],
             [[line substringFromIndex:equals.location + 1] stringByTrimmingCharactersInSet:blanks]);
    }
}

- (void)applyConfigurationText:(NSString *)text problems:(NSMutableArray<NSString *> *)problems {
    NSMutableArray<NSString *> *keys = [NSMutableArray array], *values = [NSMutableArray array];
    eachLine(text, ^(NSString *line, NSString *key, NSString *value) {
        if (!key) { [problems addObject:line]; return; }
        [keys addObject:key];
        [values addObject:value];
    });
    [self applyKeys:keys values:values problems:problems];
}

+ (NSArray<NSString *> *)foreignLinesOf:(NSString *)text {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    eachLine(text, ^(NSString *line, NSString *key, NSString *value) {
        if (!key || [self optionForKey:key] || SCProfileOwnsKey(key.UTF8String) || [key caseInsensitiveCompare:kOldQAMKey] == NSOrderedSame) return;
        [lines addObject:line];
    });
    return lines;
}

#pragma mark Kept between launches

static NSString *const kTextKey = @"SCTweakConfiguration";
static NSString *const kOldKey = @"SCTweakSettings";        // version 0.1.0: a dictionary of the changed settings

- (void)loadFromUserDefaults:(NSUserDefaults *)defaults {
    [self resetToDefaults];
    NSString *text = [defaults stringForKey:kTextKey];
    if (text) { [self applyConfigurationText:text problems:nil]; return; }
    NSDictionary *old = [defaults dictionaryForKey:kOldKey];
    NSMutableArray<NSString *> *keys = [NSMutableArray array], *values = [NSMutableArray array];
    for (NSString *key in old) {
        if (![old[key] isKindOfClass:[NSString class]]) continue;
        [keys addObject:key];
        [values addObject:old[key]];
    }
    // Whoever tuned the floating stick was using it: it was the right pad's default then.
    if (old[@"padSwipeRadius"] && !old[@"rightPad"]) { [keys addObject:@"rightPad"]; [values addObject:@"rightSwipe"]; }
    [self applyKeys:keys values:values problems:nil];
}

- (void)saveToUserDefaults:(NSUserDefaults *)defaults { [defaults setObject:self.configurationText forKey:kTextKey]; }

@end
