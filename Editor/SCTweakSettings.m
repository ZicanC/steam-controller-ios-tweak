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
        section(SCText(@"陀螺仪", @"Gyro"),
                SCText(@"陀螺仪总是作为独立的体感交给游戏。“推右摇杆”只给完全不支持陀螺仪的游戏用，自带陀螺仪瞄准的游戏请保持关闭。",
                       @"Games always get the gyro as motion of its own. Moving the right stick with it is only for games without any gyro support. Leave it off in games that have gyro aiming."), @[
            choice(@"gyroStick", SCText(@"陀螺仪推右摇杆", @"Gyro Moves the Right Stick"), nil, @"off",
                   @[@"off", off, @"always", always, @"hold", SCText(@"按住下面的键时", @"While the Gyro Button Is Held"),
                     @"release", SCText(@"松开下面的键时", @"While It Is Not Held")]),
            choice(@"gyroStickButton", SCText(@"控制键", @"Gyro Button"), nil, @"rpadTouch",
                   @[@"rpadTouch", SCText(@"触摸右触控板", @"Right Trackpad Touch"), @"lpadTouch", SCText(@"触摸左触控板", @"Left Trackpad Touch"),
                     @"rstickTouch", SCText(@"触摸右摇杆", @"Right Stick Touch"), @"lstickTouch", SCText(@"触摸左摇杆", @"Left Stick Touch"),
                     @"rgrip", SCText(@"握住右握把", @"Right Grip"), @"lgrip", SCText(@"握住左握把", @"Left Grip"),
                     @"rt", @"RT", @"lt", @"LT", @"rb", @"RB", @"lb", @"LB", @"r4", @"R4", @"r5", @"R5", @"l4", @"L4", @"l5", @"L5",
                     @"rpadClick", SCText(@"按下右触控板", @"Right Trackpad Click"), @"lpadClick", SCText(@"按下左触控板", @"Left Trackpad Click"),
                     @"r3", SCText(@"按下右摇杆", @"Right Stick Click"), @"l3", SCText(@"按下左摇杆", @"Left Stick Click"),
                     @"a", @"A", @"b", @"B", @"x", @"X", @"y", @"Y", @"qam", SCText(@"“…”键", @"“…” Button")]),
            number(@"gyroStickFullScale", SCText(@"推到底所需的转速", @"Turning Speed for Full Tilt"), SCText(@"越小越灵敏", @"Lower is more sensitive"),
                   @"200", SC_GYRO_FULL_SCALE_LIMITS, 50, 500, 10, SCText(@"°/秒", @"°/s")),
            onOff(@"gyroStickInvertX", SCText(@"左右反转", @"Invert Horizontal Axis"), nil, NO),
            onOff(@"gyroStickInvertY", SCText(@"上下反转", @"Invert Vertical Axis"), nil, NO),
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

@implementation SCTweakSettings {
    SCLayout _layout;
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
        SCLayoutSetDefaults(&_layout);
        _options = [NSMutableDictionary dictionary];
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    SCTweakSettings *copy = [[SCTweakSettings allocWithZone:zone] init];
    copy->_layout = _layout;
    [copy->_options setDictionary:_options];
    return copy;
}

- (SCLayout *)layout { return &_layout; }

- (void)resetToDefaults {
    SCLayoutSetDefaults(&_layout);
    [_options removeAllObjects];
}

- (BOOL)isEqualToSettings:(SCTweakSettings *)other {
    return SCLayoutEqual(&_layout, &other->_layout) && [_options isEqualToDictionary:other->_options];
}

- (void)useTemplate:(SCLayoutTemplate *)template {
    SCLayoutSetDefaults(&_layout);
    [self applyConfigurationText:template.text problems:nil];
}

- (SCLayoutTemplate *)currentTemplate {
    SCTweakSettings *other = [SCTweakSettings new];
    for (SCLayoutTemplate *template in [SCTweakSettings templates]) {
        [other useTemplate:template];
        if (SCLayoutEqual(&_layout, &other->_layout)) return template;
    }
    return nil;
}

- (NSInteger)changesOfSource:(SCSource)source {
    SCBehavior behavior = (SCBehavior)_layout.behavior[source];
    NSInteger changes = behavior != SCSourceDefaultBehavior(source);
    for (int setting = 0; setting < SCSettingCount; setting++) {
        changes += SCSettingApplies(&_layout, source, (SCSettingID)setting) &&
                   _layout.values[source][setting] != SCSettingDefault(source, (SCSettingID)setting);
    }
    for (int input = 0; input < SCInputCount; input++) {
        changes += SCInputSource((SCInput)input) == source && SCInputExists((SCInput)input, behavior) && _layout.custom[input];
    }
    return changes;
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
    SCLayoutWrite(&_layout, addLine, (__bridge void *)text);
    for (SCOptionSection *s in [SCTweakSettings optionSections]) {
        for (SCOption *o in s.options) if (_options[o.key]) [text appendFormat:@"%@ = %@\n", o.key, _options[o.key]];
    }
    return text;
}

- (NSString *)textOverBase:(SCTweakSettings *)base {
    NSMutableString *text = [NSMutableString string];
    if (!SCLayoutEqual(&_layout, &base->_layout)) {
        [text appendString:@"layout = full\n"];
        SCLayoutWrite(&_layout, addLine, (__bridge void *)text);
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
        } else if (SCLayoutOwnsKey(key.UTF8String)) {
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
        SCLayoutApplyAll(&_layout, k, v, (int)layoutKeys.count, problems ? addProblem : NULL, (__bridge void *)problems);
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
        if (!key || [self optionForKey:key] || SCLayoutOwnsKey(key.UTF8String) || [key caseInsensitiveCompare:kOldQAMKey] == NSOrderedSame) return;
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
