// SCConfig — see SCConfig.h.

#import "SCConfig.h"

#import <os/lock.h>

static NSString *const kConfigFileName = @"SCTweak.conf";

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static NSDictionary<NSString *, NSString *> *gFileValues;        // lower-cased keys
static NSMutableDictionary<NSString *, NSString *> *gReport;     // key -> "value (source)"
static NSString *gFilePath;

static NSString *trim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

void SCConfigLoad(NSString *directory) {
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    NSString *path = directory ? [directory stringByAppendingPathComponent:kConfigFileName] : nil;
    NSString *text = path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : nil;

    for (NSString *rawLine in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = rawLine;
        NSRange comment = [line rangeOfString:@"#"];
        if (comment.location != NSNotFound) line = [line substringToIndex:comment.location];
        NSRange equals = [line rangeOfString:@"="];
        if (equals.location == NSNotFound) continue;
        NSString *key = trim([line substringToIndex:equals.location]).lowercaseString;
        NSString *value = trim([line substringFromIndex:equals.location + 1]);
        if (key.length) values[key] = value;
    }

    os_unfair_lock_lock(&gLock);
    gFileValues = [values copy];
    gReport = [NSMutableDictionary dictionary];
    gFilePath = text ? [path copy] : nil;
    os_unfair_lock_unlock(&gLock);
}

// Returns the configured text for `key`, or nil when neither source sets it.
static NSString *lookup(NSString *key, NSString *defaultDescription) {
    NSString *envName = [@"SCTWEAK_" stringByAppendingString:key.uppercaseString];
    const char *env = getenv(envName.UTF8String);
    NSString *value = env ? trim(@(env)) : nil;
    NSString *source = @"env";

    os_unfair_lock_lock(&gLock);
    if (!value) {
        value = gFileValues[key.lowercaseString];
        source = @"file";
    }
    gReport[key] = value ? [NSString stringWithFormat:@"%@ (%@)", value, source]
                         : [NSString stringWithFormat:@"%@ (default)", defaultDescription];
    os_unfair_lock_unlock(&gLock);
    return value;
}

NSString *SCConfigString(NSString *key, NSString *defaultValue) {
    NSString *value = lookup(key, defaultValue);
    return value.length ? value : defaultValue;
}

double SCConfigDouble(NSString *key, double defaultValue) {
    NSString *value = lookup(key, [NSString stringWithFormat:@"%g", defaultValue]);
    if (!value.length) return defaultValue;
    NSScanner *scanner = [NSScanner scannerWithString:value];
    double parsed = 0;
    return ([scanner scanDouble:&parsed] && scanner.isAtEnd) ? parsed : defaultValue;
}

NSInteger SCConfigInteger(NSString *key, NSInteger defaultValue) {
    NSString *value = lookup(key, [NSString stringWithFormat:@"%ld", (long)defaultValue]);
    if (!value.length) return defaultValue;
    NSScanner *scanner = [NSScanner scannerWithString:value];
    NSInteger parsed = 0;
    return ([scanner scanInteger:&parsed] && scanner.isAtEnd) ? parsed : defaultValue;
}

BOOL SCConfigBool(NSString *key, BOOL defaultValue) {
    NSString *value = lookup(key, defaultValue ? @"1" : @"0").lowercaseString;
    if (!value.length) return defaultValue;
    if ([@[@"1", @"true", @"yes", @"on"] containsObject:value]) return YES;
    if ([@[@"0", @"false", @"no", @"off"] containsObject:value]) return NO;
    return defaultValue;
}

NSString *SCConfigDescription(void) {
    os_unfair_lock_lock(&gLock);
    NSDictionary *report = [gReport copy];
    NSString *path = gFilePath;
    os_unfair_lock_unlock(&gLock);

    NSMutableString *text = [NSMutableString stringWithFormat:@"config file: %@", path ?: @"(none found)"];
    for (NSString *key in [report.allKeys sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)]) {
        [text appendFormat:@"\n  %@ = %@", key, report[key]];
    }
    return text;
}
