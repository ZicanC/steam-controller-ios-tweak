// Tests for where settings come from: the real SCConfig.m with files in a temporary folder.
// One setting over the other, what the floating menu changes and how it reaches the disk, and
// that the layout the tweak reads from all of it is the one the menu shows.
//
//   make test

#import <Foundation/Foundation.h>
#import <sys/stat.h>

#import "SCConfig.h"
#import "SCLog.h"
#import "SCTweakSettings.h"

#pragma mark - The log

static NSMutableArray<NSString *> *gLog;

void SCLog(NSString *format, ...) {
    va_list args; va_start(args, format);
    [gLog addObject:[[NSString alloc] initWithFormat:format arguments:args]];
    va_end(args);
}
void SCLogEvery(NSString *key, NSTimeInterval seconds, NSString *format, ...) {
    va_list args; va_start(args, format);
    @synchronized (gLog) { [gLog addObject:[[NSString alloc] initWithFormat:format arguments:args]]; }
    va_end(args);
}

static int gChecks, gFailed;

static void check(BOOL ok, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
static void check(BOOL ok, NSString *format, ...) {
    gChecks++;
    if (ok) return;
    gFailed++;
    va_list args; va_start(args, format);
    printf("FAIL  %s\n", [[NSString alloc] initWithFormat:format arguments:args].UTF8String);
    va_end(args);
}

#pragma mark - Files

static NSString *const kApp = @"com.example.game";
static NSString *const kAppFile = @"SCTweak.com.example.game.conf";

static NSString *gRoot;

static NSString *folder(NSString *name) {
    NSString *path = [gRoot stringByAppendingPathComponent:name];
    [[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
    return path;
}

static void put(NSString *directory, NSString *name, NSString *text) {
    NSString *path = [directory stringByAppendingPathComponent:name];
    if (text) [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    else [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

static NSString *contents(NSString *directory, NSString *name) {
    return [NSString stringWithContentsOfFile:[directory stringByAppendingPathComponent:name] encoding:NSUTF8StringEncoding error:nil];
}

static void load(NSString *builtIn, NSString *app, NSArray<NSString *> *directories) {
    SCConfigSetEmbedded(builtIn);
    SCConfigSetAppIdentifier(app);
    SCConfigLoadFromDirectories(directories);
}

// Lets blocks for the main queue run.
static BOOL waitUntil(double seconds, BOOL (^met)(void)) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!met()) {
        if (end.timeIntervalSinceNow < 0) return NO;
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    return YES;
}

#pragma mark - One over the other

static NSString *identity(void) { return SCConfigString(@"identity", @"xbox"); }

static void testLayers(void) {
    NSString *here = folder(@"layers");
    load(nil, kApp, @[here]);
    check([identity() isEqualToString:@"xbox"], @"nothing anywhere: the default");
    load(@"Identity = mfi\nrumble = 0\n", kApp, @[here]);
    check([identity() isEqualToString:@"mfi"] && !SCConfigBool(@"RUMBLE", YES), @"what is built into the dylib, whatever the capitals");
    put(here, @"SCTweak.conf", @"# mine\r\nidentity = steam   # the file\r\n\r\nstickDeadZone=0.1\r\n");
    load(@"Identity = mfi\nrumble = 0\n", kApp, @[here]);
    check([identity() isEqualToString:@"steam"] && !SCConfigBool(@"rumble", YES) && SCConfigDouble(@"stickDeadZone", 0) == 0.1, @"the file is over it, key by key");
    put(here, kAppFile, @"identity = dualsense\n");
    load(@"Identity = mfi\nrumble = 0\n", kApp, @[here]);
    check([identity() isEqualToString:@"dualsense"], @"this app's own file is over that");
    NSString *description = SCConfigDescription();
    check([description containsString:@"identity = dualsense (this app's floating menu; overrides \"steam\" on line 2 of the file)"], @"the log says what it is and what it hides: %@", description);
    setenv("SCTWEAK_IDENTITY", "xbox", 1);
    check([SCConfigString(@"identity", @"?") isEqualToString:@"xbox"], @"the environment is over everything");
    unsetenv("SCTWEAK_IDENTITY");

    load(@"Identity = mfi", @"com.example.other", @[here]);
    check([identity() isEqualToString:@"steam"], @"another app does not get what was changed in this one");
    load(@"Identity = mfi", nil, @[here]);
    check([identity() isEqualToString:@"steam"], @"nor does a process without an identifier");
    check(![SCConfigLoadReport() containsString:@"looks like the config file under another name"], @"the file of an app is not taken for a misnamed SCTweak.conf");
    put(here, @"SCTweak.conf", nil);
    put(here, @"SCTweak.old.conf", @"identity = steam");
    load(nil, nil, @[here]);
    check([SCConfigLoadReport() containsString:@"\"SCTweak.old.conf\" looks like the config file under another name"], @"another file is");

    put(folder(@"strange"), @"SCTweak.a_b_.._c.conf", @"identity = mfi\n");
    load(nil, @"a/b ../c", @[folder(@"strange")]);
    check([identity() isEqualToString:@"mfi"], @"an identifier is no path: signs that do not belong into a file name are replaced");
}

static void testGroupsAndTexts(void) {
    NSString *here = folder(@"groups");
    put(here, @"SCTweak.conf", @"mapB = x\nidentity = steam\nMAPA = y\nqamButtn = home\n");
    put(here, kAppFile, @"mapA = b\n");
    load(@"mapA = lb # built in\nmapX = rb\n", kApp, @[here]);
    check([SCConfigSourceText(SCConfigSourceBuiltIn) isEqualToString:@"mapA = lb\nmapX = rb"], @"the built-in settings as text: %@", SCConfigSourceText(SCConfigSourceBuiltIn));
    check([SCConfigSourceText(SCConfigSourceFile) isEqualToString:@"mapB = x\nidentity = steam\nMAPA = y\nqamButtn = home"], @"the file's: %@", SCConfigSourceText(SCConfigSourceFile));
    check([SCConfigSourceText(SCConfigSourceInGame) isEqualToString:@"mapA = b"], @"this app's");

    setenv("SCTWEAK_MAPY", "a", 1);
    NSMutableArray<NSString *> *seen = [NSMutableArray array];
    SCConfigReadGroup(^BOOL(NSString *key) { return SCProfileOwnsKey(key.UTF8String); }, ^(NSString *place, NSArray<NSString *> *keys, NSArray<NSString *> *values) {
        for (NSUInteger i = 0; i < keys.count; i++) [seen addObject:[NSString stringWithFormat:@"%@: %@ = %@", place, keys[i], values[i]]];
    });
    unsetenv("SCTWEAK_MAPY");
    NSArray *expected = @[@"built into the dylib: mapA = lb", @"built into the dylib: mapX = rb", @"SCTweak.conf: mapB = x", @"SCTweak.conf: MAPA = y",
                          @"this app's floating menu: mapA = b", @"the environment: mapy = a"];
    check([seen isEqualToArray:expected], @"a group is read from the lowest to the highest: %@", seen);
    identity();
    check([SCConfigUnusedKeys() isEqualToArray:@[@"qamButtn"]], @"and counts as read: %@", SCConfigUnusedKeys());

    load(nil, kApp, @[folder(@"empty")]);
    check(!SCConfigSourceText(SCConfigSourceBuiltIn) && !SCConfigSourceText(SCConfigSourceFile) && !SCConfigSourceText(SCConfigSourceInGame), @"no text where there is nothing");
}

#pragma mark - What the floating menu changes

static void testChangedInGame(void) {
    NSString *here = folder(@"changed");
    put(here, @"SCTweak.conf", @"identity = steam\nrumble = 0\n");
    load(nil, kApp, @[here]);

    __block int saved = 0;
    __block NSString *problem = @"(nothing said)";
    for (int i = 0; i < 20; i++) {
        SCConfigSetInGame([NSString stringWithFormat:@"stickDeadZone = 0.%02d\nidentity = mfi", i + 1], ^(NSString *text) { saved++; problem = text; });
    }
    check([identity() isEqualToString:@"mfi"] && SCConfigDouble(@"stickDeadZone", 0) == 0.2 && !SCConfigBool(@"rumble", YES), @"a change holds at once, over the file");
    check(contents(here, kAppFile) == nil, @"and is not on the disk yet");
    check(waitUntil(3, ^BOOL { return saved > 0; }) && !problem, @"a moment later it is saved (%@)", problem);
    check([contents(here, kAppFile) isEqualToString:@"stickDeadZone = 0.20\nidentity = mfi"], @"as it was given: %@", contents(here, kAppFile));
    waitUntil(0.6, ^BOOL { return NO; });
    check(saved == 1, @"twenty changes in a row are written once (%d)", saved);

    load(nil, kApp, @[here]);
    check([identity() isEqualToString:@"mfi"], @"at the next start it is there again");

    // The app is being left: now, not in a moment.
    saved = 0;
    problem = @"(nothing said)";
    SCConfigSetInGame(@"identity = dualsense", ^(NSString *text) { saved++; problem = text; });
    SCConfigFlushInGame();
    check([contents(here, kAppFile) isEqualToString:@"identity = dualsense"], @"flushed, it is on the disk");
    check(waitUntil(3, ^BOOL { return saved > 0; }) && saved == 1 && !problem, @"and whoever saved it hears about it");

    SCConfigSetInGame(nil, nil);
    check([identity() isEqualToString:@"steam"], @"taken back, the file below holds again");
    SCConfigFlushInGame();
    check(![[NSFileManager defaultManager] fileExistsAtPath:[here stringByAppendingPathComponent:kAppFile]], @"and this app's file is gone");
    SCConfigSetInGame(@"# only a comment\n", nil);
    SCConfigFlushInGame();
    check(contents(here, kAppFile) == nil, @"a text without a setting makes no file");
}

static void testWhereItIsSaved(void) {
    NSString *closed = folder(@"closed"), *open = folder(@"open");
    chmod(closed.fileSystemRepresentation, 0555);
    load(nil, kApp, @[closed, open]);
    SCConfigSetInGame(@"identity = mfi", nil);
    SCConfigFlushInGame();
    check([contents(open, kAppFile) isEqualToString:@"identity = mfi"], @"where the first folder cannot be written to, the second is used");
    load(nil, kApp, @[closed, open]);
    check([identity() isEqualToString:@"mfi"], @"and it is found there");
    SCConfigSetInGame(@"identity = steam", nil);
    SCConfigFlushInGame();
    check([contents(open, kAppFile) isEqualToString:@"identity = steam"], @"and stays there");

    __block NSString *problem = nil;
    __block BOOL answered = NO;
    load(nil, kApp, @[closed]);
    SCConfigSetInGame(@"identity = mfi", ^(NSString *text) { answered = YES; problem = text; });
    SCConfigFlushInGame();
    check(waitUntil(3, ^BOOL { return answered; }) && problem.length, @"nowhere to write: whoever saved it is told why, also when a flush was first (%@)", problem);
    check([identity() isEqualToString:@"mfi"], @"but it holds until the app quits");
    answered = NO;
    load(nil, nil, @[open]);
    SCConfigSetInGame(@"identity = mfi", ^(NSString *text) { answered = YES; problem = text; });
    check(waitUntil(3, ^BOOL { return answered; }) && [problem containsString:@"bundle identifier"], @"the same without an identifier (%@)", problem);
    chmod(closed.fileSystemRepresentation, 0755);
}

#pragma mark - The menu shows what the tweak does

// As SCCore reads it. To be freed.
static SCProfile *readProfile(void) {
    SCProfile *profile = SCProfileCreate();
    SCConfigReadGroup(^BOOL(NSString *key) { return SCProfileOwnsKey(key.UTF8String); }, ^(NSString *place, NSArray<NSString *> *keys, NSArray<NSString *> *values) {
        const char **k = calloc(keys.count, sizeof(*k)), **v = calloc(keys.count, sizeof(*v));
        for (NSUInteger i = 0; i < keys.count; i++) { k[i] = keys[i].UTF8String; v[i] = values[i].UTF8String; }
        SCProfileApplyAll(profile, k, v, (int)keys.count, NULL, NULL);
        free(k);
        free(v);
    });
    return profile;
}

// As the floating menu reads it: what is below this app's own settings, and all of it.
static SCTweakSettings *settingsUpTo(SCConfigSource last) {
    SCTweakSettings *settings = [SCTweakSettings new];
    for (NSInteger source = 0; source <= last; source++) {
        NSString *text = SCConfigSourceText((SCConfigSource)source);
        if (text) [settings applyConfigurationText:text problems:nil];
    }
    return settings;
}

static NSUInteger pick(NSUInteger count) { return arc4random_uniform((uint32_t)count); }

static SCBehavior someBehavior(SCSource source) {
    SCBehavior behaviors[SCBehaviorCount];
    int count = SCSourceBehaviors(source, behaviors, SCBehaviorCount);
    return behaviors[pick((NSUInteger)count)];
}

// Another set or layer to change, one more, or one less.
static void changeSets(SCTweakSettings *settings) {
    NSString *name = @[@"", @"驾驶", @"-", @"a = b; # c", @" x "][pick(5)];
    int sets = settings.profile->setCount, set = (int)pick((NSUInteger)sets), layers = settings.profile->sets[set]->layerCount, layer = (int)pick((NSUInteger)layers + 1) - 1;
    switch (pick(10)) {
        case 0: [settings addSetLike:(int)pick((NSUInteger)sets + 1) - 1 name:name]; break;
        case 1: [settings addLayerTo:set like:layer name:name]; break;
        case 2: [settings setName:name ofSet:set layer:layer]; break;
        case 3: if (layer >= 0) [settings removeLayer:layer ofSet:set]; else [settings removeSet:set]; break;
        case 4: [settings addModeShiftOf:(SCSource)(1 + pick(SCSourceCount - 1)) to:SCBehaviorNone heldBy:SCHoldInput((int)pick(SC_HOLD_INPUTS))]; break;
        case 5: [settings addSwitchToSet:set with:SCHoldInput((int)pick(SC_HOLD_INPUTS))]; break;
        case 6: [settings useTemplate:[SCTweakSettings templates][pick([SCTweakSettings templates].count)]]; break;
        case 7: [settings applyConfigurationText:[NSString stringWithFormat:@"set%d = %%E3%%80%%80潜行%%C2%%A0\nlayer1 = %%C2%%85", set + 1] problems:nil]; break;  // as from Steam
        default: [settings editSet:set layer:layer]; break;
    }
}

static void changeSomething(SCTweakSettings *settings) {
    SCSource source = (SCSource)(1 + pick(SCSourceCount - 1));
    switch (pick(9)) {
        case 0: SCLayoutSetBehavior(settings.layout, source, someBehavior(source)); break;
        case 5: [settings setBehavior:someBehavior(source) of:source]; break;
        case 6: [settings swapSidesOf:(SCSource)pick(SCSourceCount)]; break;
        case 7: case 8: changeSets(settings); break;
        case 1: {
            SCSettingID setting = (SCSettingID)pick(SCSettingCount);
            const SCSettingInfo *info = SCSettingInfoFor(setting);
            if (!SCSourceHasSetting(source, setting)) break;
            int span = info->type == SCSettingIsNumber ? info->maximum - info->minimum + 1 : info->type == SCSettingIsChoice ? SCSettingChoiceCount(source, setting)
                     : info->type == SCSettingIsControls ? 1 << SC_HOLD_INPUTS : 2;
            SCLayoutSetValue(settings.layout, source, setting, (info->type == SCSettingIsNumber ? info->minimum : 0) + (int)pick((NSUInteger)span));
            break;
        }
        case 2: [settings resetCommands:(SCInput)pick(SCInputCount)]; break;
        case 3: {
            SCInput input = (SCInput)pick(SCInputCount);
            SCCommandList list = { 0 };
            for (NSUInteger i = pick(3); i > 0; i--) {
                SCCommand command = SCCommandMake(input, (SCPressType)pick(SCPressTypeCount));
                // (Together with itself makes no sense, and is refused.)
                if (command.type == SCPressChord) do command.partner = (uint8_t)SCHoldInput((int)pick(SC_HOLD_INPUTS)); while (command.partner == input);
                command.targets[command.targetCount++] = (uint8_t)(1 + pick(SCTargetCount - 1));
                if (pick(4) == 0) {
                    command.cycle = true;
                    command.targets[command.targetCount++] = SCTargetNone;
                }
                if (pick(3) == 0) snprintf(command.name, SC_NAME_BYTES, "%s", "跳 = 1; #|2");
                list.commands[list.count++] = command;
            }
            SCLayoutSetCommands(settings.layout, input, &list);
            break;
        }
        case 4: {
            NSArray<SCOptionSection *> *sections = [SCTweakSettings optionSections];
            NSArray<SCOption *> *options = sections[pick(sections.count)].options;
            SCOption *option = options[pick(options.count)];
            if (option.kind == SCOptionChoice) [settings setOption:option.key value:option.choices[pick(option.choices.count)]];
            else if (option.kind == SCOptionSwitch) [settings setOption:option.key value:pick(2) ? @"1" : @"0"];
            else [settings setOption:option.key value:[NSString stringWithFormat:@"%.4g", option.lowest + (option.highest - option.lowest) * (double)pick(1001) / 1000]];
            break;
        }
    }
}

// What the tweak makes of an option: a number beyond its limits and a word it does not know
// are the default there.
static NSString *inEffect(SCOption *option) {
    if (option.kind == SCOptionSwitch) return SCConfigBool(option.key, option.defaultValue.boolValue) ? @"1" : @"0";
    if (option.kind == SCOptionNumber) {
        double number = SCConfigDouble(option.key, option.defaultValue.doubleValue);
        return number < option.lowest || number > option.highest ? option.defaultValue : [NSString stringWithFormat:@"%.10g", number];
    }
    NSString *word = SCConfigString(option.key, option.defaultValue);
    for (NSString *choice in option.choices) if ([choice caseInsensitiveCompare:word] == NSOrderedSame) return choice;
    return option.defaultValue;
}

static void printLine(void *context, const char *key, const char *value) { printf("         %s = %s\n", key, value); }

static BOOL tweakReads(SCTweakSettings *settings) {
    SCProfile *profile = readProfile();
    BOOL same = SCProfileEqual(profile, settings.profile);
    if (!same) {
        printf("      in the menu:\n");
        SCProfileWrite(settings.profile, printLine, NULL);
        printf("      in the tweak:\n");
        SCProfileWrite(profile, printLine, NULL);
    }
    SCProfileFree(profile);
    if (!same) return NO;
    for (SCOptionSection *section in [SCTweakSettings optionSections]) {
        for (SCOption *option in section.options) {
            NSString *value = [settings valueOfOption:option.key], *there = inEffect(option);
            if (![value isEqualToString:there]) { printf("      %s: %s in the menu, %s in the tweak\n", option.key.UTF8String, value.UTF8String, there.UTF8String); return NO; }
        }
    }
    return YES;
}

static void testMenuAndTweakAgree(void) {
    NSString *here = folder(@"agree");
    // Written by hand, with keys of version 0.1.0 among them.
    NSArray<NSString *> *files = @[ @"", @"rightPad = rightSwipe\npadSwipeRadius = 0.5\n", @"layout = full\nmapA = b\n",
                                    @"mapL3 = a\nleftPad = off\nleftPadHaptics = low\nmapLPadClick = x\n", @"layout = add\nmapB = none\nidentity = mfi\n",
                                    // Allowed, though beyond the sliders, or between their steps.
                                    @"stickDeadZone = 0.4\npadTickDistance = 0.8\ngyroStickFullScale = 204\n",
                                    @"gyroStick = Hold\ngyroStickButton = rstickTouch\nrumbleStrength = 0.55\n",
                                    // Not allowed, or not there.
                                    @"stickDeadZone = 5\nidentity = toaster\nrumble = maybe\ngyroStickFullScale = 0\nmapA = jump\n", @"stickDeadZone =\nidentity =\nmapA =\n",
                                    @"mapA = b; mapB = a\nidentity = steam; rumble = 0   # two on a line\n",
                                    @"set2 = Driving\nset2.mapA = rt\nmapL4 = set2\nlayer1 = Aim\nlayer1.rightPadSensitivity = 40\nlayer1.mapB = -\n",
                                    @"set2.layer1.mapA = none\nlayout = new\nset3 = -\nlayer2.leftPad = none\n" ];
    int disagreements = 0, afterChange = 0, afterRestart = 0;
    for (int round = 0; round < 600; round++) {
        SCTweakSettings *made = [SCTweakSettings new];
        for (NSUInteger i = pick(6); i > 0; i--) changeSomething(made);
        put(here, @"SCTweak.conf", files[pick(files.count)]);
        put(here, kAppFile, nil);
        load(pick(3) ? made.configurationText : nil, kApp, @[here]);
        SCTweakSettings *base = settingsUpTo(SCConfigSourceFile);
        disagreements += !tweakReads(base);

        SCTweakSettings *own = [base copy];
        for (NSUInteger i = pick(8); i > 0; i--) changeSomething(own);
        SCConfigSetInGame([own textOverBase:base], nil);
        afterChange += !tweakReads(own);
        SCConfigFlushInGame();
        SCConfigLoadFromDirectories(@[here]);
        afterRestart += !tweakReads(own) || ![settingsUpTo(SCConfigSourceInGame) isEqualToSettings:own];
        // This app's own file can be written by hand as well.
        put(here, kAppFile, files[pick(files.count)]);
        SCConfigLoadFromDirectories(@[here]);
        disagreements += !tweakReads(settingsUpTo(SCConfigSourceInGame));
        if (disagreements + afterChange + afterRestart) {
            printf("      file: %s\n      built in: %s\n      own: %s\n", SCConfigSourceText(SCConfigSourceFile).UTF8String,
                   SCConfigSourceText(SCConfigSourceBuiltIn).UTF8String, SCConfigSourceText(SCConfigSourceInGame).UTF8String);
            break;
        }
    }
    check(disagreements == 0, @"the menu starts with the settings the tweak has");
    check(afterChange == 0, @"after a change the tweak has the settings the menu shows");
    check(afterRestart == 0, @"and so it does after a restart");
}

int main(void) {
    @autoreleasepool {
        gLog = [NSMutableArray array];
        gRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"sctweak-config-tests-" stringByAppendingString:[NSUUID UUID].UUIDString]];
        testLayers();
        testGroupsAndTexts();
        testChangedInGame();
        testWhereItIsSaved();
        testMenuAndTweakAgree();
        [[NSFileManager defaultManager] removeItemAtPath:gRoot error:nil];
        printf("%d checks, %d failed\n", gChecks, gFailed);
        return gFailed ? 1 : 0;
    }
}
