// SCTweakSettings — see SCTweakSettings.h.

#import "SCTweakSettings.h"

#import "../src/SCEmbeddedSettings.h"

#import <mach-o/loader.h>

#pragma mark - Settings

@interface SCSetting ()
@property (nonatomic, readwrite) NSString *key, *title, *defaultValue;
@property (nonatomic, readwrite, nullable) NSString *detail;
@property (nonatomic, readwrite) SCSettingKind kind;
@property (nonatomic, readwrite) NSArray<NSString *> *choices, *choiceTitles;
@property (nonatomic, readwrite) double minimum, maximum, step;
@end

@implementation SCSetting
- (NSString *)titleForValue:(NSString *)value {
    switch (self.kind) {
        case SCSettingChoice: {
            NSUInteger index = [self.choices indexOfObject:value];
            return index == NSNotFound ? value : self.choiceTitles[index];
        }
        case SCSettingSwitch: return value.boolValue ? @"开" : @"关";
        case SCSettingNumber: return value;
    }
    return value;
}
@end

@interface SCSettingSection ()
@property (nonatomic, readwrite) NSString *title;
@property (nonatomic, readwrite, nullable) NSString *footer;
@property (nonatomic, readwrite) NSArray<SCSetting *> *settings;
@end

@implementation SCSettingSection
@end

static SCSetting *choice(NSString *key, NSString *title, NSString *detail, NSString *defaultValue, NSArray<NSArray<NSString *> *> *pairs) {
    SCSetting *s = [SCSetting new];
    s.key = key; s.title = title; s.detail = detail; s.kind = SCSettingChoice; s.defaultValue = defaultValue;
    NSMutableArray *values = [NSMutableArray array], *titles = [NSMutableArray array];
    for (NSArray<NSString *> *pair in pairs) { [values addObject:pair[0]]; [titles addObject:pair[1]]; }
    s.choices = values; s.choiceTitles = titles;
    return s;
}

static SCSetting *number(NSString *key, NSString *title, NSString *detail, NSString *defaultValue, double minimum, double maximum, double step) {
    SCSetting *s = [SCSetting new];
    s.key = key; s.title = title; s.detail = detail; s.kind = SCSettingNumber; s.defaultValue = defaultValue;
    s.minimum = minimum; s.maximum = maximum; s.step = step;
    s.choices = @[]; s.choiceTitles = @[];
    return s;
}

static SCSetting *toggle(NSString *key, NSString *title, NSString *detail, BOOL defaultValue) {
    SCSetting *s = [SCSetting new];
    s.key = key; s.title = title; s.detail = detail; s.kind = SCSettingSwitch; s.defaultValue = defaultValue ? @"1" : @"0";
    s.choices = @[]; s.choiceTitles = @[];
    return s;
}

static SCSettingSection *section(NSString *title, NSString *footer, NSArray<SCSetting *> *settings) {
    SCSettingSection *s = [SCSettingSection new];
    s.title = title; s.footer = footer; s.settings = settings;
    return s;
}

// What an extra control can press; the tweak's own names (SCCore.m, remapTargets).
static NSArray<NSArray<NSString *> *> *buttonTargets(BOOL withPaddle) {
    NSMutableArray *pairs = [NSMutableArray array];
    if (withPaddle) [pairs addObject:@[@"paddle", @"拨片（Elite 手柄背键）"]];
    [pairs addObjectsFromArray:@[
        @[@"none", @"不按任何键"],
        @[@"a", @"A"], @[@"b", @"B"], @[@"x", @"X"], @[@"y", @"Y"],
        @[@"lb", @"LB"], @[@"rb", @"RB"], @[@"lt", @"LT（按到底）"], @[@"rt", @"RT（按到底）"],
        @[@"l3", @"L3（按下左摇杆）"], @[@"r3", @"R3（按下右摇杆）"],
        @[@"up", @"十字键 上"], @[@"down", @"十字键 下"], @[@"left", @"十字键 左"], @[@"right", @"十字键 右"],
        @[@"menu", @"Menu"], @[@"view", @"View"], @[@"steam", @"Steam（Home）"],
        @[@"lb+rb", @"LB + RB"], @[@"lt+rt", @"LT + RT"],
    ]];
    return pairs;
}

static NSArray<NSArray<NSString *> *> *padModes(void) {
    return @[ @[@"off", @"关闭"], @[@"dpad", @"十字键"],
              @[@"rightSwipe", @"右摇杆（浮动，滑动）"], @[@"leftSwipe", @"左摇杆（浮动，滑动）"],
              @[@"rightStick", @"右摇杆（按位置）"], @[@"leftStick", @"左摇杆（按位置）"] ];
}

@implementation SCTweakSettings {
    NSMutableDictionary<NSString *, NSString *> *_values;
}

+ (NSArray<SCSettingSection *> *)sections {
    static NSArray *sections;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sections = @[
            section(@"背键", @"大多数游戏不认识\"拨片\"，背键在游戏里会没反应；把它们映射到普通按键即可。", @[
                choice(@"mapL4", @"L4（左上背键）", nil, @"paddle", buttonTargets(YES)),
                choice(@"mapL5", @"L5（左下背键）", nil, @"paddle", buttonTargets(YES)),
                choice(@"mapR4", @"R4（右上背键）", nil, @"paddle", buttonTargets(YES)),
                choice(@"mapR5", @"R5（右下背键）", nil, @"paddle", buttonTargets(YES)),
            ]),
            section(@"触控板", @"浮动：拇指落下处就是摇杆中心，滑开就推动摇杆，抬起回中。半径越小越灵敏。", @[
                choice(@"leftPad", @"左触控板", nil, @"dpad", padModes()),
                choice(@"rightPad", @"右触控板", nil, @"rightSwipe", padModes()),
                number(@"padSwipeRadius", @"浮动摇杆半径", @"占触控板半宽的比例", @"0.35", 0.1, 1.0, 0.05),
                choice(@"mapLPadClick", @"按下左触控板", nil, @"none", buttonTargets(NO)),
                choice(@"mapRPadClick", @"按下右触控板", nil, @"none", buttonTargets(NO)),
            ]),
            section(@"手柄", @"\"游戏里显示为\"决定游戏看到的手柄名称和按键图标；很多游戏只认 Xbox 和 DualSense。", @[
                choice(@"identity", @"游戏里显示为", nil, @"xbox",
                       @[ @[@"xbox", @"Xbox 手柄"], @[@"dualsense", @"DualSense"], @[@"steam", @"Steam Controller"], @[@"mfi", @"通用 MFi 手柄"] ]),
                toggle(@"swapMenuView", @"交换 Menu 和 View", nil, NO),
                choice(@"qamButton", @"\"…\"键（快速访问）", nil, @"none",
                       @[ @[@"none", @"不按任何键"], @[@"home", @"Home"], @[@"leftBumper", @"LB"], @[@"rightBumper", @"RB"] ]),
                number(@"stickDeadZone", @"摇杆死区", nil, @"0.08", 0.0, 0.3, 0.01),
            ]),
            section(@"震动", @"游戏震动：游戏通过手柄震动接口发出的震动，转到手柄的两个马达。触控板震感：关掉键盘模式后手柄不再自己给触控板震感，由插件模拟按下的\"咔嗒\"和滑动时的\"嘀嗒\"。", @[
                toggle(@"rumble", @"游戏震动", nil, YES),
                number(@"rumbleStrength", @"游戏震动强度", nil, @"1", 0.0, 2.0, 0.1),
                toggle(@"padHaptics", @"触控板震感", nil, YES),
                number(@"padHapticStrength", @"触控板震感强度", nil, @"1", 0.1, 3.0, 0.1),
                number(@"padTickDistance", @"滑动时\"嘀嗒\"的间距", @"占触控板半宽的比例，越小越密", @"0.1", 0.02, 0.5, 0.01),
            ]),
            section(@"陀螺仪", @"陀螺仪总是作为体感交给游戏。\"陀螺仪推右摇杆\"只给完全不支持陀螺仪的游戏用；自带陀螺仪瞄准的游戏请保持关闭。", @[
                choice(@"gyroStick", @"陀螺仪推右摇杆", nil, @"off",
                       @[ @[@"off", @"关闭"], @[@"always", @"始终"], @[@"hold", @"按住下面的键时"], @[@"release", @"松开下面的键时"] ]),
                choice(@"gyroStickButton", @"控制键", nil, @"rpadTouch",
                       @[ @[@"rpadTouch", @"触摸右触控板"], @[@"lpadTouch", @"触摸左触控板"], @[@"rgrip", @"握住右握把"], @[@"lgrip", @"握住左握把"],
                          @[@"rt", @"RT"], @[@"lt", @"LT"], @[@"rb", @"RB"], @[@"lb", @"LB"],
                          @[@"r4", @"R4"], @[@"r5", @"R5"], @[@"l4", @"L4"], @[@"l5", @"L5"] ]),
                number(@"gyroStickFullScale", @"打满所需转速", @"度/秒，越小越灵敏", @"200", 50, 500, 10),
                toggle(@"gyroStickInvertX", @"左右反转", nil, NO),
                toggle(@"gyroStickInvertY", @"上下反转", nil, NO),
                choice(@"cm", @"替换 iPad 自身的陀螺仪", nil, @"whenConnected",
                       @[ @[@"whenConnected", @"手柄陀螺仪工作时"], @[@"always", @"始终"], @[@"off", @"不替换"] ]),
            ]),
        ];
    });
    return sections;
}

+ (SCSetting *)settingForKey:(NSString *)key {
    for (SCSettingSection *s in [self sections]) {
        for (SCSetting *setting in s.settings) {
            if ([setting.key caseInsensitiveCompare:key] == NSOrderedSame) return setting;
        }
    }
    return nil;
}

- (instancetype)init {
    if ((self = [super init])) _values = [NSMutableDictionary dictionary];
    return self;
}

- (NSString *)settingValueForKey:(NSString *)key {
    SCSetting *setting = [SCTweakSettings settingForKey:key];
    return _values[setting.key ?: key] ?: setting.defaultValue ?: @"";
}

static NSString *formatNumber(double value) { return [NSString stringWithFormat:@"%g", value]; }

// The canonical form of `value` for `setting`, or nil when it is not allowed.
static NSString *normalized(SCSetting *setting, NSString *value) {
    NSString *text = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    switch (setting.kind) {
        case SCSettingChoice:
            for (NSString *choice in setting.choices) {
                if ([choice caseInsensitiveCompare:text] == NSOrderedSame) return choice;
            }
            return nil;
        case SCSettingSwitch: {
            NSString *lower = text.lowercaseString;
            if ([@[@"1", @"true", @"yes", @"on"] containsObject:lower]) return @"1";
            if ([@[@"0", @"false", @"no", @"off"] containsObject:lower]) return @"0";
            return nil;
        }
        case SCSettingNumber: {
            NSScanner *scanner = [NSScanner scannerWithString:text];
            double parsed = 0;
            if (![scanner scanDouble:&parsed] || !scanner.isAtEnd || !isfinite(parsed)) return nil;
            if (parsed < setting.minimum - 1e-9 || parsed > setting.maximum + 1e-9) return nil;
            if (setting.step > 0) parsed = setting.minimum + round((parsed - setting.minimum) / setting.step) * setting.step;
            return formatNumber(round(parsed * 1e6) / 1e6);
        }
    }
    return nil;
}

- (BOOL)setSettingValue:(NSString *)value forKey:(NSString *)key {
    SCSetting *setting = [SCTweakSettings settingForKey:key];
    if (!setting) return NO;
    if (!value) { [_values removeObjectForKey:setting.key]; return YES; }
    NSString *canonical = normalized(setting, value);
    if (!canonical) return NO;
    if ([canonical isEqualToString:normalized(setting, setting.defaultValue)]) [_values removeObjectForKey:setting.key];
    else _values[setting.key] = canonical;
    return YES;
}

- (void)resetToDefaults { [_values removeAllObjects]; }

- (NSString *)configurationText {
    NSMutableString *text = [NSMutableString stringWithString:@"# Made with SCTestApp. Only settings that differ from the defaults are listed.\n"];
    for (SCSettingSection *s in [SCTweakSettings sections]) {
        for (SCSetting *setting in s.settings) {
            NSString *value = _values[setting.key];
            if (value) [text appendFormat:@"%@ = %@\n", setting.key, value];
        }
    }
    return text;
}

- (void)applyConfigurationText:(NSString *)text problems:(NSMutableArray<NSString *> *)problems {
    NSString *unified = [[text stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"]
                         stringByReplacingOccurrencesOfString:@";" withString:@"\n"];
    for (NSString *raw in [unified componentsSeparatedByString:@"\n"]) {
        NSString *line = raw;
        NSRange hash = [line rangeOfString:@"#"];
        if (hash.location != NSNotFound) line = [line substringToIndex:hash.location];
        line = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (!line.length) continue;
        NSRange equals = [line rangeOfString:@"="];
        if (equals.location == NSNotFound) { [problems addObject:[NSString stringWithFormat:@"不是 key = value：%@", line]]; continue; }
        NSString *key = [[line substringToIndex:equals.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSString *value = [[line substringFromIndex:equals.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (![SCTweakSettings settingForKey:key]) { [problems addObject:[NSString stringWithFormat:@"这里不能设置 %@", key]]; continue; }
        if (![self setSettingValue:value forKey:key]) [problems addObject:[NSString stringWithFormat:@"%@ 不接受 %@", key, value]];
    }
}

static NSString *const kDefaultsKey = @"SCTweakSettings";

- (void)loadFromUserDefaults:(NSUserDefaults *)defaults {
    [self resetToDefaults];
    NSDictionary *saved = [defaults dictionaryForKey:kDefaultsKey];
    for (NSString *key in saved) {
        id value = saved[key];
        if ([value isKindOfClass:[NSString class]]) [self setSettingValue:value forKey:key];
    }
}

- (void)saveToUserDefaults:(NSUserDefaults *)defaults {
    [defaults setObject:[_values copy] forKey:kDefaultsKey];
}

#pragma mark - The configured dylib

static const NSUInteger kMagicLength = sizeof(SC_EMBEDDED_MAGIC) - 1;

+ (NSUInteger)capacity { return SC_EMBEDDED_CAPACITY - kMagicLength - 1; }

// Where the settings block starts, or NSNotFound; `count` is how many blocks there are.
static NSUInteger findBlock(NSData *dylib, NSUInteger *count) {
    NSData *magic = [NSData dataWithBytes:SC_EMBEDDED_MAGIC length:kMagicLength];
    NSUInteger first = NSNotFound, found = 0;
    NSRange search = NSMakeRange(0, dylib.length);
    while (search.length >= magic.length) {
        NSRange hit = [dylib rangeOfData:magic options:0 range:search];
        if (hit.location == NSNotFound) break;
        if (first == NSNotFound) first = hit.location;
        found++;
        NSUInteger next = hit.location + 1;
        search = NSMakeRange(next, dylib.length - next);
    }
    if (count) *count = found;
    return first;
}

// Removes the code signature from a thin 64-bit Mach-O in place: the LC_CODE_SIGNATURE
// command, the signature bytes at the end of __LINKEDIT, and their share of __LINKEDIT.
//
// Why: writing the settings changes one page, and the signature the template carries
// (ours, or the one LiveContainer or a sideloading tool gave it) then has one wrong page
// hash. LiveContainer decides whether to sign a tweak by asking the kernel whether its
// signature is valid, a check that does not hash pages, so it would leave such a copy as it
// is, and iOS would kill the game the moment the tweak reads that page. Without any
// signature the check fails, and LiveContainer signs the copy before the game starts.
// Returns NO (and leaves `data` alone) when the layout is not what this expects.
static BOOL stripCodeSignature(NSMutableData *data, NSString **error) {
    if (data.length < sizeof(struct mach_header_64)) { if (error) *error = @"文件太小，不是插件。"; return NO; }
    uint8_t *base = data.mutableBytes;
    struct mach_header_64 *header = (struct mach_header_64 *)base;
    if (header->magic != MH_MAGIC_64) {
        if (error) *error = @"插件不是单一架构的 64 位文件，无法处理签名。";
        return NO;
    }
    uint64_t commandsEnd = sizeof(*header) + (uint64_t)header->sizeofcmds;
    if (commandsEnd > data.length) { if (error) *error = @"插件的文件头已损坏。"; return NO; }

    struct linkedit_data_command *signature = NULL;
    struct segment_command_64 *linkedit = NULL;
    uint8_t *cursor = base + sizeof(*header);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        struct load_command *command = (struct load_command *)cursor;
        if (cursor + sizeof(*command) > base + commandsEnd || command->cmdsize < sizeof(*command) ||
            cursor + command->cmdsize > base + commandsEnd) {
            if (error) *error = @"插件的加载命令已损坏。";
            return NO;
        }
        if (command->cmd == LC_CODE_SIGNATURE && command->cmdsize >= sizeof(*signature)) {
            signature = (struct linkedit_data_command *)command;
        } else if (command->cmd == LC_SEGMENT_64 && command->cmdsize >= sizeof(*linkedit) &&
                   strncmp(((struct segment_command_64 *)command)->segname, SEG_LINKEDIT, 16) == 0) {
            linkedit = (struct segment_command_64 *)command;
        }
        cursor += command->cmdsize;
    }
    if (!signature) return YES;                         // nothing to remove
    uint64_t start = signature->dataoff, end = start + signature->datasize;
    if (!linkedit || end > data.length || start < linkedit->fileoff || end > linkedit->fileoff + linkedit->filesize ||
        end != linkedit->fileoff + linkedit->filesize) {
        // The signature is not the last thing in the file, as codesign always places it.
        if (error) *error = @"插件的签名不在预期的位置，无法去掉。";
        return NO;
    }

    // The command goes, and the ones after it move up.
    uint32_t removed = signature->cmdsize;
    uint8_t *after = (uint8_t *)signature + removed;
    memmove(signature, after, (size_t)(base + commandsEnd - after));
    memset(base + commandsEnd - removed, 0, removed);
    header->ncmds -= 1;
    header->sizeofcmds -= removed;
    // __LINKEDIT ends where the signature began. (The command moved if it came after the
    // signature command, so find it again.)
    cursor = base + sizeof(*header);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        struct load_command *command = (struct load_command *)cursor;
        if (command->cmd == LC_SEGMENT_64 && strncmp(((struct segment_command_64 *)command)->segname, SEG_LINKEDIT, 16) == 0) {
            struct segment_command_64 *segment = (struct segment_command_64 *)command;
            segment->filesize = start - segment->fileoff;
            const uint64_t page = 0x4000;
            segment->vmsize = (segment->filesize + page - 1) / page * page;
        }
        cursor += command->cmdsize;
    }
    data.length = (NSUInteger)start;
    return YES;
}

+ (NSData *)configuredDylibFromTemplate:(NSData *)templateDylib settings:(NSString *)text error:(NSString **)error {
    NSUInteger count = 0;
    NSUInteger start = findBlock(templateDylib, &count);
    if (count != 1) {
        if (error) *error = count == 0 ? @"这个文件里没有设置区（不是本插件，或者版本太旧）。"
                                       : @"这个文件里有不止一个设置区，无法确定写在哪里。";
        return nil;
    }
    if (start + SC_EMBEDDED_CAPACITY > templateDylib.length) {
        if (error) *error = @"设置区不完整（文件被截断了？）。";
        return nil;
    }
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (memchr(bytes.bytes, 0, bytes.length)) {
        if (error) *error = @"设置里有不可见的零字符。";
        return nil;
    }
    if (bytes.length > [self capacity]) {
        if (error) *error = [NSString stringWithFormat:@"设置太长：%lu 字节，最多 %lu 字节。",
                                                       (unsigned long)bytes.length, (unsigned long)[self capacity]];
        return nil;
    }
    NSMutableData *copy = [templateDylib mutableCopy];
    uint8_t *block = (uint8_t *)copy.mutableBytes + start;
    // The template may itself be a configured copy: clear the old text first.
    memset(block + kMagicLength, 0, SC_EMBEDDED_CAPACITY - kMagicLength);
    memcpy(block + kMagicLength, bytes.bytes, bytes.length);
    if (!stripCodeSignature(copy, error)) return nil;
    return copy;
}

+ (NSString *)settingsInDylib:(NSData *)dylib {
    NSUInteger count = 0;
    NSUInteger start = findBlock(dylib, &count);
    if (count != 1 || start + SC_EMBEDDED_CAPACITY > dylib.length) return nil;
    const char *text = (const char *)dylib.bytes + start + kMagicLength;
    size_t length = strnlen(text, SC_EMBEDDED_CAPACITY - kMagicLength);
    return [[NSString alloc] initWithBytes:text length:length encoding:NSUTF8StringEncoding] ?: @"";
}

@end
