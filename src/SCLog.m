// SCLog — see SCLog.h.

#import "SCLog.h"

#import <mach/mach_time.h>
#import <os/lock.h>
#import <os/log.h>

static NSString *const kLogFileName = @"SCTweak.log";
// Keep the file small enough to share from the Files app: once it passes this size the
// current file becomes SCTweak.log.1 and a new one is started.
static const unsigned long long kMaxLogBytes = 2 * 1024 * 1024;

static dispatch_queue_t gLogQueue;
static NSFileHandle *gHandle;
static NSString *gPath;
static NSString *gDirectory;
static unsigned long long gBytesWritten;
static os_unfair_lock gKeyLock = OS_UNFAIR_LOCK_INIT;
static NSMutableSet<NSString *> *gOnceKeys;
static NSMutableDictionary<NSString *, NSNumber *> *gEveryTimes;

double SCUptime(void) {
    static mach_timebase_info_data_t timebase;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mach_timebase_info(&timebase); });
    return (double)mach_absolute_time() * timebase.numer / timebase.denom / 1e9;
}

static BOOL directoryIsWritable(NSString *directory) {
    if (directory.length == 0) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *probe = [directory stringByAppendingPathComponent:@".sctweak-write-test"];
    if (![[NSData data] writeToFile:probe atomically:NO]) return NO;
    [fm removeItemAtPath:probe error:nil];
    return YES;
}

static void openHandle(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:gPath]) [fm createFileAtPath:gPath contents:nil attributes:nil];
    gHandle = [NSFileHandle fileHandleForWritingAtPath:gPath];
    gBytesWritten = [gHandle seekToEndOfFile];
}

static void rotateIfNeeded(void) {
    if (gBytesWritten < kMaxLogBytes) return;
    [gHandle closeFile];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *old = [gPath stringByAppendingString:@".1"];
    [fm removeItemAtPath:old error:nil];
    [fm moveItemAtPath:gPath toPath:old error:nil];
    openHandle();
}

void SCLogOpen(NSString *directoryNextToDylib) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gLogQueue = dispatch_queue_create("dev.sctweak.log", DISPATCH_QUEUE_SERIAL);
        gOnceKeys = [NSMutableSet set];
        gEveryTimes = [NSMutableDictionary dictionary];

        // Not NSHomeDirectory(): inside a LiveContainer guest that returns LiveContainer's
        // own container rather than the guest's.
        NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (directoryIsWritable(directoryNextToDylib)) gDirectory = [directoryNextToDylib copy];
        else if (directoryIsWritable(documents)) gDirectory = [documents copy];
        else gDirectory = [NSTemporaryDirectory() copy];

        gPath = [gDirectory stringByAppendingPathComponent:kLogFileName];
        openHandle();
    });
}

NSString *SCLogPath(void) { return gPath; }
NSString *SCLogDirectory(void) { return gDirectory; }

static void writeLine(NSString *message) {
    os_log(OS_LOG_DEFAULT, "[SCTweak] %{public}@", message);
    // The command-line probe wants to see the log as it happens.
    static BOOL echo;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ echo = getenv("SCTWEAK_LOG_STDERR") != NULL; });
    if (echo) fprintf(stderr, "%s\n", message.UTF8String);
    if (!gLogQueue) return;

    double uptime = SCUptime();
    NSDate *now = [NSDate date];
    dispatch_async(gLogQueue, ^{
        static NSDateFormatter *formatter;
        if (!formatter) {
            formatter = [NSDateFormatter new];
            formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            formatter.dateFormat = @"HH:mm:ss.SSS";
        }
        NSString *line = [NSString stringWithFormat:@"%@ %10.3f  %@\n", [formatter stringFromDate:now], uptime, message];
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        @try {
            [gHandle writeData:data];
            gBytesWritten += data.length;
            rotateIfNeeded();
        } @catch (NSException *exception) {
            // The disk is full or the file went away; the os_log copy above still exists.
        }
    });
}

void SCLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    writeLine(message);
}

void SCLogOnce(NSString *key, NSString *format, ...) {
    os_unfair_lock_lock(&gKeyLock);
    BOOL seen = [gOnceKeys containsObject:key];
    if (!seen) [gOnceKeys addObject:key];
    os_unfair_lock_unlock(&gKeyLock);
    if (seen) return;

    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    writeLine(message);
}

void SCLogEvery(NSString *key, NSTimeInterval seconds, NSString *format, ...) {
    double now = SCUptime();
    os_unfair_lock_lock(&gKeyLock);
    NSNumber *last = gEveryTimes[key];
    BOOL due = !last || now - last.doubleValue >= seconds;
    if (due) gEveryTimes[key] = @(now);
    os_unfair_lock_unlock(&gKeyLock);
    if (!due) return;

    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    writeLine(message);
}

NSString *SCHexString(const uint8_t *bytes, size_t length) {
    static const size_t kMaxShown = 64;
    size_t shown = length < kMaxShown ? length : kMaxShown;
    NSMutableString *text = [NSMutableString stringWithCapacity:shown * 3 + 16];
    for (size_t i = 0; i < shown; i++) [text appendFormat:i ? @" %02x" : @"%02x", bytes[i]];
    if (length > shown) [text appendFormat:@" ... (%zu bytes)", length];
    return text;
}

void SCLogHex(NSString *prefix, const uint8_t *bytes, size_t length) {
    writeLine([NSString stringWithFormat:@"%@: %@", prefix, SCHexString(bytes, length)]);
}
