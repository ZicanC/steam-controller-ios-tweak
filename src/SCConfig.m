// SCConfig — see SCConfig.h.

#import "SCConfig.h"

#import <errno.h>
#import <math.h>
#import <os/lock.h>
#import <sys/stat.h>

#import "SCLog.h"

static NSString *const kConfigFileName = @"SCTweak.conf";
static NSString *const kEnvironmentPrefix = @"SCTWEAK_";
// A file that is not a config at all (binary, or another format) would otherwise fill the
// log with one warning per line. Applies to each kind of warning separately.
static const NSUInteger kMaxLineWarnings = 8;

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static NSDictionary<NSString *, NSString *> *gFileValues;        // lower-cased key -> text
static NSDictionary<NSString *, NSString *> *gFileNames;         // lower-cased key -> the key as written
static NSDictionary<NSString *, NSNumber *> *gFileLines;         // lower-cased key -> line number
static NSMutableDictionary<NSString *, NSString *> *gReport;     // lower-cased key -> "value (source)"
static NSMutableDictionary<NSString *, NSString *> *gReportNames; // lower-cased key -> the key as first asked for
static NSMutableSet<NSString *> *gAsked;                         // lower-cased keys some module read
static NSMutableSet<NSString *> *gWarned;                        // lower-cased keys already warned about
static NSString *gFilePath;                                      // the file in use, nil when there is none
static NSString *gEmbeddedText;                                  // settings built into the dylib
static NSDictionary<NSString *, NSString *> *gEmbeddedValues;    // lower-cased key -> text
static NSDictionary<NSString *, NSString *> *gEmbeddedNames;
static NSDictionary<NSString *, NSNumber *> *gEmbeddedLines;
static NSString *gLoadReport;

// What was changed in the floating menu inside this app.
static NSString *gAppIdentifier;
static NSDictionary<NSString *, NSString *> *gInGameValues, *gInGameNames;
static NSDictionary<NSString *, NSNumber *> *gInGameLines;
static NSArray<NSString *> *gInGameDirectories;                  // where its file may go, best first
static NSString *gInGamePath;                                    // where it is, nil when there is none
static NSString *gInGameToWrite;                                 // waiting to be written; empty = remove the file
static NSUInteger gInGameChanges;                                // counts the calls, to write only after the last

static NSString *trim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

// For quoting a piece of the file in the log.
static NSString *shortened(NSString *s) {
    if (s.length <= 80) return s;
    // Not in the middle of a character that takes two UTF-16 units.
    NSRange whole = [s rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 80)];
    return [[s substringWithRange:whole] stringByAppendingString:@"..."];
}

#pragma mark - Reading the file

static NSString *encodingName(NSStringEncoding encoding) {
    switch (encoding) {
        case NSUTF8StringEncoding: return @"UTF-8";
        case NSUTF16StringEncoding:
        case NSUTF16LittleEndianStringEncoding:
        case NSUTF16BigEndianStringEncoding: return @"UTF-16";
        case NSUTF32StringEncoding:
        case NSUTF32LittleEndianStringEncoding:
        case NSUTF32BigEndianStringEncoding: return @"UTF-32";
        case NSISOLatin1StringEncoding: return @"ISO Latin 1";
        case NSWindowsCP1252StringEncoding: return @"Windows-1252";
        case NSMacOSRomanStringEncoding: return @"Mac OS Roman";
        default: return [NSString stringWithFormat:@"encoding number %lu", (unsigned long)encoding];
    }
}

// Editors on the iPad do not all save UTF-8, and one byte that is not UTF-8 (an accented
// letter in a comment) must not throw the whole file away. So: UTF-8 first, then whatever
// the system recognises (this handles UTF-16 and UTF-32 with a byte-order mark), then
// UTF-16 without a mark, then ISO Latin 1, which accepts any bytes. Keys and values are
// ASCII, so the fallbacks can only garble comments.
static NSString *decode(NSData *data, NSString *path, NSString **how) {
    const uint8_t *bytes = data.bytes;
    NSUInteger length = data.length;
    // A UTF-16 file of plain ASCII text is also valid UTF-8 with a zero after every
    // letter; no text file has zero bytes in UTF-8, so their presence rules UTF-8 out.
    BOOL hasZeroBytes = length && memchr(bytes, 0, length) != NULL;
    NSCharacterSet *zero = [NSCharacterSet characterSetWithRange:NSMakeRange(0, 1)];

    if (!hasZeroBytes) {
        BOOL mark = length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF;
        NSData *body = mark ? [data subdataWithRange:NSMakeRange(3, length - 3)] : data;
        NSString *text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
        if (text) {
            *how = mark ? @"UTF-8 (it starts with a byte-order mark, which was skipped)" : @"UTF-8";
            return text;
        }
    }

    NSStringEncoding used = 0;
    NSString *text = [NSString stringWithContentsOfFile:path usedEncoding:&used error:nil];
    if (text && [text rangeOfCharacterFromSet:zero].location == NSNotFound) {
        *how = [NSString stringWithFormat:@"%@ (not UTF-8, but the system recognised it; saving it as UTF-8 is safer)", encodingName(used)];
        return text;
    }

    if (hasZeroBytes && length % 2 == 0) {
        NSUInteger zerosAtEven = 0, zerosAtOdd = 0;
        for (NSUInteger i = 0; i < length; i++) {
            if (bytes[i] == 0) (i % 2 ? zerosAtOdd++ : zerosAtEven++);
        }
        NSStringEncoding guess = zerosAtOdd >= zerosAtEven ? NSUTF16LittleEndianStringEncoding : NSUTF16BigEndianStringEncoding;
        text = [[NSString alloc] initWithData:data encoding:guess];
        if (text && [text rangeOfCharacterFromSet:zero].location == NSNotFound) {
            *how = @"UTF-16 without a byte-order mark (guessed from its zero bytes; saving it as UTF-8 is safer)";
            return text;
        }
    }

    text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    *how = @"ISO Latin 1, because it is not valid UTF-8 (letters outside ASCII may be garbled, which only matters in comments; saving it as UTF-8 is safer)";
    return text ?: @"";
}

// Fills the three dictionaries from the text and describes every line that had to be
// skipped. Only "key = value" is a setting; "key: value" and a bare word are not. Several can
// stand on one line, with ";" between them.
static void parse(NSString *text, NSMutableDictionary<NSString *, NSString *> *values,
                  NSMutableDictionary<NSString *, NSString *> *names,
                  NSMutableDictionary<NSString *, NSNumber *> *lineNumbers, NSMutableArray<NSString *> *problems) {
    // Windows (CR LF) and old Mac (CR) line ends, so that the line numbers stay right.
    NSString *unified = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    unified = [unified stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    // A byte-order mark that survived decoding would become part of the first key.
    if ([unified hasPrefix:@"\uFEFF"]) unified = [unified substringFromIndex:1];

    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSMutableArray<NSNumber *> *numbers = [NSMutableArray array];
    for (NSString *whole in [unified componentsSeparatedByString:@"\n"]) {
        NSNumber *number = @([numbers.lastObject unsignedIntegerValue] + 1);
        NSRange comment = [whole rangeOfString:@"#"];
        NSString *line = comment.location == NSNotFound ? whole : [whole substringToIndex:comment.location];
        for (NSString *part in [line componentsSeparatedByString:@";"]) {
            [lines addObject:trim(part)];
            [numbers addObject:number];
        }
    }
    NSUInteger skipped = 0, repeated = 0;
    for (NSUInteger index = 0; index < lines.count; index++) {
        NSUInteger lineNumber = numbers[index].unsignedIntegerValue;
        NSString *line = lines[index];
        if (line.length == 0) continue;

        NSString *problem = nil;
        NSRange equals = [line rangeOfString:@"="];
        NSString *key = equals.location == NSNotFound ? nil : trim([line substringToIndex:equals.location]);
        if (equals.location == NSNotFound) {
            NSString *hint = @"";
            if ([line rangeOfString:@"\uFF1D"].location != NSNotFound) {
                hint = @" (it has a full-width \"\uFF1D\" from a Chinese or Japanese keyboard; type a plain \"=\")";
            } else if ([line rangeOfString:@":"].location != NSNotFound || [line rangeOfString:@"\uFF1A"].location != NSNotFound) {
                hint = @" (a setting is written with \"=\", not \":\")";
            }
            problem = [NSString stringWithFormat:@"line %lu is not \"key = value\" and was ignored: \"%@\"%@",
                                                 (unsigned long)lineNumber, shortened(line), hint];
        } else if (key.length == 0) {
            problem = [NSString stringWithFormat:@"line %lu has nothing before the \"=\" and was ignored: \"%@\"",
                                                 (unsigned long)lineNumber, shortened(line)];
        }
        if (problem) {
            if (++skipped <= kMaxLineWarnings) [problems addObject:problem];
            continue;
        }

        NSString *value = trim([line substringFromIndex:equals.location + 1]);
        NSString *lower = key.lowercaseString;
        if (values[lower] && ++repeated <= kMaxLineWarnings) {
            [problems addObject:[NSString stringWithFormat:@"line %lu sets \"%@\" again; the later line wins (line %@ said \"%@\")",
                                                           (unsigned long)lineNumber, key, lineNumbers[lower], shortened(values[lower])]];
        }
        values[lower] = value;
        names[lower] = key;
        lineNumbers[lower] = @(lineNumber);
    }
    if (skipped > kMaxLineWarnings) {
        [problems addObject:[NSString stringWithFormat:@"%lu more lines are not \"key = value\" either; is this really a config file?",
                                                       (unsigned long)(skipped - kMaxLineWarnings)]];
    }
    if (repeated > kMaxLineWarnings) {
        [problems addObject:[NSString stringWithFormat:@"%lu more lines set a key that an earlier line had already set; each time the later line wins",
                                                       (unsigned long)(repeated - kMaxLineWarnings)]];
    }
}

static NSString *const kAppFilePrefix = @"SCTweak.";
static NSString *const kAppFileSuffix = @".conf";

// The file for what was changed inside one app: SCTweak.com.example.game.conf.
static NSString *appFileName(NSString *identifier) {
    if (!identifier.length) return nil;
    NSMutableCharacterSet *allowed = [NSMutableCharacterSet characterSetWithRange:NSMakeRange('a', 26)];
    [allowed addCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"];
    NSString *safe = [[identifier componentsSeparatedByCharactersInSet:allowed.invertedSet] componentsJoinedByString:@"_"];
    return [NSString stringWithFormat:@"%@%@%@", kAppFilePrefix, safe, kAppFileSuffix];
}

// A bundle identifier has a dot in it; SCTweak.old.conf has none and may be a config that
// was put aside.
static BOOL isAppFileName(NSString *name) {
    if (![name hasPrefix:kAppFilePrefix] || ![name hasSuffix:kAppFileSuffix] ||
        name.length <= kAppFilePrefix.length + kAppFileSuffix.length) return NO;
    NSString *middle = [name substringWithRange:NSMakeRange(kAppFilePrefix.length, name.length - kAppFilePrefix.length - kAppFileSuffix.length)];
    return [middle containsString:@"."];
}

// When SCTweak.conf is missing: what is there instead? On an iPad the usual reasons are an
// editor that added ".txt" (Files hides extensions), different capitals (the iPad's
// volume is case-sensitive, a Mac's usually is not), and the switch in LiveContainer's
// Tweaks tab, which renames the file to SCTweak.conf.disabled.
static void describeLookalikes(NSString *directory, NSMutableArray<NSString *> *report) {
    NSError *error = nil;
    NSArray<NSString *> *all = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:&error];
    if (!all) {
        [report addObject:[NSString stringWithFormat:@"config: that folder could not be listed (%@)", error.localizedDescription]];
        return;
    }
    NSMutableArray<NSString *> *similar = [NSMutableArray array];
    for (NSString *name in [all sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)]) {
        if ([name.lowercaseString hasPrefix:@"sctweak"]) [similar addObject:name];
    }
    if (similar.count == 0) {
        [report addObject:@"config: nothing in that folder has a name that starts with \"sctweak\"."];
        return;
    }
    [report addObject:[NSString stringWithFormat:@"config: files in that folder whose names start with \"sctweak\": %@",
                                                 [similar componentsJoinedByString:@", "]]];
    for (NSString *name in similar) {
        NSString *lower = name.lowercaseString;
        NSString *advice = nil;
        if (isAppFileName(name)) continue;          // an app's own file, which is where it belongs
        if ([lower isEqualToString:kConfigFileName.lowercaseString]) {
            advice = @"only the capital letters differ; the name must be exactly SCTweak.conf, with S, C and T in capitals";
        } else if ([lower hasSuffix:@".disabled"] && [lower containsString:@"conf"]) {
            advice = @"it is switched off: the switch next to a file in LiveContainer's Tweaks tab renames it. Switch it on again, or rename it to exactly SCTweak.conf";
        } else if ([lower containsString:@"conf"] || [lower containsString:@"cfg"] || [lower hasSuffix:@".txt"] ||
                   [lower hasSuffix:@".rtf"] || [lower hasSuffix:@".ini"]) {
            advice = @"rename it to exactly SCTweak.conf (in the Files app, View Options > Show All Extensions shows the real name)";
        }
        if (advice) {
            [report addObject:[NSString stringWithFormat:@"config: \"%@\" looks like the config file under another name and was NOT read: %@.", name, advice]];
        }
    }
}

void SCConfigSetEmbedded(NSString *text) {
    os_unfair_lock_lock(&gLock);
    gEmbeddedText = text.length ? [text copy] : nil;
    os_unfair_lock_unlock(&gLock);
}

void SCConfigSetAppIdentifier(NSString *identifier) {
    os_unfair_lock_lock(&gLock);
    gAppIdentifier = [identifier copy];
    os_unfair_lock_unlock(&gLock);
}

// "key = value" for each setting of a source, in the order of its lines.
static NSArray<NSString *> *listed(NSDictionary<NSString *, NSString *> *values, NSDictionary<NSString *, NSString *> *names,
                                   NSDictionary<NSString *, NSNumber *> *lines) {
    NSMutableArray<NSString *> *text = [NSMutableArray array];
    for (NSString *key in [lines keysSortedByValueUsingSelector:@selector(compare:)]) {
        [text addObject:[NSString stringWithFormat:@"%@ = %@", names[key], values[key]]];
    }
    return text;
}

// Reads this app's own file, if there is one, into the gInGame globals.
static void loadInGame(NSArray<NSString *> *directories, NSMutableArray<NSString *> *report) {
    os_unfair_lock_lock(&gLock);
    NSString *fileName = appFileName(gAppIdentifier);
    os_unfair_lock_unlock(&gLock);

    NSMutableDictionary<NSString *, NSString *> *values = [NSMutableDictionary dictionary], *names = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *lines = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *problems = [NSMutableArray array];
    NSString *found = nil;
    for (NSString *directory in directories) {
        if (!fileName || directory.length == 0) continue;
        NSString *path = [directory stringByAppendingPathComponent:fileName];
        NSError *error = nil;
        NSData *data = [NSData dataWithContentsOfFile:path options:0 error:&error];
        if (!data) {
            if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
                [report addObject:[NSString stringWithFormat:@"config: %@, which holds what was changed in this app's floating menu, could not be read (%@). It was NOT used.",
                                                             path, error.localizedDescription]];
            }
            continue;
        }
        NSString *how = nil;
        parse(decode(data, path, &how), values, names, lines, problems);
        found = path;
        [report addObject:[NSString stringWithFormat:@"config: %lu setting%s changed in this app's floating menu (%@; they override the others): %@",
                                                     (unsigned long)values.count, values.count == 1 ? "" : "s", path,
                                                     values.count ? [listed(values, names, lines) componentsJoinedByString:@", "] : @"(none)"]];
        for (NSString *problem in problems) [report addObject:[@"config: WARNING: the floating menu's file: " stringByAppendingString:problem]];
        break;
    }
    os_unfair_lock_lock(&gLock);
    gInGameValues = [values copy];
    gInGameNames = [names copy];
    gInGameLines = [lines copy];
    gInGamePath = found;
    gInGameDirectories = [directories copy];
    gInGameToWrite = nil;
    os_unfair_lock_unlock(&gLock);
}

void SCConfigLoad(NSString *directory) {
    SCConfigLoadFromDirectories(directory ? @[directory] : @[]);
}

void SCConfigLoadFromDirectories(NSArray<NSString *> *directories) {
    NSMutableDictionary<NSString *, NSString *> *values = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *lineNumbers = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *report = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSString *used = nil;

    for (NSString *directory in directories) {
        if (directory.length == 0 || [seen containsObject:directory]) continue;
        [seen addObject:directory];
        NSString *path = [directory stringByAppendingPathComponent:kConfigFileName];

        NSError *error = nil;
        NSData *data = [NSData dataWithContentsOfFile:path options:0 error:&error];
        if (!data) {
            struct stat status;
            BOOL missing = lstat(path.fileSystemRepresentation, &status) != 0 && errno == ENOENT;
            if (missing) {
                [report addObject:[NSString stringWithFormat:@"config: looked for %@: not found.", path]];
                describeLookalikes(directory, report);
            } else {
                NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
                NSString *cause = [underlying isKindOfClass:[NSError class]]
                    ? [NSString stringWithFormat:@", caused by %@ error %ld: %@", underlying.domain, (long)underlying.code, underlying.localizedDescription] : @"";
                [report addObject:[NSString stringWithFormat:@"config: looked for %@: it is there but could not be read (%@; %@ error %ld%@). It was NOT used.",
                                                             path, error.localizedDescription, error.domain, (long)error.code, cause]];
            }
            continue;
        }

        NSString *how = nil;
        NSString *text = decode(data, path, &how);
        NSMutableArray<NSString *> *problems = [NSMutableArray array];
        parse(text, values, names, lineNumbers, problems);
        [report addObject:[NSString stringWithFormat:@"config: looked for %@: found, %lu bytes, read as %@, %lu setting%s.",
                                                     path, (unsigned long)data.length, how, (unsigned long)values.count, values.count == 1 ? "" : "s"]];
        for (NSString *problem in problems) [report addObject:[@"config: WARNING: " stringByAppendingString:problem]];
        used = path;
        break;
    }
    if (seen.count == 0) [report addObject:@"config: no folder to look for SCTweak.conf in."];

    // Settings built into this copy of the dylib: under the file, over the defaults.
    os_unfair_lock_lock(&gLock);
    NSString *embedded = gEmbeddedText;
    os_unfair_lock_unlock(&gLock);
    NSMutableDictionary<NSString *, NSString *> *embeddedValues = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *embeddedNames = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *embeddedLines = [NSMutableDictionary dictionary];
    if (embedded.length) {
        NSMutableArray<NSString *> *problems = [NSMutableArray array];
        parse(embedded, embeddedValues, embeddedNames, embeddedLines, problems);
        [report addObject:[NSString stringWithFormat:@"config: %lu setting%s built into this dylib (an SCTweak.conf or an "
                                                     @"environment variable overrides them): %@",
                                                     (unsigned long)embeddedValues.count, embeddedValues.count == 1 ? "" : "s",
                                                     embeddedValues.count ? [listed(embeddedValues, embeddedNames, embeddedLines) componentsJoinedByString:@", "] : @"(none)"]];
        for (NSString *problem in problems) [report addObject:[@"config: WARNING: built-in settings: " stringByAppendingString:problem]];
    }
    if (!used && !embeddedValues.count) [report addObject:@"config: no config file is in use; every setting has its default unless an SCTWEAK_<KEY> environment variable sets it."];

    loadInGame(seen.count ? directories : @[], report);

    os_unfair_lock_lock(&gLock);
    gFileValues = [values copy];
    gFileNames = [names copy];
    gFileLines = [lineNumbers copy];
    gReport = [NSMutableDictionary dictionary];
    gReportNames = [NSMutableDictionary dictionary];
    gAsked = [NSMutableSet set];
    gWarned = [NSMutableSet set];
    gFilePath = [used copy];
    gEmbeddedValues = [embeddedValues copy];
    gEmbeddedNames = [embeddedNames copy];
    gEmbeddedLines = [embeddedLines copy];
    gLoadReport = [report componentsJoinedByString:@"\n"];
    os_unfair_lock_unlock(&gLock);
}

NSString *SCConfigLoadReport(void) {
    os_unfair_lock_lock(&gLock);
    NSString *report = gLoadReport;
    os_unfair_lock_unlock(&gLock);
    return report ?: @"config: SCConfigLoad has not been called; every setting has its default unless an SCTWEAK_<KEY> environment variable sets it.";
}

#pragma mark - Reading a setting

static NSString *const kInGamePlace = @"this app's floating menu";

static NSString *environmentName(NSString *key) {
    return [kEnvironmentPrefix stringByAppendingString:key.uppercaseString];
}

// The text configured for `key`, or nil when neither source sets it, and where it came
// from in the words of the dump (`origin`, "file, line 3") and of a warning (`place`,
// "SCTweak.conf line 3"). `shadowed` describes a file value that the environment overrides.
static NSString *configured(NSString *key, NSString **origin, NSString **place, NSString **shadowed) {
    NSString *lower = key.lowercaseString;
    NSString *envName = environmentName(key);
    const char *env = getenv(envName.UTF8String);
    NSString *envValue = env ? trim(@(env) ?: @"") : nil;

    os_unfair_lock_lock(&gLock);
    if (!gAsked) gAsked = [NSMutableSet set];
    [gAsked addObject:lower];
    NSString *inGameValue = gInGameValues[lower];
    NSString *fileValue = gFileValues[lower];
    NSNumber *line = gFileLines[lower];
    NSString *embeddedValue = gEmbeddedValues[lower];
    NSNumber *embeddedLine = gEmbeddedLines[lower];
    os_unfair_lock_unlock(&gLock);

    *shadowed = nil;
    if (envValue || inGameValue) {
        if (fileValue) *shadowed = [NSString stringWithFormat:@"; overrides \"%@\" on line %@ of the file", shortened(fileValue), line];
        else if (embeddedValue) *shadowed = [NSString stringWithFormat:@"; overrides \"%@\" built into the dylib", shortened(embeddedValue)];
    }
    if (envValue) {
        *origin = [@"env " stringByAppendingString:envName];
        *place = [@"environment variable " stringByAppendingString:envName];
        if (inGameValue) *shadowed = [NSString stringWithFormat:@"; overrides \"%@\" from the floating menu", shortened(inGameValue)];
        return envValue;
    }
    if (inGameValue) {
        *origin = *place = kInGamePlace;
        return inGameValue;
    }
    if (fileValue) {
        *origin = [NSString stringWithFormat:@"file, line %@", line];
        *place = [NSString stringWithFormat:@"%@ line %@", kConfigFileName, line];
        if (embeddedValue) *shadowed = [NSString stringWithFormat:@"; overrides \"%@\" built into the dylib", shortened(embeddedValue)];
        return fileValue;
    }
    if (embeddedValue) {
        *origin = @"built into the dylib";
        *place = [NSString stringWithFormat:@"the settings built into the dylib, line %@", embeddedLine];
        return embeddedValue;
    }
    *origin = *place = nil;
    return nil;
}

// Records what the dump will say about `key` and, when the configured text was rejected,
// warns once per key. `problem` says what is wrong with the text ("is not a number"), nil
// when nothing is; `advice` says how to write it instead.
static void conclude(NSString *key, NSString *text, NSString *defaultText, NSString *origin, NSString *place,
                     NSString *shadowed, NSString *problem, NSString *advice) {
    NSString *entry;
    NSString *warning = nil;
    if (!text) {
        entry = [NSString stringWithFormat:@"%@ (default)", defaultText];
    } else if (text.length == 0) {
        entry = [NSString stringWithFormat:@"%@ (default; %@ gives it no value)", defaultText, place];
    } else if (problem) {
        // The value in effect comes first: a dump that showed the rejected text as the
        // value would say the setting was applied when it was not.
        entry = [NSString stringWithFormat:@"%@ (default; \"%@\" from %@ was REJECTED: it %@)", defaultText, shortened(text), place, problem];
        warning = [NSString stringWithFormat:@"config: WARNING: %@ = \"%@\" (%@) was not understood: it %@ (%@). Using the default, %@.",
                                             key, shortened(text), place, problem, advice, defaultText];
    } else {
        entry = [NSString stringWithFormat:@"%@ (%@%@)", text, origin, shadowed ?: @""];
    }

    os_unfair_lock_lock(&gLock);
    if (!gReport) gReport = [NSMutableDictionary dictionary];
    if (!gReportNames) gReportNames = [NSMutableDictionary dictionary];
    if (!gWarned) gWarned = [NSMutableSet set];
    NSString *lower = key.lowercaseString;
    gReport[lower] = entry;
    if (!gReportNames[lower]) gReportNames[lower] = key;
    if (warning && [gWarned containsObject:lower]) warning = nil;
    if (warning) [gWarned addObject:lower];
    os_unfair_lock_unlock(&gLock);

    // Outside the lock: SCLog takes its own.
    if (warning) SCLog(@"%@", warning);
}

NSString *SCConfigString(NSString *key, NSString *defaultValue) {
    NSString *origin, *place, *shadowed;
    NSString *text = configured(key, &origin, &place, &shadowed);
    conclude(key, text, defaultValue, origin, place, shadowed, nil, nil);
    return text.length ? text : defaultValue;
}

double SCConfigDouble(NSString *key, double defaultValue) {
    NSString *origin, *place, *shadowed;
    NSString *text = configured(key, &origin, &place, &shadowed);
    double parsed = 0;
    BOOL understood = NO;
    if (text.length) {
        NSScanner *scanner = [NSScanner scannerWithString:text];
        understood = [scanner scanDouble:&parsed] && scanner.isAtEnd && isfinite(parsed);
    }
    conclude(key, text, [NSString stringWithFormat:@"%g", defaultValue], origin, place, shadowed,
             understood ? nil : @"is not a number", @"write it like 1.5: a \".\" as the decimal point, no unit, nothing after it");
    return understood ? parsed : defaultValue;
}

NSInteger SCConfigInteger(NSString *key, NSInteger defaultValue) {
    NSString *origin, *place, *shadowed;
    NSString *text = configured(key, &origin, &place, &shadowed);
    NSInteger parsed = 0;
    BOOL understood = NO, tooLarge = NO;
    if (text.length) {
        NSScanner *scanner = [NSScanner scannerWithString:text];
        understood = [scanner scanInteger:&parsed] && scanner.isAtEnd;
        // For a number that does not fit, the scanner answers the largest one there is. No
        // setting is meant to be that, and applying it while the dump shows the text as
        // written would hide what happened.
        if (understood && (parsed == NSIntegerMax || parsed == NSIntegerMin)) {
            understood = NO;
            tooLarge = YES;
        }
    }
    conclude(key, text, [NSString stringWithFormat:@"%ld", (long)defaultValue], origin, place, shadowed,
             understood ? nil : tooLarge ? @"is too large to be a setting" : @"is not a whole number",
             @"write it like 500: digits only, no unit, nothing after it");
    return understood ? parsed : defaultValue;
}

BOOL SCConfigBool(NSString *key, BOOL defaultValue) {
    NSString *origin, *place, *shadowed;
    NSString *text = configured(key, &origin, &place, &shadowed);
    NSString *lower = text.lowercaseString;
    BOOL isYes = lower && [@[@"1", @"true", @"yes", @"on"] containsObject:lower];
    BOOL isNo = lower && [@[@"0", @"false", @"no", @"off"] containsObject:lower];
    conclude(key, text, defaultValue ? @"1" : @"0", origin, place, shadowed,
             (isYes || isNo) ? nil : @"is not a yes or no", @"write 1, true, yes or on, or 0, false, no or off");
    return isYes ? YES : isNo ? NO : defaultValue;
}

#pragma mark - Groups, and what the floating menu changes

void SCConfigReadGroup(BOOL (^NS_NOESCAPE owns)(NSString *), void (^NS_NOESCAPE visit)(NSString *, NSArray<NSString *> *, NSArray<NSString *> *)) {
    os_unfair_lock_lock(&gLock);
    NSArray<NSDictionary *> *values = @[ gEmbeddedValues ?: @{}, gFileValues ?: @{}, gInGameValues ?: @{} ];
    NSArray<NSDictionary *> *names = @[ gEmbeddedNames ?: @{}, gFileNames ?: @{}, gInGameNames ?: @{} ];
    NSArray<NSDictionary *> *lines = @[ gEmbeddedLines ?: @{}, gFileLines ?: @{}, gInGameLines ?: @{} ];
    os_unfair_lock_unlock(&gLock);
    NSArray<NSString *> *places = @[ @"built into the dylib", kConfigFileName, kInGamePlace ];

    NSMutableSet<NSString *> *read = [NSMutableSet set];
    void (^offer)(NSString *, NSArray *, NSArray *) = ^(NSString *place, NSArray *keys, NSArray *texts) {
        if (!keys.count) return;
        for (NSString *key in keys) [read addObject:key.lowercaseString];
        visit(place, keys, texts);
    };
    for (NSUInteger i = 0; i < places.count; i++) {
        NSMutableArray<NSString *> *keys = [NSMutableArray array], *texts = [NSMutableArray array];
        for (NSString *lower in [lines[i] keysSortedByValueUsingSelector:@selector(compare:)]) {
            if (!owns(lower)) continue;
            [keys addObject:names[i][lower]];
            [texts addObject:values[i][lower]];
        }
        offer(places[i], keys, texts);
    }
    NSMutableArray<NSString *> *keys = [NSMutableArray array], *texts = [NSMutableArray array];
    NSDictionary<NSString *, NSString *> *environment = [NSProcessInfo processInfo].environment;
    for (NSString *variable in [environment.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if (![variable hasPrefix:kEnvironmentPrefix] || ![variable isEqualToString:variable.uppercaseString]) continue;
        NSString *lower = [variable substringFromIndex:kEnvironmentPrefix.length].lowercaseString;
        if (!owns(lower)) continue;
        [keys addObject:lower];
        [texts addObject:trim(environment[variable])];
    }
    offer(@"the environment", keys, texts);

    os_unfair_lock_lock(&gLock);
    if (!gAsked) gAsked = [NSMutableSet set];
    [gAsked unionSet:read];
    os_unfair_lock_unlock(&gLock);
}

NSString *SCConfigSourceText(SCConfigSource source) {
    os_unfair_lock_lock(&gLock);
    NSDictionary *values = source == SCConfigSourceBuiltIn ? gEmbeddedValues : source == SCConfigSourceFile ? gFileValues : gInGameValues;
    NSDictionary *names = source == SCConfigSourceBuiltIn ? gEmbeddedNames : source == SCConfigSourceFile ? gFileNames : gInGameNames;
    NSDictionary *lines = source == SCConfigSourceBuiltIn ? gEmbeddedLines : source == SCConfigSourceFile ? gFileLines : gInGameLines;
    os_unfair_lock_unlock(&gLock);
    return values.count ? [listed(values, names, lines) componentsJoinedByString:@"\n"] : nil;
}

static dispatch_queue_t writingQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("dev.sctweak.config", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

// Writes or removes the file. nil when that worked, else the system's words. On writingQueue.
static NSString *putOnDisk(NSString *text, NSString *path, NSString *fileName, NSArray<NSString *> *directories) {
    NSFileManager *files = [NSFileManager defaultManager];
    if (!text.length) {
        NSError *error = nil;
        if (path && [files fileExistsAtPath:path] && ![files removeItemAtPath:path error:&error]) return error.localizedDescription;
        os_unfair_lock_lock(&gLock);
        gInGamePath = nil;
        os_unfair_lock_unlock(&gLock);
        return nil;
    }
    if (!fileName) return @"the app has no bundle identifier";
    NSMutableArray<NSString *> *places = [NSMutableArray array];
    if (path) [places addObject:path];
    for (NSString *directory in directories) {
        if (directory.length) [places addObject:[directory stringByAppendingPathComponent:fileName]];
    }
    NSError *error = nil;
    for (NSString *place in places) {
        if (![text writeToFile:place atomically:YES encoding:NSUTF8StringEncoding error:&error]) continue;
        os_unfair_lock_lock(&gLock);
        gInGamePath = place;
        os_unfair_lock_unlock(&gLock);
        SCLogEvery(@"config.saved", 30, @"config: what was changed in the floating menu is saved in %@", place);
        return nil;
    }
    SCLogEvery(@"config.unsaved", 30, @"config: WARNING: what was changed in the floating menu could not be saved (%@) and is gone when the app quits; tried %@",
               error.localizedDescription ?: @"no folder to write to", places.count ? [places componentsJoinedByString:@", "] : @"nowhere");
    return error.localizedDescription ?: @"there is no folder to write to";
}

// Writes what is waiting, if anything is, and returns what came of the last writing: the one
// that a flush did just before counts for whoever asked for it. On writingQueue.
static NSString *writeInGame(void) {
    static NSString *problem;
    os_unfair_lock_lock(&gLock);
    NSString *text = gInGameToWrite, *path = gInGamePath, *fileName = appFileName(gAppIdentifier);
    NSArray<NSString *> *directories = gInGameDirectories;
    gInGameToWrite = nil;
    os_unfair_lock_unlock(&gLock);
    if (text) problem = putOnDisk(text, path, fileName, directories);
    return problem;
}

void SCConfigSetInGame(NSString *text, void (^saved)(NSString *problem)) {
    NSMutableDictionary<NSString *, NSString *> *values = [NSMutableDictionary dictionary], *names = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *lines = [NSMutableDictionary dictionary];
    if (text.length) parse(text, values, names, lines, [NSMutableArray array]);
    os_unfair_lock_lock(&gLock);
    gInGameValues = [values copy];
    gInGameNames = [names copy];
    gInGameLines = [lines copy];
    gInGameToWrite = values.count ? [text copy] : @"";
    NSUInteger change = ++gInGameChanges;
    os_unfair_lock_unlock(&gLock);
    // A slider being dragged comes here many times a second; one write after the last is enough.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), writingQueue(), ^{
        os_unfair_lock_lock(&gLock);
        BOOL last = change == gInGameChanges;
        os_unfair_lock_unlock(&gLock);
        if (!last) return;
        NSString *problem = writeInGame();
        if (saved) dispatch_async(dispatch_get_main_queue(), ^{ saved(problem); });
    });
}

void SCConfigFlushInGame(void) {
    dispatch_sync(writingQueue(), ^{ writeInGame(); });
}

#pragma mark - Reports

NSString *SCConfigDescription(void) {
    os_unfair_lock_lock(&gLock);
    NSMutableDictionary<NSString *, NSString *> *report = [NSMutableDictionary dictionary];
    for (NSString *lower in gReport) report[gReportNames[lower] ?: lower] = gReport[lower];
    NSString *path = gFilePath;
    NSUInteger settings = gFileValues.count, builtIn = gEmbeddedValues.count, inGame = gInGameValues.count;
    os_unfair_lock_unlock(&gLock);

    NSMutableString *text = [NSMutableString string];
    if (path) [text appendFormat:@"config file: %@ (%lu setting%s)", path, (unsigned long)settings, settings == 1 ? "" : "s"];
    else [text appendString:@"config file: (none found)"];
    if (builtIn) [text appendFormat:@", plus %lu setting%s built into the dylib", (unsigned long)builtIn, builtIn == 1 ? "" : "s"];
    if (inGame) [text appendFormat:@", plus %lu from the floating menu", (unsigned long)inGame];
    [text appendString:@"; the value in effect for every key that was read (the layout of the controls is listed by the core):"];
    for (NSString *key in [report.allKeys sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)]) {
        [text appendFormat:@"\n  %@ = %@", key, report[key]];
    }
    return text;
}

NSArray<NSString *> *SCConfigUnusedKeys(void) {
    os_unfair_lock_lock(&gLock);
    NSDictionary<NSString *, NSString *> *names = gFileNames;
    NSDictionary<NSString *, NSNumber *> *lines = gFileLines;
    NSSet<NSString *> *asked = [gAsked copy];
    os_unfair_lock_unlock(&gLock);

    NSMutableArray<NSString *> *unused = [NSMutableArray array];
    for (NSString *lower in names) {
        if (![asked containsObject:lower]) [unused addObject:lower];
    }
    [unused sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) { return [lines[a] compare:lines[b]]; }];
    NSMutableArray<NSString *> *asWritten = [NSMutableArray array];
    for (NSString *lower in unused) [asWritten addObject:names[lower]];
    return asWritten;
}

// Letters and digits only, lower-cased, so that calibration_log and calibrationLog compare equal.
static NSString *bare(NSString *key) {
    NSCharacterSet *other = [NSCharacterSet alphanumericCharacterSet].invertedSet;
    return [[key.lowercaseString componentsSeparatedByCharactersInSet:other] componentsJoinedByString:@""];
}

// Number of single-character edits between two short strings.
static NSUInteger editDistance(NSString *a, NSString *b) {
    NSUInteger n = a.length, m = b.length;
    if (n == 0 || m == 0 || n > 64 || m > 64) return n > m ? n : m;
    NSUInteger row[65];
    for (NSUInteger j = 0; j <= m; j++) row[j] = j;
    for (NSUInteger i = 1; i <= n; i++) {
        NSUInteger diagonal = row[0];
        row[0] = i;
        for (NSUInteger j = 1; j <= m; j++) {
            NSUInteger above = row[j];
            NSUInteger best = diagonal + ([a characterAtIndex:i - 1] == [b characterAtIndex:j - 1] ? 0 : 1);
            if (row[j - 1] + 1 < best) best = row[j - 1] + 1;
            if (above + 1 < best) best = above + 1;
            row[j] = best;
            diagonal = above;
        }
    }
    return row[m];
}

// The key some module asked for that `name` most likely meant, or nil.
static NSString *nearestAskedKey(NSString *name, NSArray<NSString *> *askedKeys) {
    NSString *mine = bare(name);
    NSString *nearest = nil;
    NSUInteger nearestDistance = NSUIntegerMax;
    for (NSString *candidate in askedKeys) {
        NSUInteger distance = editDistance(mine, bare(candidate));
        if (distance < nearestDistance) {
            nearestDistance = distance;
            nearest = candidate;
        }
    }
    NSUInteger allowed = mine.length / 4 > 1 ? mine.length / 4 : 1;
    if (allowed > 3) allowed = 3;
    return nearestDistance <= allowed ? nearest : nil;
}

NSString *SCConfigUnusedReport(void) {
    NSArray<NSString *> *unused = SCConfigUnusedKeys();

    os_unfair_lock_lock(&gLock);
    NSDictionary<NSString *, NSNumber *> *lines = gFileLines;
    NSSet<NSString *> *asked = [gAsked copy];
    NSArray<NSString *> *askedKeys = gReportNames.allValues ?: @[];
    NSString *path = gFilePath;
    NSUInteger settings = gFileValues.count;
    os_unfair_lock_unlock(&gLock);

    NSMutableArray<NSString *> *items = [NSMutableArray array];
    for (NSString *name in unused) {
        NSString *nearest = nearestAskedKey(name, askedKeys);
        // Shortened: in a file that is not a config, a "key" is whatever stood before an "=".
        [items addObject:[NSString stringWithFormat:@"\"%@\" on line %@%@", shortened(name), lines[name.lowercaseString],
                                                    nearest ? [NSString stringWithFormat:@" (did you mean \"%@\"?)", nearest] : @""]];
    }
    // The same for the environment, which the simulator tests use: a misspelt variable is
    // as silent as a misspelt key. So is one that is not in capitals throughout
    // (SCTWEAK_gyroScale, written the way the key is written in the file): the getters look
    // for SCTWEAK_GYROSCALE and the environment is case-sensitive.
    NSArray<NSString *> *variables = [[NSProcessInfo processInfo].environment.allKeys sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *variable in variables) {
        if ([variable rangeOfString:kEnvironmentPrefix options:NSCaseInsensitiveSearch | NSAnchoredSearch].location == NSNotFound) continue;
        NSString *key = [variable substringFromIndex:kEnvironmentPrefix.length];
        NSString *asRead = environmentName(key);
        if (![variable isEqualToString:asRead]) {
            [items addObject:[NSString stringWithFormat:@"environment variable %@ (it was NOT read: the name must be in capitals throughout, %@)", variable, asRead]];
            continue;
        }
        if ([key isEqualToString:@"LOG_STDERR"] || [asked containsObject:key.lowercaseString]) continue;   // LOG_STDERR belongs to SCLog
        NSString *nearest = nearestAskedKey(key, askedKeys);
        [items addObject:[NSString stringWithFormat:@"environment variable %@%@", variable,
                                                    nearest ? [NSString stringWithFormat:@" (did you mean %@?)", environmentName(nearest)] : @""]];
    }

    if (items.count) {
        return [NSString stringWithFormat:@"config: WARNING: not used in this run (misspelt, or not applicable to this mode): %@. "
                                          @"The keys that were read are in the list above.", [items componentsJoinedByString:@", "]];
    }
    if (!path) return nil;
    if (settings == 0) return [NSString stringWithFormat:@"config: %@ has no settings in it.", kConfigFileName];
    return [NSString stringWithFormat:@"config: every setting in %@ (%lu) was read by a module.", kConfigFileName, (unsigned long)settings];
}
