// Tests for the settings as a player edits them (Editor/SCTweakSettings), for what they are
// called on the screen (Editor/SCLayoutTitles), and for making a configured copy of the tweak
// (TestApp/SCDylibMaker), run on the Mac against the device builds of the tweak and the app.
//
//   make test        (needs build/ios/SCTweak.dylib and the test app, which make builds first)

#import <Foundation/Foundation.h>
#import <mach-o/loader.h>

#import "SCDylibMaker.h"
#import "SCLanguage.h"
#import "SCLayoutTitles.h"
#import "SCTweakSettings.h"
#import "SCEmbeddedSettings.h"
#import "steam_layout.h"
#include "SCSteamLayout.h"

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

static SCTweakSettings *settingsFrom(NSString *text) {
    SCTweakSettings *settings = [SCTweakSettings new];
    NSMutableArray<NSString *> *problems = [NSMutableArray array];
    [settings applyConfigurationText:text problems:problems];
    check(problems.count == 0, @"\"%@\" is understood: %@", text, problems);
    return settings;
}

static NSString *source(NSString *path) { return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @""; }

static void inEveryLanguage(void (^block)(void)) {
    for (NSString *language in @[@"zh", @"en"]) {
        SCLanguageChoose(language);
        block();
    }
}

static int value(SCTweakSettings *settings, SCSource source, SCSettingID setting) { return settings.layout->values[source][setting]; }

static SCCommandList commands(SCTweakSettings *settings, SCInput input) {
    SCCommandList list;
    SCLayoutGetCommands(settings.layout, input, &list);
    return list;
}

// The one button the input presses, or SCTargetNone.
static SCTarget pressed(SCTweakSettings *settings, SCInput input) {
    SCCommandList list = commands(settings, input);
    return list.count == 1 && list.commands[0].targetCount == 1 ? (SCTarget)list.commands[0].targets[0] : SCTargetNone;
}

static void press(SCTweakSettings *settings, SCInput input, SCTarget target) {
    SCCommandList list = { .count = 1 };
    list.commands[0] = SCCommandMake(input, SCPressRegular);
    list.commands[0].targets[list.commands[0].targetCount++] = (uint8_t)target;
    SCLayoutSetCommands(settings.layout, input, &list);
}

#pragma mark - The model

static void testOptions(void) {
    SCTweakSettings *s = [SCTweakSettings new];
    check(s.layout->behavior[SCSourceGyro] == SCBehaviorNone, @"the gyro does not push the stick by default");
    check([[s valueOfOption:@"identity"] isEqualToString:@"xbox"], @"identity = xbox by default");
    check([[s valueOfOption:@"overlay"] isEqualToString:@"button"], @"the floating button is on by default");
    check(![s.configurationText containsString:@" = "], @"nothing changed: no settings written");

    check([s setOption:@"IDENTITY" value:@"DualSense"], @"keys and choices ignore case");
    check([[s valueOfOption:@"identity"] isEqualToString:@"dualsense"], @"and are stored as the tweak spells them");
    check(![s setOption:@"identity" value:@"playstation"], @"an unknown choice is refused");
    check([[s valueOfOption:@"identity"] isEqualToString:@"dualsense"], @"and changes nothing");
    check([s setOption:@"rumbleStrength" value:@"0.520"] && [[s valueOfOption:@"rumbleStrength"] isEqualToString:@"0.52"], @"a number is kept, on a step of its slider or not");
    check(![s setOption:@"rumbleStrength" value:@"3"] && ![s setOption:@"rumbleStrength" value:@"0,4"] && ![s setOption:@"rumbleStrength" value:@"nan"],
          @"out of range or not a number is refused");
    check([s setOption:@"swapMenuView" value:@"yes"] && [[s valueOfOption:@"swapMenuView"] isEqualToString:@"1"], @"switches take yes/no");
    check(![s setOption:@"nonsense" value:@"1"], @"unknown keys are refused");
    check([s.configurationText containsString:@"identity = dualsense\n"] && [s.configurationText containsString:@"swapMenuView = 1\n"], @"changes are written");
    check([s setOption:@"swapMenuView" value:@"0"] && ![s.configurationText containsString:@"swapMenuView"], @"choosing the default writes nothing");
    check([s setOption:@"identity" value:nil] && [[s valueOfOption:@"identity"] isEqualToString:@"xbox"], @"nil goes back to the default");
}

static void testOptionsAreTheTweaks(void) {
    // Every option the app offers is one the tweak reads, and so is every choice of it.
    NSMutableString *sources = [NSMutableString string];
    for (NSString *file in @[@"SCCore.m", @"SCGameController.m", @"SCMotion.m", @"SCHaptics.m", @"SCOverlay.m"]) {
        [sources appendString:source([@"src/" stringByAppendingString:file])];
    }
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    for (SCOptionSection *section in [SCTweakSettings optionSections]) {
        check(section.title.length > 0, @"every section has a title");
        for (SCOption *option in section.options) {
            check(![keys containsObject:option.key], @"%@ is offered once", option.key);
            [keys addObject:option.key];
            check(option.title.length > 0, @"%@ has a title", option.key);
            check(!SCProfileOwnsKey(option.key.UTF8String), @"%@ is not also a key of the layout", option.key);
            check([sources containsString:[NSString stringWithFormat:@"@\"%@\"", option.key]], @"the tweak reads %@", option.key);
            check(option.kind != SCOptionChoice || option.choices.count == option.choiceTitles.count, @"%@: every choice has a title", option.key);
            check(option.kind != SCOptionChoice || [option.choices containsObject:option.defaultValue], @"%@: the default is one of the choices", option.key);
            for (NSString *choice in option.choices) {
                check([sources containsString:[NSString stringWithFormat:@"@\"%@\"", choice]] ||
                      [sources containsString:[NSString stringWithFormat:@"@\"%@\"", choice.lowercaseString]], @"the tweak knows %@ = %@", option.key, choice);
            }
            SCTweakSettings *t = [SCTweakSettings new];
            check([t setOption:option.key value:option.defaultValue] && [[t valueOfOption:option.key] isEqualToString:option.defaultValue],
                  @"%@: the default (%@) is one of its values", option.key, option.defaultValue);
            check([option titleForValue:option.defaultValue].length > 0, @"%@: the default has a title", option.key);
        }
    }
}

static void testLayoutText(void) {
    SCTweakSettings *s = settingsFrom(@"mapL4 = a\nrightPad = joystick   # a comment\nmapB = b | long(time=600): x\nmapR5=lb+rb");
    check(s.layout->behavior[SCSourceRightPad] == SCBehaviorJoystick, @"the behavior of a source is read");
    SCCommandList list;
    SCLayoutGetCommands(s.layout, SCInputB, &list);
    check(list.count == 2 && list.commands[1].type == SCPressLong && list.commands[1].pressTime == 600 && list.commands[1].targets[0] == SCTargetX, @"so are commands");
    SCLayoutGetCommands(s.layout, SCInputR5, &list);
    check(list.count == 1 && list.commands[0].targetCount == 2, @"several targets on one key");

    // A name with everything that means something in the text.
    list.count = 1;
    snprintf(list.commands[0].name, SC_NAME_BYTES, "%s", "a;b#c=d|e:f(g)h,i %+\n跳");
    SCLayoutSetCommands(s.layout, SCInputR5, &list);
    [s setOption:@"identity" value:@"steam"];
    NSString *text = s.configurationText;
    check([settingsFrom(text) isEqualToSettings:s], @"the text reads back to the same settings:\n%@", text);
    check([settingsFrom([[text componentsSeparatedByString:@"\n"] componentsJoinedByString:@"\r\n"]) isEqualToSettings:s], @"also with the line ends of Windows");
    NSRange heading = [text rangeOfString:@"\n"];
    NSString *oneLine = [[text substringFromIndex:heading.location + 1] stringByReplacingOccurrencesOfString:@"\n" withString:@";"];
    check([settingsFrom(oneLine) isEqualToSettings:s], @"and in one line, with semicolons");

    NSMutableArray<NSString *> *problems = [NSMutableArray array];
    [s applyConfigurationText:@"bogus = 1\nmapR4 = jump\nnot a setting\nidentity = toaster\nrightPadSensitivity = lots\n" problems:problems];
    check(problems.count == 5, @"what is not understood is reported, each once: %@", problems);
    // An option the tweak cannot make sense of has its default there, whatever the places below say.
    check([[s valueOfOption:@"identity"] isEqualToString:@"xbox"], @"an option that is not understood has its default");
    [s setOption:@"identity" value:@"steam"];
    check([s.configurationText isEqualToString:text], @"and nothing else changes");
    [problems removeAllObjects];
    [s applyConfigurationText:@"identity =\nmapL4 =\n" problems:problems];
    check(problems.count == 0 && [[s valueOfOption:@"identity"] isEqualToString:@"xbox"], @"nothing after the \"=\" is the default, and no mistake: %@", problems);
    SCLayoutGetCommands(s.layout, SCInputL4, &list);
    check(list.count == 1 && list.commands[0].targets[0] == SCTargetA, @"for a control it leaves what there is");

    NSString *foreign = @"gcMinPress = 0.06  # by hand\nmapA = b\nidentity = mfi\nQamButton = home\nnot a setting\n= 3\nleftPadHaptics = low\noverlayPosition = left 0.5";
    NSArray *kept = @[@"gcMinPress = 0.06", @"overlayPosition = left 0.5"];
    check([[SCTweakSettings foreignLinesOf:foreign] isEqualToArray:kept], @"the lines that are not the editor's: %@", [SCTweakSettings foreignLinesOf:foreign]);
}

static void testOverBase(void) {
    SCTweakSettings *base = settingsFrom(@"mapL4 = a\nrightPad = joystick\nidentity = mfi\nrumble = 0");
    SCTweakSettings *own = [base copy];
    check([own isEqualToSettings:base] && [own textOverBase:base] == nil, @"a copy is equal, and nothing has to be written above it");
    [own setOption:@"rumble" value:@"1"];
    check([[own textOverBase:base] isEqualToString:@"rumble = 1\n"], @"an option back at the tweak's own default is written, because the base says otherwise: %@", [own textOverBase:base]);
    SCLayoutResetCommands(own.layout, SCInputL4);
    NSString *text = [own textOverBase:base];
    check([text hasPrefix:@"layout = new\n"] && ![text containsString:@"mapL4"] && [text containsString:@"rightPad = joystick"], @"a layout is written whole: %@", text);
    SCTweakSettings *again = [base copy];
    [again applyConfigurationText:text problems:nil];
    check([again isEqualToSettings:own], @"and above the base it gives these settings");
    check(![own isEqualToSettings:base] && ![base isEqualToSettings:own], @"which are not the base's");
}

static void testTemplates(void) {
    SCTweakSettings *s = [SCTweakSettings new];
    NSArray<SCLayoutTemplate *> *templates = [SCTweakSettings templates];
    check(templates.count > 1 && s.currentTemplate == templates[0] && templates[0].text.length == 0, @"the first template is the default layout");
    [s setOption:@"identity" value:@"steam"];
    for (SCLayoutTemplate *template in templates) {
        settingsFrom(template.text);
        [s useTemplate:template];
        check(s.currentTemplate == template, @"%@ is recognised, so no two templates are the same", template.title);
        check(template.title.length && template.detail.length, @"%@ is explained", template.title);
    }
    check([[s valueOfOption:@"identity"] isEqualToString:@"steam"], @"a template leaves the options alone");
    SCLayoutSetBehavior(s.layout, SCSourceDpad, SCBehaviorButtonPad);
    check(s.currentTemplate == nil, @"a changed layout is no template");

    // The gyro, layers and other sets are not what a template is about.
    s = settingsFrom(@"gyro = camera\ngyroFullSpeed = 90\nmapGyroUp = a\nmapA = b\nlayer1 = Aim\nlayer1.mapA = x\nset2 = Driving\nset2.mapA = rt");
    [s useTemplate:templates[2]];
    check(s.currentTemplate == templates[2] && s.layout->behavior[SCSourceGyro] == SCBehaviorGyroCamera && value(s, SCSourceGyro, SCSetGyroFullSpeed) == 90 &&
          pressed(s, SCInputGyroUp) == SCTargetA && pressed(s, SCInputA) == SCTargetA, @"a template leaves the gyro alone");
    check([s editSet:0 layer:0] && pressed(s, SCInputA) == SCTargetX && pressed(s, SCInputL4) == SCTargetX && s.currentTemplate == nil, @"and the layer, which is no template itself");
    check([s editSet:1 layer:-1] && pressed(s, SCInputA) == SCTargetRT && pressed(s, SCInputL4) == SCTargetPaddleL4, @"and the other set");
    [s useTemplate:templates[1]];
    check(s.set == 1 && s.currentTemplate == templates[1] && [s editSet:0 layer:-1] && s.currentTemplate == templates[2], @"each set has its own");

    [s resetToDefaults];
    for (int source = 0; source < SCSourceCount; source++) check([s changesOfSource:(SCSource)source] == 0, @"no changes to begin with");
    SCLayoutSetValue(s.layout, SCSourceRightPad, SCSetSensitivity, 150);
    check([s changesOfSource:SCSourceRightPad] == 1 && [s changesOfSource:SCSourceLeftPad] == 0, @"a setting of the right pad counts for that pad");
    SCLayoutSetBehavior(s.layout, SCSourceRightPad, SCBehaviorDirectionalPad);
    check([s changesOfSource:SCSourceRightPad] == 1, @"as a d-pad the pad has no sensitivity: only the behavior counts");
    SCCommandList none = { 0 };
    SCLayoutSetCommands(s.layout, SCInputA, &none);
    check([s changesOfSource:SCSourceButtons] == 1, @"a key without a command is a change");
}

static void testKeptBetweenLaunches(void) {
    NSString *domain = @"dev.sctweak.settings-tests";
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:domain];
    SCTweakSettings *(^load)(NSDictionary *) = ^(NSDictionary *old) {
        [defaults removePersistentDomainForName:domain];
        if (old) [defaults setObject:old forKey:@"SCTweakSettings"];
        SCTweakSettings *settings = [SCTweakSettings new];
        [settings loadFromUserDefaults:defaults];
        return settings;
    };
    check([load(nil) isEqualToSettings:[SCTweakSettings new]], @"nothing kept: the defaults");

    // What version 0.1.0 kept: a dictionary of the settings that were changed.
    SCTweakSettings *s = load(@{ @"mapL4": @"a", @"mapL5": @"none", @"mapR5": @"lb+rb", @"mapRPadClick": @"r3", @"rightPad": @"leftSwipe",
                                 @"padSwipeRadius": @"0.5", @"leftPad": @"off", @"qamButton": @"home", @"gyroStick": @"hold", @"rumbleStrength": @"1.5" });
    check(s.layout->behavior[SCSourceRightPad] == SCBehaviorJoystick && value(s, SCSourceRightPad, SCSetFloating) == 1 &&
          value(s, SCSourceRightPad, SCSetOutputStick) == 0, @"0.1.0: leftSwipe is a floating left stick");
    SCCommandList list;
    SCLayoutGetCommands(s.layout, SCInputLPadClick, &list);
    check(s.layout->behavior[SCSourceLeftPad] == SCBehaviorSingleButton && list.count == 0, @"0.1.0: a pad that was off keeps its click, which pressed nothing");
    SCLayoutGetCommands(s.layout, SCInputL5, &list);
    check(list.count == 0, @"0.1.0: none is no command");
    SCLayoutGetCommands(s.layout, SCInputRPadClick, &list);
    check(list.count == 1 && list.commands[0].targets[0] == SCTargetR3, @"0.1.0: the pad's click");
    SCLayoutGetCommands(s.layout, SCInputQAM, &list);
    check(list.count == 1 && list.commands[0].targets[0] == SCTargetSteam, @"0.1.0: the \"...\" button as home");
    check(s.layout->behavior[SCSourceGyro] == SCBehaviorGyroCamera && value(s, SCSourceGyro, SCSetGyroEnable) == SCGyroWhileHeld, @"0.1.0: the gyro as a stick while the pad is touched");
    check([[s valueOfOption:@"rumbleStrength"] isEqualToString:@"1.5"], @"0.1.0: the options");

    int usual = value(settingsFrom(@"rightPad = rightSwipe"), SCSourceRightPad, SCSetFloatingRange);
    s = load(@{ @"padSwipeRadius": @"0.7" });
    check(s.layout->behavior[SCSourceRightPad] == SCBehaviorJoystick && value(s, SCSourceRightPad, SCSetFloating) == 1 &&
          abs(value(s, SCSourceRightPad, SCSetFloatingRange) - 2 * usual) <= 1, @"0.1.0: whoever tuned the floating stick keeps it");
    s = load(@{ @"mapL4": @"b" });
    check(s.layout->behavior[SCSourceRightPad] == SCBehaviorAsJoystick, @"0.1.0: whoever left the right pad alone gets the new default");

    // Saved by this version, the old dictionary no longer counts.
    [s setOption:@"identity" value:@"dualsense"];
    [s saveToUserDefaults:defaults];
    SCTweakSettings *again = [SCTweakSettings new];
    [again loadFromUserDefaults:defaults];
    check([again isEqualToSettings:s], @"settings survive a relaunch");
    [again resetToDefaults];
    [again saveToUserDefaults:defaults];
    [s loadFromUserDefaults:defaults];
    check([s isEqualToSettings:[SCTweakSettings new]], @"defaults that were chosen survive it as well");
    [defaults removePersistentDomainForName:domain];
}

#pragma mark - Sets and layers

static void testNames(void) {
    char name[SC_NAME_BYTES];
    memset(name, 'x', sizeof(name));
    SCNameTake(name, nil);
    check(!strcmp(name, ""), @"no text is no name");
    SCNameTake(name, @" \n  跳跃 \t");
    check(!strcmp(name, "跳跃"), @"without the blanks around it: %s", name);
    SCNameTake(name, @"零一二三四五六七八九十零一二三四五六七八九十");
    check(!strcmp(name, "零一二三四五六七八九十零一二三"), @"as many whole characters as fit: %s", name);
    SCNameTake(name, [@"" stringByPaddingToLength:100 withString:@"n" startingAtIndex:0]);
    check(strlen(name) == SC_NAME_BYTES - 1, @"up to the last byte");
    SCNameTake(name, [@"" stringByPaddingToLength:100 withString:@"🎮" startingAtIndex:0]);
    check(strlen(name) % 4 == 0 && @(name).length == strlen(name) / 2, @"nor is a character of four bytes split: %s", name);
}

static void testSets(void) {
    SCTweakSettings *s = [SCTweakSettings new];
    check(s.set == 0 && s.layer == -1 && !s.hasSets && s.profile->setCount == 1, @"there is one set, and it is being edited");
    check(![s editSet:1 layer:-1] && ![s editSet:0 layer:0] && ![s editSet:-1 layer:-1] && s.set == 0 && s.layer == -1, @"what is not there cannot be edited");
    press(s, SCInputA, SCTargetB);
    int driving = [s addSetLike:-1 name:@" 驾驶 "], copy = [s addSetLike:0 name:nil];
    check(driving == 1 && copy == 2 && s.hasSets && s.set == 0 && !strcmp(s.profile->sets[1]->name, "驾驶") && !s.profile->sets[2]->name[0], @"sets are added at the end");
    check(pressed(s, SCInputA) == SCTargetB && [s editSet:driving layer:-1] && pressed(s, SCInputA) == SCTargetA && [s editSet:copy layer:-1] && pressed(s, SCInputA) == SCTargetB,
          @"one starts from the defaults, one from another set, with what was just changed");
    press(s, SCInputA, SCTargetY);
    [s editSet:driving layer:-1];
    press(s, SCInputA, SCTargetRT);
    check([s editSet:0 layer:-1] && pressed(s, SCInputA) == SCTargetB && [s editSet:copy layer:-1] && pressed(s, SCInputA) == SCTargetY, @"each has its own controls");
    [s setName:@"菜单" ofSet:copy layer:-1];
    check([settingsFrom(s.configurationText) isEqualToSettings:s] && [s.configurationText containsString:@"set3 = 菜单\n"], @"and all of it is written: %@", s.configurationText);
    // From elsewhere come names nobody can type here, with what the system takes for blanks at their ends.
    SCTweakSettings *foreign = settingsFrom(@"set1 = %E3%80%80潜行%C2%A0\nset2 = %C2%85\nset2.layer1 = %E2%80%83x%09");
    check(!strcmp(foreign.profile->sets[0]->name, "\u3000潜行\u00a0") && !strcmp(foreign.profile->sets[1]->name, "\xc2\x85") && !strcmp(foreign.profile->sets[1]->layers[0]->name, "\u2003x\t"), @"signs that are written as numbers");
    check([settingsFrom(foreign.configurationText) isEqualToSettings:foreign], @"and they are written as numbers again: %@", foreign.configurationText);
    SCTweakSettings *same = [s copy];
    check(![s isEqualToSettings:[SCTweakSettings new]] && [same isEqualToSettings:s] && same.set == copy, @"a copy has all of them too");

    // Which one is being edited when one goes.
    press(s, SCInputL5, (SCTarget)(SCTargetSet + driving));
    [s editSet:driving layer:-1];
    press(s, SCInputL5, (SCTarget)(SCTargetSet + copy));
    [s removeSet:0];
    check(s.set == 0 && pressed(s, SCInputA) == SCTargetRT && pressed(s, SCInputL5) == SCTargetSet + 1, @"the one that was edited, though its number is another now");
    [s editSet:1 layer:-1];
    [s removeSet:1];
    check(s.set == 0 && pressed(s, SCInputA) == SCTargetRT && !s.hasSets && pressed(s, SCInputL5) == SCTargetPaddleL5, @"or the one before it; what changed to the other is as it was");
    [s removeSet:0];
    check(s.profile->setCount == 1 && pressed(s, SCInputA) == SCTargetRT, @"the last one stays");
    while ([s addSetLike:0 name:nil] >= 0) {}
    check(s.profile->setCount == SC_MAX_SETS, @"there can be %d", s.profile->setCount);
    [s editSet:5 layer:-1];
    [s resetToDefaults];
    check(s.set == 0 && [s isEqualToSettings:[SCTweakSettings new]], @"the defaults have one set");
}

static void testLayers(void) {
    SCTweakSettings *s = settingsFrom(@"mapA = b\nrightPadMoveThreshold = 100");
    int aim = [s addLayerTo:0 like:-1 name:@"瞄准"];
    check(aim == 0 && [s changesOfLayer:aim inSet:0] == 0 && [s onlySourceOfLayer:aim inSet:0] == SCSourceCount, @"a new layer changes nothing");
    check([s editSet:0 layer:aim] && pressed(s, SCInputA) == SCTargetB && value(s, SCSourceRightPad, SCSetMoveThreshold) == 100, @"and shows what the set does");
    for (int source = 0; source < SCSourceCount; source++) check([s changesOfSource:(SCSource)source] == 0, @"none of which is a change of its own");
    check(s.currentTemplate == nil, @"it is no template");

    SCLayoutSetValue(s.layout, SCSourceRightPad, SCSetSensitivity, 40);
    check([s hasOwnValue:SCSetSensitivity of:SCSourceRightPad] && ![s hasOwnValue:SCSetMoveThreshold of:SCSourceRightPad] && s.usual->values[SCSourceRightPad][SCSetSensitivity] == 100,
          @"its own is what differs from the set");
    check([s changesOfSource:SCSourceRightPad] == 1 && [s changesOfLayer:aim inSet:0] == 1 && [s onlySourceOfLayer:aim inSet:0] == SCSourceRightPad, @"one change, of the right pad");
    [s editSet:0 layer:-1];
    check(value(s, SCSourceRightPad, SCSetSensitivity) == 100 && [s changesOfSource:SCSourceRightPad] == 1, @"the set has not changed");
    SCLayoutSetValue(s.layout, SCSourceRightPad, SCSetMoveThreshold, 300);
    press(s, SCInputB, SCTargetX);
    [s editSet:0 layer:aim];
    check(value(s, SCSourceRightPad, SCSetMoveThreshold) == 300 && value(s, SCSourceRightPad, SCSetSensitivity) == 40 && pressed(s, SCInputB) == SCTargetX, @"what is changed in the set holds in the layer");

    press(s, SCInputB, SCTargetY);
    check([s hasOwnCommands:SCInputB] && ![s hasOwnCommands:SCInputA] && [s onlySourceOfLayer:aim inSet:0] == SCSourceCount, @"a button of its own: no longer about one source");
    [s resetCommands:SCInputB];
    check(pressed(s, SCInputB) == SCTargetX && ![s hasOwnCommands:SCInputB], @"back to what the set does, not to the default");

    [s setBehavior:SCBehaviorDirectionalPad of:SCSourceRightPad];
    check([s hasOwnBehavior:SCSourceRightPad] && pressed(s, SCInputRPadUp) == SCTargetDpadUp && commands(s, SCInputRPadClick).count == 0 && ![s hasOwnCommands:SCInputRPadClick],
          @"with another behavior a source starts afresh, and that is the usual then");
    press(s, SCInputRPadUp, SCTargetA);
    [s resetBehaviorOf:SCSourceRightPad];
    check(s.layout->behavior[SCSourceRightPad] == SCBehaviorAsJoystick && pressed(s, SCInputRPadClick) == SCTargetR3 && ![s hasOwnCommands:SCInputRPadUp], @"with the set's behavior it does what it does there");
    [s editSet:0 layer:-1];
    [s setBehavior:SCBehaviorJoystick of:SCSourceRightPad];
    [s resetBehaviorOf:SCSourceRightPad];
    check(s.layout->behavior[SCSourceRightPad] == SCBehaviorAsJoystick, @"in a set the default behavior is the usual one");

    int copy = [s addLayerTo:0 like:aim name:nil], second = [s addLayerTo:0 like:-1 name:@"B"];
    [s editSet:0 layer:second];
    press(s, SCInputX, SCTargetSteam);
    check(copy == 1 && second == 2 && [s editSet:0 layer:copy] && value(s, SCSourceRightPad, SCSetSensitivity) == 40, @"a copy of a layer changes the same");
    [s editSet:0 layer:second];
    [s removeLayer:aim ofSet:0];
    check(s.layer == 1 && pressed(s, SCInputX) == SCTargetSteam, @"one before it gone, it is still the same one that is being edited");
    [s removeLayer:1 ofSet:0];
    check(s.layer == -1 && pressed(s, SCInputX) == SCTargetX, @"itself gone, it is the set");
    check([s addLayerTo:1 like:-1 name:nil] == -1 && [s addLayerTo:-1 like:-1 name:nil] == -1, @"a set that is not there has no layers");
    while ([s addLayerTo:0 like:-1 name:nil] >= 0) {}
    check(s.profile->sets[0]->layerCount == SC_MAX_LAYERS, @"there can be %d in a set", s.profile->sets[0]->layerCount);
}

static void testSides(void) {
    SCTweakSettings *s = settingsFrom(@"mapL4 = a\nmapR4 = b\nleftPad = joystick\nlayer1.mapL4 = x\nset2.mapL4 = y");
    [s swapSidesOf:SCSourceButtons];
    check(pressed(s, SCInputL4) == SCTargetB && pressed(s, SCInputR4) == SCTargetA, @"the buttons of both sides change places");
    check([s editSet:0 layer:0] && pressed(s, SCInputR4) == SCTargetX && pressed(s, SCInputL4) == SCTargetB, @"also in the layers of the set");
    check([s editSet:1 layer:-1] && pressed(s, SCInputL4) == SCTargetY, @"not in another set");
    [s editSet:0 layer:0];
    [s swapSidesOf:SCSourceRightPad];
    check(s.layout->behavior[SCSourceRightPad] == SCBehaviorJoystick && s.layout->behavior[SCSourceLeftPad] == SCBehaviorAsJoystick, @"in a layer they do ...");
    check([s editSet:0 layer:-1] && s.layout->behavior[SCSourceLeftPad] == SCBehaviorJoystick, @"... without the set");
}

// "L4 long; R5 press": the controls that press the target in a set.
static NSString *pressing(SCTweakSettings *s, SCTarget target, int set) {
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    [s eachCommandInSet:set pressing:target do:^(SCInput input, int index, const SCCommand *command) {
        [found addObject:[NSString stringWithFormat:@"%s %s", SCInputKey(input) + 3, SCPressName((SCPressType)command->type)]];
    }];
    return [found componentsJoinedByString:@"; "];
}

static void testSwitches(void) {
    SCTweakSettings *s = [SCTweakSettings new];
    [s addSetLike:-1 name:nil];
    [s addSetLike:-1 name:nil];
    [s addLayerTo:0 like:-1 name:nil];
    SCTarget toFirst = SCTargetSet, toSecond = (SCTarget)(SCTargetSet + 1), hold = SCTargetHoldLayer;

    check([s addTarget:hold to:SCInputL4 type:SCPressRegular inSet:0] && [s addTarget:hold to:SCInputA type:SCPressRegular inSet:0], @"commands are added");
    check(pressed(s, SCInputL4) == hold, @"in place of a back button's own signal ...");
    check(commands(s, SCInputA).count == 2 && commands(s, SCInputA).commands[0].targets[0] == SCTargetA, @"... and beside anything else");
    check([pressing(s, hold, 0) isEqualToString:@"A press; L4 press"], @"and are found: %@", pressing(s, hold, 0));
    press(s, SCInputL5, SCTargetPaddleL5);
    check([s addTarget:hold to:SCInputL5 type:SCPressLong inSet:0] && commands(s, SCInputL5).count == 1, @"chosen or not, the default signal is the default");

    check([s addSwitchToSet:1 with:SCInputR5], @"one button changes to a set and back");
    check([pressing(s, toSecond, 0) isEqualToString:@"R5 press"] && [pressing(s, toFirst, 1) isEqualToString:@"R5 press"] && [pressing(s, toSecond, 2) isEqualToString:@"R5 press"],
          @"from every other set: %@ / %@ / %@", pressing(s, toSecond, 0), pressing(s, toFirst, 1), pressing(s, toSecond, 2));
    SCTweakSettings *before = [s copy];
    check([s addSwitchToSet:1 with:SCInputR5] && [s isEqualToSettings:before], @"it does so only once");
    check([s addSwitchToSet:1 with:SCInputView] && [pressing(s, toSecond, 0) isEqualToString:@"R5 press; View long"] && [pressing(s, toFirst, 1) isEqualToString:@"R5 press; View long"],
          @"a button that does something else takes a long press: %@", pressing(s, toSecond, 0));
    check([s addSwitchToSet:0 with:SCInputLGrip] && [pressing(s, toFirst, 0) isEqualToString:@""] && [pressing(s, toFirst, 1) isEqualToString:@"R5 press; LGrip press; View long"] &&
          [pressing(s, toFirst, 2) isEqualToString:@"LGrip press"], @"to the first one from the others: %@ / %@", pressing(s, toFirst, 1), pressing(s, toFirst, 2));
    [s editSet:2 layer:-1];
    [s setBehavior:SCBehaviorNone of:SCSourceRightPad];
    check([s addSwitchToSet:1 with:SCInputRPadTouch] && [pressing(s, toSecond, 0) containsString:@"RPadTouch"] && ![pressing(s, toSecond, 2) containsString:@"RPadTouch"], @"not where the control does nothing");
    for (int i = 0; i < SC_MAX_COMMANDS; i++) [s addTarget:SCTargetA to:SCInputRGrip type:SCPressLong inSet:2];
    before = [s copy];
    check(![s addTarget:SCTargetB to:SCInputRGrip type:SCPressRegular inSet:2] && ![s addSwitchToSet:1 with:SCInputRGrip] && [s isEqualToSettings:before], @"without room for it nothing changes at all");
    check([settingsFrom(s.configurationText) isEqualToSettings:s], @"all of it reads back the same");

    // A mode shift.
    s = settingsFrom(@"mapRPadClick = b");
    int shift = [s addModeShiftOf:SCSourceRightPad to:SCBehaviorButtonPad heldBy:SCInputR4];
    check(shift == 0 && s.layer == -1 && pressed(s, SCInputR4) == SCTargetHoldLayer && s.layout->behavior[SCSourceRightPad] == SCBehaviorAsJoystick, @"a mode shift is a layer that a button holds");
    check([s onlySourceOfLayer:shift inSet:0] == SCSourceRightPad && [s editSet:0 layer:shift] && s.layout->behavior[SCSourceRightPad] == SCBehaviorButtonPad &&
          pressed(s, SCInputRPadUp) == SCTargetY && commands(s, SCInputRPadClick).count == 0, @"in which one source does something else");
    [s editSet:0 layer:-1];
    for (int i = 0; i < SC_MAX_COMMANDS; i++) [s addTarget:SCTargetA to:SCInputL4 type:SCPressLong inSet:0];
    check([s addModeShiftOf:SCSourceLeftPad to:SCBehaviorButtonPad heldBy:SCInputL4] == -1 && s.profile->sets[0]->layerCount == 1, @"without room on the button there is none");
}

#pragma mark - The example file

// What stands after "# key = value   #" and on the lines that go on with it.
static NSString *commentOn(NSString *key, NSString *example) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSCharacterSet *blanks = [NSCharacterSet whitespaceCharacterSet];
    BOOL found = NO;
    for (NSString *line in [example componentsSeparatedByString:@"\n"]) {
        NSRange hash = line.length > 1 ? [line rangeOfString:@"#" options:0 range:NSMakeRange(1, line.length - 1)] : NSMakeRange(NSNotFound, 0);
        if (!found) {
            if (![line hasPrefix:[NSString stringWithFormat:@"# %@ =", key]]) continue;
            found = YES;
            if (hash.location != NSNotFound) [parts addObject:[[line substringFromIndex:hash.location + 1] stringByTrimmingCharactersInSet:blanks]];
        } else {
            NSString *before = hash.location == NSNotFound ? line : [line substringWithRange:NSMakeRange(1, hash.location - 1)];
            if (hash.location == NSNotFound || [before stringByTrimmingCharactersInSet:blanks].length) break;
            [parts addObject:[[line substringFromIndex:hash.location + 1] stringByTrimmingCharactersInSet:blanks]];
        }
    }
    return [parts componentsJoinedByString:@" "];
}

// SCTweak.conf.example shows every setting with its default as "# key = value".
static void testExample(void) {
    NSString *example = source(@"SCTweak.conf.example");
    check(example.length > 0, @"there is an example");
    NSMutableString *sources = [NSMutableString string];
    for (NSString *file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:@"src" error:nil]) {
        if ([file hasSuffix:@".m"]) [sources appendString:source([@"src/" stringByAppendingString:file])];
    }
    NSRegularExpression *shown = [NSRegularExpression regularExpressionWithPattern:@"^# ([A-Za-z0-9]+) =(?: ([^#\n]*))?" options:NSRegularExpressionAnchorsMatchLines error:nil];
    NSMutableDictionary<NSString *, NSString *> *defaults = [NSMutableDictionary dictionary];
    for (NSTextCheckingResult *match in [shown matchesInString:example options:0 range:NSMakeRange(0, example.length)]) {
        NSString *key = [example substringWithRange:[match rangeAtIndex:1]];
        NSRange found = [match rangeAtIndex:2];
        check(!defaults[key], @"the example lists %@ once", key);
        defaults[key] = found.location == NSNotFound ? @"" : [[example substringWithRange:found] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    }

    SCTweakSettings *plain = [SCTweakSettings new];
    NSMutableString *all = [NSMutableString string];
    for (NSString *key in defaults) {
        SCOption *option = [SCTweakSettings optionForKey:key];
        if (option) check([option.defaultValue isEqualToString:defaults[key]], @"the default of %@ is %@, not %@", key, option.defaultValue, defaults[key]);
        if (option || SCProfileOwnsKey(key.UTF8String)) [all appendFormat:@"%@ = %@\n", key, defaults[key]];
        else check([sources containsString:[NSString stringWithFormat:@"@\"%@\"", key]], @"the tweak has a setting %@", key);
    }
    check([settingsFrom(all) isEqualToSettings:plain], @"what the example shows are the defaults: %@", settingsFrom(all).configurationText);

    // What it says can be chosen is what the editor lets one choose.
    int lists = 0, ranges = 0;
    for (SCOptionSection *section in [SCTweakSettings optionSections]) {
        for (SCOption *option in section.options) {
            NSString *said = commentOn(option.key, example);
            if (option.kind == SCOptionNumber) {
                NSString *range = [NSString stringWithFormat:@"%g..%g", option.lowest, option.highest];
                check([said hasPrefix:range], @"the example says that %@ is %@: %@", option.key, range, said);
                check(option.lowest <= option.minimum && option.maximum <= option.highest, @"the slider of %@ stays within that", option.key);
                ranges++;
            } else if (option.kind == SCOptionChoice) {
                // "a | b | c", or, where there are too many, words up to a bracket.
                NSMutableArray<NSString *> *listed = [NSMutableArray array];
                if ([said containsString:@" | "]) {
                    for (NSString *part in [said componentsSeparatedByString:@" | "]) {
                        [listed addObject:[part componentsSeparatedByString:@" "].firstObject];
                        if ([part containsString:@" "]) break;
                    }
                } else if ([said containsString:@": "]) {
                    for (NSString *choice in option.choices) if ([said containsString:[choice stringByAppendingString:@": "]]) [listed addObject:choice];
                    check([said componentsSeparatedByString:@": "].count == option.choices.count + 1, @"%@: every choice is explained: %@", option.key, said);
                } else {
                    NSString *names = [said componentsSeparatedByString:@" ("].firstObject;
                    [listed addObjectsFromArray:[names componentsSeparatedByString:@" "]];
                }
                check([[NSSet setWithArray:listed] isEqualToSet:[NSSet setWithArray:option.choices]], @"%@: the example lists %@, the editor offers %@",
                      option.key, [listed componentsJoinedByString:@" "], [option.choices componentsJoinedByString:@" "]);
                lists++;
            }
        }
    }
    check(lists >= 4 && ranges >= 4, @"%d lists and %d ranges were compared", lists, ranges);

    // And it leaves nothing out.
    for (int i = 0; i < SCSourceCount; i++) check(i == SCSourceButtons || defaults[@(SCSourceKey((SCSource)i))], @"the example shows %s", SCSourceKey((SCSource)i));
    for (int i = 0; i < SCInputCount; i++) check(defaults[@(SCInputKey((SCInput)i))] != nil, @"the example shows %s", SCInputKey((SCInput)i));
    for (SCOptionSection *section in [SCTweakSettings optionSections]) for (SCOption *option in section.options) check(defaults[option.key] != nil, @"the example shows %@", option.key);
    for (int i = 0; i < SCSettingCount; i++) {
        const SCSettingInfo *info = SCSettingInfoFor((SCSettingID)i);
        NSString *pattern = [NSString stringWithFormat:@"(?m)^#    ([A-Za-z]+, )?%s\\b", info->key];
        check([example rangeOfString:pattern options:NSRegularExpressionSearch].location != NSNotFound, @"the example explains %s", info->key);
        for (int c = 0; c < info->choiceCount; c++) {
            check([example rangeOfString:[NSString stringWithFormat:@"\\b%s\\b", info->choices[c]] options:NSRegularExpressionSearch].location != NSNotFound, @"and names %s = %s", info->key, info->choices[c]);
        }
    }
    for (int i = 1; i < SCTargetLStickUp; i++) check([example containsString:@(SCTargetName((SCTarget)i))], @"the example names the target %s", SCTargetName((SCTarget)i));
    NSRegularExpression *read = [NSRegularExpression regularExpressionWithPattern:@"(?:SCConfig(?:String|Double|Integer|Bool)|configToken|limitedSetting)\\(@\"([A-Za-z0-9]+)\"" options:0 error:nil];
    for (NSTextCheckingResult *match in [read matchesInString:sources options:0 range:NSMakeRange(0, sources.length)]) {
        NSString *key = [sources substringWithRange:[match rangeAtIndex:1]];
        check(defaults[key] || [example containsString:[@"#    " stringByAppendingString:key]], @"the example shows %@", key);
    }
    // The commands it gives as examples are right.
    NSRegularExpression *given = [NSRegularExpression regularExpressionWithPattern:@"^#    (map[A-Z][A-Za-z0-9]* = .*?)   " options:NSRegularExpressionAnchorsMatchLines error:nil];
    NSArray<NSTextCheckingResult *> *shows = [given matchesInString:example options:0 range:NSMakeRange(0, example.length)];
    check(shows.count >= 8, @"the example gives examples of commands (%lu)", (unsigned long)shows.count);
    for (NSTextCheckingResult *match in shows) settingsFrom([example substringWithRange:[match rangeAtIndex:1]]);

    // And so are the sets and layers it makes, taken together.
    NSRange from = [example rangeOfString:@"Several sets of controls"], to = [example rangeOfString:@"What earlier versions called it"];
    check(from.location != NSNotFound && to.location != NSNotFound && from.location < to.location, @"the example has a part about sets");
    NSString *part = [example substringWithRange:NSMakeRange(from.location, to.location - from.location)];
    NSRegularExpression *line = [NSRegularExpression regularExpressionWithPattern:@"^#    ([A-Za-z0-9.]+ = .*?)   " options:NSRegularExpressionAnchorsMatchLines error:nil];
    NSMutableString *sets = [NSMutableString string];
    for (NSTextCheckingResult *match in [line matchesInString:part options:0 range:NSMakeRange(0, part.length)]) [sets appendFormat:@"%@\n", [part substringWithRange:[match rangeAtIndex:1]]];
    SCTweakSettings *s = settingsFrom(sets);
    const SCProfile *profile = s.profile;
    check(profile->setCount == 2 && !strcmp(profile->sets[0]->name, "On Foot") && !strcmp(profile->sets[1]->name, "Driving"), @"two sets with names:\n%@", sets);
    check(profile->setCount == 2 && profile->sets[0]->layerCount == 1 && !strcmp(profile->sets[0]->layers[0]->name, "Aiming") && profile->sets[1]->layerCount == 1 &&
          !strcmp(profile->sets[1]->layers[0]->name, "Handbrake"), @"each with a layer");
    check([pressing(s, (SCTarget)(SCTargetSet + 1), 0) isEqualToString:@"View long"] && [pressing(s, SCTargetSet, 1) isEqualToString:@"View long"] &&
          [pressing(s, SCTargetHoldLayer, 0) isEqualToString:@"LTSoft press"] && [pressing(s, SCTargetAddLayer, 1) isEqualToString:@"R4 press"], @"and with the buttons that change between them");
    check([s editSet:1 layer:0] && pressed(s, SCInputR4) == SCTargetRemoveLayer && commands(s, SCInputA).count == 0 && s.layout->behavior[SCSourceGyro] == SCBehaviorGyroTilt, @"it does what it says");
}

#pragma mark - Names on the screen

static void known(NSString *name, NSString *what) { check(name.length && ![name containsString:@"?"] && ![name containsString:@"null"], @"%@ has a name (%@)", what, name); }

static void unique(NSArray<NSString *> *names, NSString *what) { check([NSSet setWithArray:names].count == names.count, @"%@: no name twice: %@", what, [names componentsJoinedByString:@", "]); }

static void testTitles(void) {
    NSMutableArray<NSString *> *sourceNames = [NSMutableArray array];
    for (int i = 0; i < SCSourceCount; i++) {
        SCSource source = (SCSource)i;
        NSString *key = @(SCSourceKey(source)) ?: @"";
        known(SCSourceTitle(source), key);
        [sourceNames addObject:SCSourceTitle(source)];

        SCBehavior behaviors[SCBehaviorCount];
        int count = SCSourceBehaviors(source, behaviors, SCBehaviorCount);
        NSMutableArray<NSString *> *behaviorNames = [NSMutableArray array];
        for (int b = 0; b < count; b++) {
            known(SCBehaviorTitle(source, behaviors[b]), [NSString stringWithFormat:@"%@ = %s", key, SCBehaviorName(behaviors[b])]);
            known(SCBehaviorDetail(source, behaviors[b]), [NSString stringWithFormat:@"the explanation of %@ = %s", key, SCBehaviorName(behaviors[b])]);
            [behaviorNames addObject:SCBehaviorTitle(source, behaviors[b])];
            NSMutableArray<NSString *> *inputNames = [NSMutableArray array];
            for (int input = 0; input < SCInputCount; input++) {
                if (SCInputSource((SCInput)input) == source && SCInputExists((SCInput)input, behaviors[b])) [inputNames addObject:SCInputTitle((SCInput)input)];
            }
            unique(inputNames, [NSString stringWithFormat:@"the inputs of %@ = %s", key, SCBehaviorName(behaviors[b])]);
        }
        unique(behaviorNames, [@"the behaviors of " stringByAppendingString:key]);

        NSCountedSet<NSNumber *> *grouped = [NSCountedSet set];
        for (SCSettingGroup *group in SCSettingGroups(source)) {
            check(group.title.length && group.settings.count, @"%@: a group has a title and settings", key);
            for (NSNumber *setting in group.settings) [grouped addObject:setting];
        }
        for (int s = 0; s < SCSettingCount; s++) {
            SCSettingID setting = (SCSettingID)s;
            const SCSettingInfo *info = SCSettingInfoFor(setting);
            NSString *what = [NSString stringWithFormat:@"%@%s", key, info->key];
            BOOL has = SCSourceHasSetting(source, setting);
            check([grouped countForObject:@(s)] == (has ? 1 : 0), @"%@ is on the screen %lu times", what, (unsigned long)[grouped countForObject:@(s)]);
            if (!has) continue;
            known(SCSettingTitle(source, setting), what);
            check(SCSettingDetail(source, setting) == nil || SCSettingDetail(source, setting).length > 0, @"%@: an explanation says something", what);
            known(SCSettingValueText(setting, SCSettingDefault(source, setting)), [what stringByAppendingString:@"'s default"]);
            if (info->type != SCSettingIsChoice) continue;
            int choices = SCSettingChoiceCount(source, setting), explained = 0;
            NSMutableArray<NSString *> *choiceNames = [NSMutableArray array];
            for (int c = 0; c < choices; c++) {
                known(SCSettingChoiceTitle(setting, c), [NSString stringWithFormat:@"%@ = %s", what, info->choices[c]]);
                [choiceNames addObject:SCSettingChoiceTitle(setting, c)];
                explained += SCSettingChoiceDetail(setting, c) != nil;
            }
            unique(choiceNames, what);
            check(explained == 0 || explained == choices, @"%@: either every choice is explained or none (%d of %d)", what, explained, choices);
            check(SCSettingDefault(source, setting) < choices, @"%@: the default is offered", what);
        }
    }
    unique(sourceNames, @"the sources");
    SCTweakSettings *s = settingsFrom(@"set2 = 驾驶\nset2.layer1 = 瞄准\nset2.layer2 = -");
    NSMutableArray<NSString *> *controlNames = [NSMutableArray array];
    for (int i = 0; i < SCInputCount; i++) {
        NSString *key = @(SCInputKey((SCInput)i)) ?: @"";
        known(SCInputTitle((SCInput)i), key);
        known(SCControlTitle((SCInput)i), key);
        [controlNames addObject:SCControlTitle((SCInput)i)];
        SCSource source = SCInputSource((SCInput)i);
        SCBehavior behaviors[SCBehaviorCount];
        for (int b = SCSourceBehaviors(source, behaviors, SCBehaviorCount) - 1; b >= 0; b--) {
            SCLayoutSetBehavior(s.layout, source, behaviors[b]);
            NSString *detail = SCInputDetail((SCInput)i, s.layout);
            if (detail) known(detail, [@"the explanation of " stringByAppendingString:key]);
        }
    }
    unique(controlNames, @"the controls, each by itself");
    const SCProfile *profile = s.profile;
    for (int named = 0; named < 2; named++) {
        NSMutableArray<NSString *> *targetNames = [NSMutableArray array];
        for (int i = 0; i < SCTargetCount; i++) {
            NSString *title = SCTargetTitle((SCTarget)i, named ? profile : NULL, 1);
            known(title, @(SCTargetName((SCTarget)i)) ?: @"");
            if (i < SCTargetSet) known(SCTargetShortTitle((SCTarget)i), @(SCTargetName((SCTarget)i)) ?: @"");
            [targetNames addObject:title];
        }
        unique(targetNames, @"the targets");
    }
    NSString *(^switches)(int, const SCProfile *) = ^(int target, const SCProfile *of) { return SCTargetTitle((SCTarget)target, of, 1); };
    check([SCSetTitle(profile, 0) isEqualToString:SCText(@"默认", @"Default")] && [SCSetTitle(profile, 1) isEqualToString:@"驾驶"] && [SCSetTitle(NULL, 0) isEqualToString:SCText(@"动作集 1", @"Action Set 1")] &&
          [SCSetTitle(profile, 2) isEqualToString:SCText(@"动作集 3", @"Action Set 3")], @"sets go by their names, and by their numbers without one");
    check([SCLayerTitle(profile, 1, 0) isEqualToString:@"瞄准"] && [SCLayerTitle(profile, 1, 1) isEqualToString:SCText(@"动作层 2", @"Layer 2")], @"and so do layers");
    check([switches(SCTargetSet + 1, profile) isEqualToString:SCText(@"换到动作集“驾驶”", @"Change to Action Set “驾驶”")] &&
          [switches(SCTargetSet, profile) isEqualToString:SCText(@"换到动作集“默认”", @"Change to Action Set “Default”")] &&
          [switches(SCTargetSet + 1, NULL) isEqualToString:SCText(@"换到动作集 2", @"Change to Action Set 2")], @"changing to one: %@, %@", switches(SCTargetSet + 1, profile), switches(SCTargetSet, profile));
    check([switches(SCTargetHoldLayer, profile) isEqualToString:SCText(@"按住时用动作层“瞄准”", @"Hold Layer “瞄准”")] &&
          [switches(SCTargetAddLayer + 1, profile) isEqualToString:SCText(@"打开动作层 2", @"Add Layer 2")] &&
          [switches(SCTargetRemoveLayer, NULL) isEqualToString:SCText(@"关闭动作层 1", @"Remove Layer 1")], @"and the layers: %@, %@", switches(SCTargetHoldLayer, profile), switches(SCTargetAddLayer + 1, profile));
    for (int i = 0; i < SCPressTypeCount; i++) {
        known(SCPressTitle((SCPressType)i), @(SCPressName((SCPressType)i)) ?: @"");
        known(SCPressDetail((SCPressType)i), @(SCPressName((SCPressType)i)) ?: @"");
    }
    for (int i = 0; i < SCHapticLevelCount; i++) known(SCHapticLevelTitle((SCHapticLevel)i), @"a haptic level");

    SCCommand command = SCCommandMake(SCInputA, SCPressLong);
    command.targets[command.targetCount++] = SCTargetA;
    command.targets[command.targetCount++] = SCTargetDpadUp;
    NSString *presses = SCText(@"A + 十字键 上", @"A + D-Pad Up");
    check([SCCommandTitle(&command, profile, 0) isEqualToString:presses], @"a command is called what it presses: %@", SCCommandTitle(&command, profile, 0));
    check([SCCommandNotes(SCInputA, &command, profile, 0) isEqualToString:SCText(@"长按 400 毫秒", @"Long Press 400 ms")], @"with what is special about it: %@", SCCommandNotes(SCInputA, &command, profile, 0));
    snprintf(command.name, SC_NAME_BYTES, "%s", "跳");
    check([SCCommandTitle(&command, profile, 0) isEqualToString:@"跳"] && [SCCommandNotes(SCInputA, &command, profile, 0) containsString:presses], @"or what the player calls it");
    command = SCCommandMake(SCInputA, SCPressChord);
    command.partner = SCInputRPadTouch;
    check([SCCommandNotes(SCInputA, &command, profile, 0) isEqualToString:SCText(@"按住 触摸右触控板 时", @"With Right Trackpad Touch Held")], @"a chord says what has to be held: %@", SCCommandNotes(SCInputA, &command, profile, 0));

    // What the gyro is switched on with.
    int buttons = SCHoldMask(SCInputL4) | SCHoldMask(SCInputRPadClick);
    check([SCSettingValueText(SCSetGyroButtons, buttons) isEqualToString:SCText(@"L4、按下右触控板", @"L4, Right Trackpad Click")], @"a choice of controls: %@", SCSettingValueText(SCSetGyroButtons, buttons));
    known(SCSettingValueText(SCSetGyroButtons, 0), @"no controls");
    check([SCSettingValueText(SCSetGyroDeadZone, 15) hasPrefix:@"1.5"], @"tenths: %@", SCSettingValueText(SCSetGyroDeadZone, 15));
}

#pragma mark - A layout from Steam

static void testSteamLayout(void) {
    char problem[200] = "";
    SCSteamLayout *found = SCSteamLayoutRead(kSteamLayout.UTF8String, "schinese", problem, sizeof(problem));
    check(found != NULL, @"the layout for the tests can be read: %s", problem);
    if (!found) return;
    SCTweakSettings *s = settingsFrom(@"rumble = 0\nmapL4 = x\nset2 = -\nset2.mapA = y\nset2.layer1 = -");
    [s editSet:1 layer:0];
    check(!s.startsOver, @"these settings were only added to");
    check([s useProfile:found->profile] && SCProfileEqual(s.profile, found->profile), @"it takes the place of what the controls do");
    check(s.startsOver && ![[s copy] startsOver], @"other sets altogether: whoever uses these settings is told");
    check(s.set == 0 && s.layer == -1 && !memcmp(s.layout, &found->profile->sets[0]->layout, sizeof(SCLayout)), @"and its first set is the one to edit");
    check([[s valueOfOption:@"rumble"] isEqualToString:@"0"], @"the options stay");
    check(s.profile->setCount == 2 && s.profile->sets[0]->layerCount == 1 && !strcmp(s.profile->sets[0]->name, "步行") && !strcmp(s.profile->sets[0]->layers[0]->name, "瞄准"), @"the sets and layers have their names");
    press(s, SCInputA, SCTargetLB);
    check(!SCProfileEqual(s.profile, found->profile), @"it is a copy");
    check([settingsFrom(s.configurationText) isEqualToSettings:s], @"all of it can be written: %@", s.configurationText);

    // Every kind there is.
    bool kinds[SCSteamNoteKindCount] = { false };
    for (int i = 0; i < found->noteCount; i++) kinds[found->notes[i].kind] = true;
    for (int kind = 0; kind < SCSteamNoteKindCount; kind++) check(kinds[kind], @"the layout for the tests has a note of the kind %d", kind);
    SCSteamLayoutFree(found);
}

static NSString *noteText(SCSteamNoteKind kind, const char *text) {
    SCSteamNote note = { .kind = kind, .set = 0, .layer = -1, .source = SCSourceCount, .input = SCInputCount };
    snprintf(note.text, sizeof(note.text), "%s", text);
    return SCSteamNoteText(&note);
}

static void testSteamTitles(void) {
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (int kind = 0; kind < SCSteamNoteKindCount; kind++) {
        for (NSString *text in kind == SCSteamTooMany ? @[@"set", @"layer", @"command", @"button"] : kind == SCSteamMissing ? @[@"set", @"layer", @"dpad"] : @[@""]) {
            SCSteamNote note = { .kind = (SCSteamNoteKind)kind, .set = 0, .layer = -1, .source = SCSourceCount, .input = SCInputCount };
            snprintf(note.text, sizeof(note.text), "%s", text.UTF8String);
            NSString *title = SCSteamNoteTitle(&note);
            known(title, [NSString stringWithFormat:@"the note %d \"%@\"", kind, text]);
            if (kind != SCSteamStickMouse) [titles addObject:title];      // (the same as for a pad)
            check(SCSteamNotePlace(&note) == nil, @"a note about nothing in particular has no place");
            note.source = SCSourceGyro;
            check([SCSteamNotePlace(&note) isEqualToString:SCSourceTitle(SCSourceGyro)], @"its place is the source");
            note.source = SCSourceRightPad;
            note.input = SCInputRPadClick;
            check([SCSteamNotePlace(&note) isEqualToString:SCControlTitle(SCInputRPadClick)], @"or the input, by a name that says all of it");
        }
    }
    unique(titles, @"what is said about a layout from Steam");
    SCSteamNote uses = { .kind = SCSteamMissing, .source = SCSourceButtons, .input = SCInputA, .text = "layer" }, is = { .kind = SCSteamMissing, .source = SCSourceCount, .input = SCInputCount, .text = "layer" };
    check(![SCSteamNoteTitle(&uses) isEqualToString:SCSteamNoteTitle(&is)], @"a button that uses a layer that is not there is something else than a layer without a set");
    check(noteText(SCSteamMenu, "") == nil && noteText(SCSteamTooMany, "set") == nil && noteText(SCSteamMissing, "layer") == nil, @"nothing is said twice");
    check([noteText(SCSteamUnknown, "hologram") isEqualToString:@"hologram"], @"what the file calls it");
    check([noteText(SCSteamMissing, "dpad") isEqualToString:SCSourceTitle(SCSourceDpad)] &&
          [noteText(SCSteamModeShift, "right_trackpad, button_diamond") isEqualToString:SCText(@"右触控板、ABXY", @"Right Trackpad, ABXY")], @"or a better name for a part: %@", noteText(SCSteamModeShift, "right_trackpad, button_diamond"));
    check([noteText(SCSteamKey, "W, Space, Left Shift, Left Arrow, Keypad 8, …") isEqualToString:SCText(@"W、空格、左 Shift、←、小键盘 8、…", @"W, Space, Left Shift, ←, Keypad 8, …")], @"keys: %@", noteText(SCSteamKey, "W, Space, Left Shift, Left Arrow, Keypad 8, …"));
    check([noteText(SCSteamMouseButton, "Left, Scroll Up") isEqualToString:SCText(@"左键、滚轮向上", @"Left, Wheel Up")], @"the mouse: %@", noteText(SCSteamMouseButton, "Left, Scroll Up"));
    check([noteText(SCSteamFunction, "Ts N, Ts Hover, Set Led, Warp Drive") isEqualToString:SCText(@"触摸屏模式、手柄灯光、Warp Drive", @"Touchscreen Mode, Controller Light, Warp Drive")], @"functions, no name twice: %@", noteText(SCSteamFunction, "Ts N, Ts Hover, Set Led, Warp Drive"));
}

#pragma mark - Languages

static BOOL hasChinese(NSString *text) { return [text rangeOfString:@"[\\u3000-\\u303f\\u4e00-\\u9fff\\uff00-\\uffef]" options:NSRegularExpressionSearch].location != NSNotFound; }

// Goes through a source file and calls back for every text in it: which half of an SCText(…)
// it is in, 0 for the Chinese, 1 for the English, or -1 for a text outside of one.
static void eachText(NSString *code, void (^found)(NSString *text, int half, NSUInteger line)) {
    NSUInteger length = code.length, line = 1;
    NSInteger depth = 0, opened = -1;       // brackets now, and where the SCText( began
    int half = -1;
    for (NSUInteger i = 0; i < length; i++) {
        unichar c = [code characterAtIndex:i], next = i + 1 < length ? [code characterAtIndex:i + 1] : 0;
        if (c == '\n') { line++; continue; }
        if (c == '/' && next == '/') {
            while (i + 1 < length && [code characterAtIndex:i + 1] != '\n') i++;
        } else if (c == '/' && next == '*') {
            for (i += 2; i + 1 < length && !([code characterAtIndex:i] == '*' && [code characterAtIndex:i + 1] == '/'); i++) line += [code characterAtIndex:i] == '\n';
            i++;
        } else if (c == '\'') {
            i += next == '\\' ? 3 : 2;
        } else if (c == '"') {
            NSUInteger begin = i + 1;
            for (i++; i < length && [code characterAtIndex:i] != '"'; i++) if ([code characterAtIndex:i] == '\\') i++;
            found([code substringWithRange:NSMakeRange(begin, i - begin)], half, line);
        } else if (c == '(' || c == '[' || c == '{') {
            if (half < 0 && c == '(' && i >= 6 && [[code substringWithRange:NSMakeRange(i - 6, 6)] isEqualToString:@"SCText"]) {
                opened = depth;
                half = 0;
            }
            depth++;
        } else if (c == ')' || c == ']' || c == '}') {
            depth--;
            if (half >= 0 && depth == opened) half = -1;
        } else if (c == ',' && half == 0 && depth == opened + 1) {
            half = 1;
        }
    }
    check(depth == 0 && half == -1, @"the brackets of a source file match");
}

static void testLanguages(void) {
    SCLanguageChoose(@"zh");
    check(SCLanguageNow() == SCLanguageChinese && [SCText(@"好", @"OK") isEqualToString:@"好"], @"language = zh is Chinese");
    SCLanguageChoose(@"EN");
    check(SCLanguageNow() == SCLanguageEnglish && [SCText(@"好", @"OK") isEqualToString:@"OK"], @"language = en is English");
    SCLanguage systems = [[NSLocale preferredLanguages].firstObject hasPrefix:@"zh"] ? SCLanguageChinese : SCLanguageEnglish;
    for (NSString *other in @[@"auto", @"", @"klingon"]) {
        SCLanguageChoose(@"zh");
        SCLanguageChoose(other);
        check(SCLanguageNow() == systems, @"language = %@ is the system's", other);
    }
    SCTweakSettings *s = [SCTweakSettings new];
    check([[s valueOfOption:@"language"] isEqualToString:@"auto"], @"language = auto by default");
    [s setOption:@"language" value:@"en"];
    check([[settingsFrom(s.configurationText) valueOfOption:@"language"] isEqualToString:@"en"], @"and what was chosen is written: %@", s.configurationText);

    // In whatever language the app is, the choice is to be found.
    inEveryLanguage(^{
        SCOption *option = [SCTweakSettings optionForKey:@"language"];
        check([option.title containsString:@"语言"] && [option.title containsString:@"Language"], @"the choice of the language is readable in both: %@", option.title);
        check([[option titleForValue:@"zh"] isEqualToString:@"中文"] && [[option titleForValue:@"en"] isEqualToString:@"English"], @"and each is called what it calls itself");
    });

    // Every text there is on the screen is there in both.
    NSMutableArray<NSString *> *files = [NSMutableArray arrayWithObjects:@"src/SCOverlay.m", nil];
    for (NSString *folder in @[@"Editor", @"TestApp"]) {
        for (NSString *file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder error:nil]) {
            if ([file hasSuffix:@".m"]) [files addObject:[folder stringByAppendingPathComponent:file]];
        }
    }
    __block int texts = 0;
    NSSet<NSString *> *both = [NSSet setWithObjects:@"中文", @"Language 语言", nil];
    for (NSString *file in files) {
        eachText(source(file), ^(NSString *text, int half, NSUInteger line) {
            texts += half == 0;
            if ([both containsObject:text]) return;
            if (half == 0) check(hasChinese(text) || [text rangeOfString:@"[A-Za-z]{4}" options:NSRegularExpressionSearch].location == NSNotFound, @"%@:%lu: not Chinese: %@", file, (unsigned long)line, text);
            else check(!hasChinese(text), @"%@:%lu: %@: %@", file, (unsigned long)line, half ? @"Chinese among the English" : @"in Chinese only", text);
        });
    }
    check(files.count > 8 && texts > 300, @"%d texts in %lu files were looked at", texts, (unsigned long)files.count);
}

#pragma mark - The configured dylib

static BOOL hasLoadCommand(NSData *data, uint32_t wanted) {
    const struct mach_header_64 *h = data.bytes;
    if (data.length < sizeof(*h) || h->magic != MH_MAGIC_64) return NO;
    const uint8_t *p = (const uint8_t *)data.bytes + sizeof(*h);
    for (uint32_t i = 0; i < h->ncmds; i++) {
        const struct load_command *c = (const struct load_command *)p;
        if (c->cmd == wanted) return YES;
        p += c->cmdsize;
    }
    return NO;
}

static int lastStatus;
static NSString *run(NSString *tool, NSArray<NSString *> *arguments) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:tool];
    task.arguments = arguments;
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe; task.standardError = pipe;
    if (![task launchAndReturnError:nil]) { lastStatus = -1; return @"(could not run)"; }
    NSData *out = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    lastStatus = task.terminationStatus;
    return [[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] ?: @"";
}

static NSUInteger occurrences(NSData *data, NSData *needle) {
    NSUInteger n = 0;
    NSRange search = NSMakeRange(0, data.length);
    while (search.length >= needle.length) {
        NSRange hit = [data rangeOfData:needle options:0 range:search];
        if (hit.location == NSNotFound) break;
        n++;
        search = NSMakeRange(hit.location + 1, data.length - hit.location - 1);
    }
    return n;
}

static void testDylib(NSData *template) {
    NSString *text = settingsFrom(@"mapL4 = a\nmapB = b | long(time=600): x\nidentity = dualsense").configurationText;
    NSData *magic = [NSData dataWithBytes:SC_EMBEDDED_MAGIC length:sizeof(SC_EMBEDDED_MAGIC) - 1];
    check(occurrences(template, magic) == 1, @"the tweak carries exactly one settings block");
    check([[SCDylibMaker settingsInDylib:template] isEqualToString:@""], @"a plain build has no settings in it");

    NSString *error = nil;
    NSData *made = [SCDylibMaker configuredDylibFromTemplate:template settings:text error:&error];
    check(made != nil, @"a configured copy is made (%@)", error);
    check([[SCDylibMaker settingsInDylib:made] isEqualToString:text], @"carrying exactly the settings text");

    // The copy carries no signature: one left in place would be stale for the changed page yet
    // pass LiveContainer's check, and iOS would kill the game.
    check(!hasLoadCommand(made, LC_CODE_SIGNATURE), @"the copy has no LC_CODE_SIGNATURE");
    check(hasLoadCommand(template, LC_CODE_SIGNATURE), @"(the template had one)");
    check(made.length < template.length, @"and is shorter by the signature");

    // Against the template without its signature, only the settings block differs.
    NSData *plainUnsigned = [SCDylibMaker configuredDylibFromTemplate:template settings:@"" error:&error];
    check(plainUnsigned.length == made.length, @"a plain unsigned copy has the same length");
    NSUInteger differing = 0, first = NSNotFound, last = 0;
    const uint8_t *a = plainUnsigned.bytes, *b = made.bytes;
    for (NSUInteger i = 0; i < MIN(plainUnsigned.length, made.length); i++) {
        if (a[i] != b[i]) { differing++; if (first == NSNotFound) first = i; last = i; }
    }
    NSUInteger blockStart = [template rangeOfData:magic options:0 range:NSMakeRange(0, template.length)].location;
    check(differing > 0 && first >= blockStart + magic.length && last < blockStart + SC_EMBEDDED_CAPACITY, @"and nothing outside the settings block differs between them");

    // Apple's own tools accept the result: codesign sees an unsigned file, can sign it, and
    // the signature then verifies; otool still reads the load commands.
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"settings-tests-made.dylib"];
    [made writeToFile:tmp atomically:YES];
    NSString *before = run(@"/usr/bin/codesign", @[@"-dv", tmp]);
    check([before containsString:@"not signed at all"], @"codesign sees no signature: %@", before);
    NSString *signing = run(@"/usr/bin/codesign", @[@"-f", @"-s", @"-", tmp]);
    NSString *verify = run(@"/usr/bin/codesign", @[@"-v", tmp]);
    check(lastStatus == 0 && verify.length == 0, @"it can be signed and verifies (%@%@)", signing, verify);
    NSData *signedAgain = [NSData dataWithContentsOfFile:tmp];
    check([[SCDylibMaker settingsInDylib:signedAgain] isEqualToString:text], @"and still carries the settings after signing");
    NSData *remadeSigned = [SCDylibMaker configuredDylibFromTemplate:signedAgain settings:@"mapL4 = x\n" error:&error];
    check(remadeSigned && !hasLoadCommand(remadeSigned, LC_CODE_SIGNATURE), @"a signed configured copy can be configured again");
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];

    NSData *remade = [SCDylibMaker configuredDylibFromTemplate:made settings:@"mapL4 = b\n" error:&error];
    check([[SCDylibMaker settingsInDylib:remade] isEqualToString:@"mapL4 = b\n"], @"a configured copy can be configured again, old text gone");
    NSData *cleared = [SCDylibMaker configuredDylibFromTemplate:made settings:@"" error:&error];
    check([cleared isEqualToData:plainUnsigned], @"empty settings give back the plain build, unsigned");

    error = nil;
    check([SCDylibMaker configuredDylibFromTemplate:template settings:@"a\0b" error:&error] == nil && [error containsString:SCText(@"零", @"null")],
          @"a zero character is refused with its own reason");
    NSString *tooLong = [@"" stringByPaddingToLength:[SCDylibMaker capacity] + 1 withString:@"x" startingAtIndex:0];
    check([SCDylibMaker configuredDylibFromTemplate:template settings:tooLong error:&error] == nil && error.length, @"settings that do not fit are refused with a reason");
    NSString *fits = [@"" stringByPaddingToLength:[SCDylibMaker capacity] withString:@"x" startingAtIndex:0];
    NSData *full = [SCDylibMaker configuredDylibFromTemplate:template settings:fits error:&error];
    check(full && [[SCDylibMaker settingsInDylib:full] isEqualToString:fits], @"settings that just fit are kept whole");

    error = nil;
    check([SCDylibMaker configuredDylibFromTemplate:[NSData dataWithBytes:"not a dylib" length:11] settings:text error:&error] == nil && error.length,
          @"a file without a settings block is refused");
    NSMutableData *twice = [template mutableCopy];
    [twice appendData:magic];
    [twice appendData:[NSMutableData dataWithLength:SC_EMBEDDED_CAPACITY]];
    error = nil;
    check([SCDylibMaker configuredDylibFromTemplate:twice settings:text error:&error] == nil && error.length, @"a file with two settings blocks is refused");
}

// Everything a layout can say fits into the block: every input with as many commands as it can
// have, each with a name of full length in letters that are written as three characters each.
static void testLargestLayoutFits(void) {
    SCTweakSettings *s = [SCTweakSettings new];
    NSUInteger ordinary = 0;
    for (int round = 0; round < 2; round++) {
        for (int i = 0; i < SCInputCount; i++) {
            SCCommandList list = { 0 };
            for (int c = 0; c < (round ? SC_MAX_COMMANDS : 2); c++) {
                SCCommand command = SCCommandMake((SCInput)i, (SCPressType)(c % SCPressTypeCount));
                for (int t = 0; t < (round ? SC_MAX_TARGETS : 2); t++) command.targets[command.targetCount++] = (uint8_t)(SCTargetLStickUp + t);
                memset(command.name, round ? '|' : 'n', round ? SC_NAME_BYTES - 1 : 12);
                command.startDelay = 1234;
                list.commands[list.count++] = command;
            }
            SCLayoutSetCommands(s.layout, (SCInput)i, &list);
        }
        if (!round) ordinary = [s.configurationText lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    }
    NSUInteger largest = [s.configurationText lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    check(ordinary < [SCDylibMaker capacity], @"two named commands on every input fit into a dylib (%lu bytes of %lu)", (unsigned long)ordinary, (unsigned long)[SCDylibMaker capacity]);
    check([settingsFrom(s.configurationText) isEqualToSettings:s], @"the largest layout there can be (%lu bytes) reads back the same", (unsigned long)largest);
}

#pragma mark - One process, two editors

// The Objective-C classes a binary defines.
static NSSet<NSString *> *classesIn(NSString *binary) {
    NSMutableSet<NSString *> *classes = [NSMutableSet set];
    for (NSString *line in [run(@"/usr/bin/nm", @[binary]) componentsSeparatedByString:@"\n"]) {
        NSRange mark = [line rangeOfString:@"_OBJC_CLASS_$_"];
        if (mark.location == NSNotFound || [line containsString:@" U "]) continue;
        [classes addObject:[line substringFromIndex:NSMaxRange(mark)]];
    }
    return classes;
}

// The test app can be started from LiveContainer with the tweak in it.
static void testClassNames(NSString *tweak, NSString *app) {
    NSSet<NSString *> *inTweak = classesIn(tweak), *inApp = classesIn(app);
    check([inTweak containsObject:@"SCTweakEditor"] && [inApp containsObject:@"SCEditor"], @"both contain the editor (%lu and %lu classes)",
          (unsigned long)inTweak.count, (unsigned long)inApp.count);
    NSMutableSet<NSString *> *both = [inTweak mutableCopy];
    [both intersectSet:inApp];
    check(both.count == 0, @"no class of the tweak has the name of one of the app's (Editor/SCEditorNames.h): %@", [both.allObjects componentsJoinedByString:@", "]);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *tweak = argc > 1 ? @(argv[1]) : @"build/ios/SCTweak.dylib";
        NSString *app = argc > 2 ? @(argv[2]) : @"build/ios/SCTestApp.app/SCTestApp";
        testOptions();
        inEveryLanguage(^{ testOptionsAreTheTweaks(); });
        testLayoutText();
        testOverBase();
        inEveryLanguage(^{ testTemplates(); });
        testKeptBetweenLaunches();
        testNames();
        testSets();
        testLayers();
        testSides();
        testSwitches();
        testExample();
        inEveryLanguage(^{ testTitles(); });
        testSteamLayout();
        inEveryLanguage(^{ testSteamTitles(); });
        testLanguages();
        testLargestLayoutFits();
        NSData *template = [NSData dataWithContentsOfFile:tweak];
        check(template.length > 100000, @"the template %@ can be read", tweak);
        if (template) testDylib(template);
        // Both get passed on. The debug symbols of a build name the folders of whoever made it.
        for (NSString *file in @[tweak, app]) {
            NSData *data = [NSData dataWithContentsOfFile:file];
            for (NSString *folder in @[@"/Users/", @"/var/folders/"]) {
                check(data && occurrences(data, [folder dataUsingEncoding:NSUTF8StringEncoding]) == 0, @"%@ says nothing about the Mac it was built on (%@)", file.lastPathComponent, folder);
            }
        }
        testClassNames(tweak, app);
        printf("%d checks, %d failed\n", gChecks, gFailed);
        return gFailed ? 1 : 0;
    }
}
