// Tests for the test app's settings model and for making a configured copy of the tweak,
// run on the Mac against the device build of the tweak.
//
//   make test        (needs build/ios/SCTweak.dylib, which make builds first)

#import <Foundation/Foundation.h>
#import <mach-o/loader.h>

#import "../TestApp/SCTweakSettings.h"
#import "../src/SCEmbeddedSettings.h"

static int gChecks, gFailed;

static void check(BOOL ok, NSString *what) {
    gChecks++;
    if (!ok) { gFailed++; printf("FAIL  %s\n", what.UTF8String); }
}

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

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *templatePath = argc > 1 ? @(argv[1]) : @"build/ios/SCTweak.dylib";
        NSData *template = [NSData dataWithContentsOfFile:templatePath];
        check(template.length > 100000, [NSString stringWithFormat:@"the template %@ can be read", templatePath]);
        if (!template) { printf("%d checks, %d failed\n", gChecks, gFailed); return 1; }

        // --- the model
        SCTweakSettings *s = [SCTweakSettings new];
        check([[s settingValueForKey:@"mapL4"] isEqualToString:@"paddle"], @"defaults match the tweak: mapL4 = paddle");
        check([[s settingValueForKey:@"rightPad"] isEqualToString:@"rightSwipe"], @"rightPad = rightSwipe");
        check([[s settingValueForKey:@"gyroStick"] isEqualToString:@"off"], @"gyroStick = off");
        check([[s settingValueForKey:@"padSwipeRadius"] isEqualToString:@"0.35"], @"padSwipeRadius = 0.35");
        NSString *empty = s.configurationText;
        check(![empty containsString:@"="], @"nothing changed: no settings written");

        check([s setSettingValue:@"A" forKey:@"mapl4"], @"keys and choices ignore case");
        check([[s settingValueForKey:@"mapL4"] isEqualToString:@"a"], @"and are stored as the tweak spells them");
        check(![s setSettingValue:@"jump" forKey:@"mapL4"], @"an unknown choice is refused");
        check(![s setSettingValue:@"paddle" forKey:@"mapLPadClick"], @"a pad click has no paddle");
        check([s setSettingValue:@"0.52" forKey:@"padSwipeRadius"], @"a number in range is taken");
        check([[s settingValueForKey:@"padSwipeRadius"] isEqualToString:@"0.5"], @"and snapped to its step (0.52 -> 0.5)");
        check(![s setSettingValue:@"3" forKey:@"padSwipeRadius"] && ![s setSettingValue:@"0,4" forKey:@"padSwipeRadius"], @"out of range or not a number is refused");
        check([s setSettingValue:@"yes" forKey:@"swapMenuView"] && [[s settingValueForKey:@"swapMenuView"] isEqualToString:@"1"], @"switches take yes/no");
        check([s setSettingValue:@"lb+rb" forKey:@"mapR5"], @"combinations offered in the list are taken");
        check([s setSettingValue:@"dpad" forKey:@"leftPad"] && ![s.configurationText containsString:@"leftPad"], @"choosing the default writes nothing");
        check(![s setSettingValue:@"1" forKey:@"nonsense"], @"unknown keys are refused");

        NSString *text = s.configurationText;
        check([text containsString:@"mapL4 = a\n"] && [text containsString:@"padSwipeRadius = 0.5\n"] &&
              [text containsString:@"swapMenuView = 1\n"] && [text containsString:@"mapR5 = lb+rb\n"],
              [@"the text lists the changes:\n" stringByAppendingString:text]);

        SCTweakSettings *again = [SCTweakSettings new];
        NSMutableArray *problems = [NSMutableArray array];
        [again applyConfigurationText:[text stringByAppendingString:@"bogus = 1\nmapR4 = jump\nnot a setting\n"] problems:problems];
        check([again.configurationText isEqualToString:text], @"the text reads back to the same settings");
        check(problems.count == 3, [NSString stringWithFormat:@"three problems reported: %@", problems]);
        [again resetToDefaults];
        [again applyConfigurationText:@"mapL4=b;rightPad=off" problems:nil];
        check([[again settingValueForKey:@"mapL4"] isEqualToString:@"b"] && [[again settingValueForKey:@"rightPad"] isEqualToString:@"off"], @"the short ; form works");

        NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:@"dev.sctweak.settings-tests"];
        [defaults removePersistentDomainForName:@"dev.sctweak.settings-tests"];
        [s saveToUserDefaults:defaults];
        SCTweakSettings *loaded = [SCTweakSettings new];
        [loaded loadFromUserDefaults:defaults];
        check([loaded.configurationText isEqualToString:text], @"settings survive a relaunch");
        [defaults removePersistentDomainForName:@"dev.sctweak.settings-tests"];

        // Every choice the app offers is a value the tweak accepts: the tweak's own sources
        // list them, and each must appear there as a string.
        NSString *core = [NSString stringWithContentsOfFile:@"src/SCCore.m" encoding:NSUTF8StringEncoding error:nil];
        NSString *gc = [NSString stringWithContentsOfFile:@"src/SCGameController.m" encoding:NSUTF8StringEncoding error:nil];
        NSString *motion = [NSString stringWithContentsOfFile:@"src/SCMotion.m" encoding:NSUTF8StringEncoding error:nil];
        NSString *haptics = [NSString stringWithContentsOfFile:@"src/SCHaptics.m" encoding:NSUTF8StringEncoding error:nil];
        NSString *sources = [NSString stringWithFormat:@"%@\n%@\n%@\n%@", core, gc, motion, haptics];
        for (SCSettingSection *section in [SCTweakSettings sections]) {
            for (SCSetting *setting in section.settings) {
                check([sources containsString:[NSString stringWithFormat:@"@\"%@\"", setting.key]],
                      [NSString stringWithFormat:@"the tweak reads %@", setting.key]);
                for (NSString *choice in setting.choices) {
                    for (NSString *part in [choice componentsSeparatedByString:@"+"]) {
                        NSString *lower = part.lowercaseString;
                        BOOL known = [sources containsString:[NSString stringWithFormat:@"@\"%@\"", part]] ||
                                     [sources containsString:[NSString stringWithFormat:@"@\"%@\"", lower]];
                        check(known, [NSString stringWithFormat:@"the tweak knows %@ = %@", setting.key, part]);
                    }
                }
            }
        }

        // --- the configured dylib
        NSData *magic = [NSData dataWithBytes:SC_EMBEDDED_MAGIC length:sizeof(SC_EMBEDDED_MAGIC) - 1];
        check(occurrences(template, magic) == 1, @"the tweak carries exactly one settings block");
        check([[SCTweakSettings settingsInDylib:template] isEqualToString:@""], @"a plain build has no settings in it");

        NSString *error = nil;
        NSData *made = [SCTweakSettings configuredDylibFromTemplate:template settings:text error:&error];
        check(made != nil, [NSString stringWithFormat:@"a configured copy is made (%@)", error]);
        check([[SCTweakSettings settingsInDylib:made] isEqualToString:text], @"carrying exactly the settings text");

        // The copy carries no signature: one left in place would be stale for the changed
        // page yet pass LiveContainer's check, and iOS would kill the game.
        check(!hasLoadCommand(made, LC_CODE_SIGNATURE), @"the copy has no LC_CODE_SIGNATURE");
        check(hasLoadCommand(template, LC_CODE_SIGNATURE), @"(the template had one)");
        check(made.length < template.length, @"and is shorter by the signature");

        // Against the template without its signature, only the settings block differs.
        NSData *plainUnsigned = [SCTweakSettings configuredDylibFromTemplate:template settings:@"" error:&error];
        check(plainUnsigned.length == made.length, @"a plain unsigned copy has the same length");
        NSUInteger differing = 0, first = NSNotFound, last = 0;
        const uint8_t *a = plainUnsigned.bytes, *b = made.bytes;
        for (NSUInteger i = 0; i < MIN(plainUnsigned.length, made.length); i++) {
            if (a[i] != b[i]) { differing++; if (first == NSNotFound) first = i; last = i; }
        }
        NSUInteger blockStart = [template rangeOfData:magic options:0 range:NSMakeRange(0, template.length)].location;
        check(differing > 0 && first >= blockStart + magic.length && last < blockStart + SC_EMBEDDED_CAPACITY,
              @"and nothing outside the settings block differs between them");

        // Apple's own tools accept the result: codesign sees an unsigned file, can sign it,
        // and the signature then verifies; otool still reads the load commands.
        NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"settings-tests-made.dylib"];
        [made writeToFile:tmp atomically:YES];
        NSString *before = run(@"/usr/bin/codesign", @[@"-dv", tmp]);
        check([before containsString:@"not signed at all"], [@"codesign sees no signature: " stringByAppendingString:before]);
        NSString *signing = run(@"/usr/bin/codesign", @[@"-f", @"-s", @"-", tmp]);
        NSString *verify = run(@"/usr/bin/codesign", @[@"-v", tmp]);
        check(lastStatus == 0 && verify.length == 0, [NSString stringWithFormat:@"it can be signed and verifies (%@%@)", signing, verify]);
        NSData *signedAgain = [NSData dataWithContentsOfFile:tmp];
        check([[SCTweakSettings settingsInDylib:signedAgain] isEqualToString:text], @"and still carries the settings after signing");
        NSData *remadeSigned = [SCTweakSettings configuredDylibFromTemplate:signedAgain settings:@"mapL4 = x\n" error:&error];
        check(remadeSigned && !hasLoadCommand(remadeSigned, LC_CODE_SIGNATURE), @"a signed configured copy can be configured again");
        [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];

        NSData *remade = [SCTweakSettings configuredDylibFromTemplate:made settings:@"mapL4 = b\n" error:&error];
        check([[SCTweakSettings settingsInDylib:remade] isEqualToString:@"mapL4 = b\n"], @"a configured copy can be configured again, old text gone");
        NSData *cleared = [SCTweakSettings configuredDylibFromTemplate:made settings:@"" error:&error];
        check([cleared isEqualToData:plainUnsigned], @"empty settings give back the plain build, unsigned");

        error = nil;
        check([SCTweakSettings configuredDylibFromTemplate:template settings:@"a\0b" error:&error] == nil && [error containsString:@"零"],
              @"a zero character is refused with its own reason");

        NSString *tooLong = [@"" stringByPaddingToLength:[SCTweakSettings capacity] + 1 withString:@"x" startingAtIndex:0];
        check([SCTweakSettings configuredDylibFromTemplate:template settings:tooLong error:&error] == nil && error.length,
              @"settings that do not fit are refused with a reason");
        NSString *fits = [@"" stringByPaddingToLength:[SCTweakSettings capacity] withString:@"x" startingAtIndex:0];
        NSData *full = [SCTweakSettings configuredDylibFromTemplate:template settings:fits error:&error];
        check(full && [[SCTweakSettings settingsInDylib:full] isEqualToString:fits], @"settings that just fit are kept whole");

        error = nil;
        check([SCTweakSettings configuredDylibFromTemplate:[NSData dataWithBytes:"not a dylib" length:11] settings:text error:&error] == nil && error.length,
              @"a file without a settings block is refused");
        NSMutableData *twice = [template mutableCopy];
        [twice appendData:magic];
        [twice appendData:[NSMutableData dataWithLength:SC_EMBEDDED_CAPACITY]];
        error = nil;
        check([SCTweakSettings configuredDylibFromTemplate:twice settings:text error:&error] == nil && error.length,
              @"a file with two settings blocks is refused");

        printf("%d checks, %d failed\n", gChecks, gFailed);
        return gFailed ? 1 : 0;
    }
}
