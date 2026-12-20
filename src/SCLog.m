// SCLog — see SCLog.h.
//
// Written synchronously on purpose. An earlier version handed each line to a serial queue;
// a crash right after a log call then killed the process before the line reached the file,
// and the lines just before a crash are the ones this file exists for. Now the caller
// formats the line and write(2)s it itself under a small lock. Nothing here creates a
// thread or a queue, so it is also safe in the constructor, where LiveContainer has dyld's
// lock bypassed on the main thread. Callers keep their volume down with SCLogOnce and
// SCLogEvery; nothing may log once per controller report.

#import "SCLog.h"

#import <errno.h>
#import <fcntl.h>
#import <mach/mach_time.h>
#import <os/lock.h>
#import <os/log.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <sys/uio.h>
#import <time.h>
#import <unistd.h>

static NSString *const kLogFileName = @"SCTweak.log";
// Keep the file small enough to share from the Files app: once it passes this size the
// current file becomes SCTweak.log.1 and a new one is started.
static const off_t kMaxLogBytes = 2 * 1024 * 1024;
// How often the path is compared with the open descriptor (see checkFileLocked).
static const double kPathCheckSeconds = 1.0;
// A rotation takes microseconds; a marker older than this belongs to a process that died.
static const time_t kStaleMarkerSeconds = 10;

// Set once by SCLogOpen, read without a lock afterwards.
static NSString *gPath;
static NSString *gDirectory;
static NSString *gOpenReport;

// gFileLock guards the descriptor and everything else down to the blank line. It is never
// held while calling out of this file, and no function here logs through SCLog while
// holding it (os_unfair_lock is not recursive).
static os_unfair_lock gFileLock = OS_UNFAIR_LOCK_INIT;
static char *gFilePath;            // file-system form of gPath; NULL until SCLogOpen
static char *gOldFilePath;         // the same with ".1"
static char *gRotatingMarkerPath;  // exists while some process renames the log (see rotateIfNeededLocked)
static int gFd = -1;
static dev_t gDevice;              // identity of the file behind gFd when it was opened
static ino_t gInode;
static off_t gSize;                // size of that file after our last write
static off_t gRotateAt;
static double gLastPathCheck;
static int gLastDayOfYear = -1;    // to notice midnight: the lines carry no date
static unsigned gLostLines;        // lines that could not be written and that the file has not been told about yet
static int gLostErrno;
static BOOL gTornTail;             // the last write stopped in the middle of a line, so the file does not end with a line end

static os_unfair_lock gKeyLock = OS_UNFAIR_LOCK_INIT;
static NSMutableSet<NSString *> *gOnceKeys;
static NSMutableDictionary<NSString *, NSNumber *> *gEveryTimes;

double SCUptime(void) {
    static mach_timebase_info_data_t timebase;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mach_timebase_info(&timebase); });
    return (double)mach_absolute_time() * timebase.numer / timebase.denom / 1e9;
}

// localtime_r and snprintf instead of NSDateFormatter: the first line is written from the
// constructor, and building a formatter there is slow and loads ICU data.
static struct tm localNow(struct timeval *time) {
    gettimeofday(time, NULL);
    time_t seconds = time->tv_sec;
    struct tm local;
    memset(&local, 0, sizeof local);
    localtime_r(&seconds, &local);
    return local;
}

static void formatDate(const struct tm *local, char *text, size_t size) {
    long offset = local->tm_gmtoff;
    char sign = offset < 0 ? '-' : '+';
    if (offset < 0) offset = -offset;
    snprintf(text, size, "%04d-%02d-%02d %02d:%02d:%02d %c%02ld%02ld (%s)",
             local->tm_year + 1900, local->tm_mon + 1, local->tm_mday,
             local->tm_hour, local->tm_min, local->tm_sec,
             sign, offset / 3600, offset % 3600 / 60, local->tm_zone ? local->tm_zone : "?");
}

NSString *SCLogDateString(void) {
    struct timeval time;
    struct tm local = localNow(&time);
    char text[80];
    formatDate(&local, text, sizeof text);
    return @(text);
}

#pragma mark - The file (all of this runs with gFileLock held)

// Writes "HH:MM:SS.mmm     uptime  text\n" with one writev. One call on an O_APPEND
// descriptor is atomic, so lines from two threads, or from two processes that share a
// tweak folder, never mix. The stamp is taken here, under the lock, so the order of the
// lines in the file is the order of their stamps.
static BOOL appendLocked(const char *text, size_t length, BOOL blankLineFirst) {
    if (gFd < 0) return NO;
    struct timeval time;
    struct tm local = localNow(&time);

    char stamp[64];
    int stampLength = snprintf(stamp, sizeof stamp, "%02d:%02d:%02d.%03d %10.3f  ",
                               local.tm_hour, local.tm_min, local.tm_sec, (int)(time.tv_usec / 1000), SCUptime());
    if (stampLength < 0) stampLength = 0;
    if (stampLength >= (int)sizeof stamp) stampLength = (int)sizeof stamp - 1;

    // The lines carry no date, so say when it changes (a session that runs past midnight).
    char before[200];
    int beforeLength = 0;
    // A disk that filled up in the middle of a line left half a line behind; without this
    // the next line would be glued to it.
    if (gTornTail) before[beforeLength++] = '\n';
    if (blankLineFirst) {
        before[beforeLength++] = '\n';
    } else if (gLastDayOfYear >= 0 && local.tm_yday != gLastDayOfYear) {
        char date[80];
        formatDate(&local, date, sizeof date);
        int room = (int)sizeof before - beforeLength;
        int dateLength = snprintf(before + beforeLength, (size_t)room, "%s---- the date is now %s ----\n", stamp, date);
        if (dateLength < 0) dateLength = 0;
        if (dateLength >= room) dateLength = room - 1;
        beforeLength += dateLength;
    }

    char newline = '\n';
    struct iovec parts[4] = {
        { .iov_base = before, .iov_len = (size_t)beforeLength },
        { .iov_base = stamp, .iov_len = (size_t)stampLength },
        { .iov_base = (void *)text, .iov_len = length },
        { .iov_base = &newline, .iov_len = 1 },
    };
    size_t total = (size_t)beforeLength + (size_t)stampLength + length + 1;
    ssize_t written;
    int attempts = 0;
    do { written = writev(gFd, parts, 4); } while (written < 0 && errno == EINTR && ++attempts < 8);
    if (written != (ssize_t)total) {
        // Disk full, or the descriptor is no longer usable. The line is lost for the file
        // (os_log still has it); the next line that does get through says how many were.
        gLostErrno = written < 0 ? errno : ENOSPC;
        if (written > 0) {
            gSize += written;
            gTornTail = YES;
        }
        return NO;
    }
    gSize += written;
    gTornTail = NO;
    gLastDayOfYear = local.tm_yday;
    return YES;
}

// A line from the logger itself, for example after the file was replaced. NO when it could
// not be written.
static BOOL noteLocked(const char *format, ...) __attribute__((format(printf, 1, 2)));
static BOOL noteLocked(const char *format, ...) {
    char text[1400];
    va_list args;
    va_start(args, format);
    int length = vsnprintf(text, sizeof text, format, args);
    va_end(args);
    if (length < 0) return NO;
    if (length >= (int)sizeof text) length = (int)sizeof text - 1;
    return appendLocked(text, (size_t)length, NO);
}

static BOOL openLocked(void) {
    gFd = open(gFilePath, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
    struct stat status;
    if (gFd >= 0 && fstat(gFd, &status) != 0) {
        int error = errno;
        close(gFd);
        gFd = -1;
        errno = error;
    }
    gLastPathCheck = SCUptime();
    if (gFd < 0) {
        gLostErrno = errno;
        return NO;
    }
    gDevice = status.st_dev;
    gInode = status.st_ino;
    gSize = status.st_size;
    gRotateAt = kMaxLogBytes;
    return YES;
}

// The header of a file that was started in the middle of a run. It repeats the date
// because the lines only carry the time of day.
static void continuationLocked(const char *why) {
    struct timeval time;
    struct tm local = localNow(&time);
    char date[80];
    formatDate(&local, date, sizeof date);
    noteLocked("---- %s: log continues in process %d (%s) ----", date, (int)getpid(), why);
}

// Is gFd still the log? Two things can go wrong while the process runs:
//  - other code in the process closes our descriptor and the number is reused for another
//    file. Log lines must not end up in a game's save file, so the identity of the file
//    behind the descriptor is checked before every line (one fstat).
//  - the file is deleted or renamed: the owner removes it in Files (which moves it to
//    Recently Deleted), flips its switch in LiveContainer's Tweaks tab (which renames it to
//    SCTweak.log.disabled), or another process that shares the tweak folder rotates it. The
//    descriptor then still works but nobody will look where the lines go. Checked once a
//    second, because it costs a path lookup.
// In both cases the log is opened again under its name and says why.
static void checkFileLocked(void) {
    double now = SCUptime();
    const char *why = NULL;
    BOOL descriptorIsOurs = NO;
    if (gFd < 0) {
        if (now - gLastPathCheck < kPathCheckSeconds) return;    // do not retry on every line
        why = "the log file could not be opened earlier";
    } else {
        struct stat status;
        if (fstat(gFd, &status) != 0 || status.st_dev != gDevice || status.st_ino != gInode) {
            why = "the log's file descriptor was closed by other code in this process";
        } else {
            descriptorIsOurs = YES;
            gSize = status.st_size;      // another process may have appended as well
            if (status.st_nlink == 0) {
                why = "the log file was deleted while the app was running";
            } else if (now - gLastPathCheck >= kPathCheckSeconds) {
                gLastPathCheck = now;
                struct stat onDisk;
                if (stat(gFilePath, &onDisk) != 0 || onDisk.st_dev != gDevice || onDisk.st_ino != gInode) {
                    why = "the log file was moved, renamed or replaced while the app was running, by hand or by another process starting a new one";
                }
            }
        }
    }
    if (!why) return;

    if (descriptorIsOurs) close(gFd);    // never close a number that is no longer ours
    gFd = -1;
    if (openLocked()) continuationLocked(why);
}

// Two processes that share a tweak folder (two guests in multitask mode) share the file and
// therefore reach the size limit at the same moment. If both renamed, the second would
// move the first one's brand-new file over the full one and 2 MB of history would be gone.
// So a process rotates only while it owns a marker file, created with O_EXCL: that is
// atomic, and unlike flock() it leaves no kernel lock that could get a suspended process
// killed (LiveContainer has a workaround for exactly that, so it does happen).
static void rotateIfNeededLocked(void) {
    if (gFd < 0 || gSize < gRotateAt || !gOldFilePath || !gRotatingMarkerPath) return;

    int error = 0;
    BOOL pathIsOurFile = NO;
    int marker = open(gRotatingMarkerPath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0644);
    if (marker < 0 && errno == EEXIST) {
        // Another process is rotating. Keep writing where we are (those lines end up in
        // SCTweak.log.1) and look for its new file before the next line. A marker left
        // behind by a process that died in the middle is removed after a while.
        struct stat status;
        if (stat(gRotatingMarkerPath, &status) == 0 && time(NULL) - status.st_mtime > kStaleMarkerSeconds) unlink(gRotatingMarkerPath);
        gLastPathCheck = 0;
        return;
    }
    if (marker < 0) {
        error = errno;
    } else {
        close(marker);
        // Checked while owning the marker: someone may have finished a rotation since the
        // size was read, and then the path already names the new file.
        struct stat onDisk;
        pathIsOurFile = stat(gFilePath, &onDisk) == 0 && onDisk.st_dev == gDevice && onDisk.st_ino == gInode;
        if (pathIsOurFile && rename(gFilePath, gOldFilePath) != 0) error = errno;
        unlink(gRotatingMarkerPath);
    }
    if (error) {
        // Keep writing to the same file and try again after as much again.
        gRotateAt = gSize + kMaxLogBytes;
        noteLocked("log: this file is over %lld bytes but could not be renamed to %s (errno %d, %s); it keeps growing",
                   (long long)kMaxLogBytes, gOldFilePath, error, strerror(error));
        return;
    }
    close(gFd);
    gFd = -1;
    if (openLocked()) continuationLocked(pathIsOurFile ? "the earlier lines are in SCTweak.log.1" : "another process started a new file");
}

static void writeToFile(const char *text, size_t length) {
    os_unfair_lock_lock(&gFileLock);
    if (gFilePath) {
        checkFileLocked();
        if (gFd >= 0 && gLostLines) {
            // The count is kept until this note is really in the file: while the disk stays
            // full the note fails like every other line, and forgetting the count then
            // would make a long gap read as one missing line.
            unsigned lost = gLostLines;
            int lostErrno = gLostErrno;
            if (noteLocked("log: %u line(s) before this one could not be written to the file, or only in part (errno %d, %s); the system log has them",
                           lost, lostErrno, strerror(lostErrno))) {
                gLostLines = 0;
            }
        }
        if (!appendLocked(text, length, NO)) gLostLines++;
        rotateIfNeededLocked();
    }
    os_unfair_lock_unlock(&gFileLock);
}

#pragma mark - Opening

// Tries to open (creating it if needed) the log in `directory`. Returns errno, 0 on success.
static int openLogIn(NSString *directory) {
    if (directory.length == 0) return ENOENT;
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *path = [directory stringByAppendingPathComponent:kLogFileName];
    const char *filePath = path.fileSystemRepresentation;
    if (!filePath) return EINVAL;
    size_t oldLength = strlen(filePath) + 3;
    // A leading dot keeps the marker out of sight in the Files app.
    const char *markerPath = [directory stringByAppendingPathComponent:@".SCTweak.log.rotating"].fileSystemRepresentation;

    os_unfair_lock_lock(&gFileLock);
    gFilePath = strdup(filePath);
    gOldFilePath = malloc(oldLength);
    if (gOldFilePath) snprintf(gOldFilePath, oldLength, "%s.1", filePath);
    gRotatingMarkerPath = markerPath ? strdup(markerPath) : NULL;
    errno = ENOMEM;
    BOOL opened = gFilePath && openLocked();
    int error = opened ? 0 : (errno ? errno : EIO);
    if (!opened) {
        free(gFilePath);
        free(gOldFilePath);
        free(gRotatingMarkerPath);
        gFilePath = gOldFilePath = gRotatingMarkerPath = NULL;
    }
    os_unfair_lock_unlock(&gFileLock);
    if (!opened) return error;

    gDirectory = [directory copy];
    gPath = [path copy];
    return 0;
}

void SCLogOpen(NSString *directoryNextToDylib) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Not NSHomeDirectory(): inside a LiveContainer guest that returns LiveContainer's
        // own container rather than the guest's.
        NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *temporary = NSTemporaryDirectory();

        // Opening the log itself is the writability test: it is the operation that has to
        // work, and it leaves no probe file behind.
        NSString *report;
        int firstError = openLogIn(directoryNextToDylib);
        if (firstError == 0) {
            report = [NSString stringWithFormat:@"the log is in the folder it was asked to use, %@", gDirectory];
        } else {
            NSString *first = directoryNextToDylib.length
                ? [NSString stringWithFormat:@"the folder %@ is not writable (errno %d, %s)", directoryNextToDylib, firstError, strerror(firstError)]
                : @"no folder was given for the log";
            int documentsError = openLogIn(documents);
            int temporaryError = documentsError ? openLogIn(temporary) : 0;
            if (documentsError == 0) {
                report = [NSString stringWithFormat:@"%@, so the log and the files that go with it are in the app's Documents folder, %@", first, gDirectory];
            } else if (temporaryError == 0) {
                report = [NSString stringWithFormat:@"%@ and the app's Documents folder %@ is not writable either (errno %d, %s), so the log is in the temporary folder %@, which the Files app does not show",
                                                    first, documents, documentsError, strerror(documentsError), gDirectory];
            } else {
                report = [NSString stringWithFormat:@"%@, and neither the app's Documents folder %@ (errno %d, %s) nor the temporary folder %@ (errno %d, %s) is writable, so there is NO log file, only the system log (Console on a Mac, filter \"SCTweak\")",
                                                    first, documents, documentsError, strerror(documentsError), temporary, temporaryError, strerror(temporaryError)];
                // The other modules still need a folder name for their own files.
                gDirectory = [temporary copy];
                gPath = [temporary stringByAppendingPathComponent:kLogFileName];
            }
        }
        gOpenReport = report;

        // The file collects many launches over many days and its lines only carry the time
        // of day, so each launch starts with the date. A blank line before it makes the
        // launches easy to find.
        char date[80], line[160];
        struct timeval time;
        struct tm local = localNow(&time);
        formatDate(&local, date, sizeof date);
        int length = snprintf(line, sizeof line, "---- %s: log opened by process %d ----", date, (int)getpid());
        os_unfair_lock_lock(&gFileLock);
        if (gFd >= 0 && length > 0) {
            // A file that is already full is put aside first, so that the header of this
            // launch is at the top of the new file and not at the end of the old one.
            rotateIfNeededLocked();
            appendLocked(line, (size_t)length, gSize > 0);
        }
        os_unfair_lock_unlock(&gFileLock);
    });
}

NSString *SCLogPath(void) { return gPath; }
NSString *SCLogDirectory(void) { return gDirectory; }
NSString *SCLogOpenReport(void) { return gOpenReport; }

#pragma mark - Logging

// A string with half a surrogate pair (a name cut in the middle of an emoji, say) has no
// UTF-8 form, and Foundation then converts nothing at all. The rest of the line is still
// worth having, so encode by hand with '?' for the broken half.
static NSData *lossyUTF8(NSString *message) {
    NSUInteger count = message.length;
    NSMutableData *data = [NSMutableData dataWithCapacity:count + 16];
    for (NSUInteger i = 0; i < count; i++) {
        uint32_t code = [message characterAtIndex:i];
        if (code >= 0xD800 && code <= 0xDBFF && i + 1 < count &&
            [message characterAtIndex:i + 1] >= 0xDC00 && [message characterAtIndex:i + 1] <= 0xDFFF) {
            code = 0x10000 + ((code - 0xD800) << 10) + ([message characterAtIndex:i + 1] - 0xDC00);
            i++;
        } else if (code >= 0xD800 && code <= 0xDFFF) {
            code = '?';
        }
        uint8_t bytes[4];
        NSUInteger used;
        if (code < 0x80) {
            bytes[0] = (uint8_t)code;
            used = 1;
        } else if (code < 0x800) {
            bytes[0] = (uint8_t)(0xC0 | (code >> 6));
            bytes[1] = (uint8_t)(0x80 | (code & 0x3F));
            used = 2;
        } else if (code < 0x10000) {
            bytes[0] = (uint8_t)(0xE0 | (code >> 12));
            bytes[1] = (uint8_t)(0x80 | ((code >> 6) & 0x3F));
            bytes[2] = (uint8_t)(0x80 | (code & 0x3F));
            used = 3;
        } else {
            bytes[0] = (uint8_t)(0xF0 | (code >> 18));
            bytes[1] = (uint8_t)(0x80 | ((code >> 12) & 0x3F));
            bytes[2] = (uint8_t)(0x80 | ((code >> 6) & 0x3F));
            bytes[3] = (uint8_t)(0x80 | (code & 0x3F));
            used = 4;
        }
        [data appendBytes:bytes length:used];
    }
    return data;
}

static void writeLine(NSString *message) {
    // A pool of its own: this is also called on threads that have none, and the UTF-8
    // buffer below is autoreleased.
    @autoreleasepool {
        os_log(OS_LOG_DEFAULT, "[SCTweak] %{public}@", message);

        // A zero character in the text (bytes quoted from a file that is not text, a
        // device name) would end the line there, and with it everything a multi-line
        // message says after it. Show it as \0 instead.
        static NSString *zero;
        static dispatch_once_t zeroOnce;
        dispatch_once(&zeroOnce, ^{ zero = [NSString stringWithCharacters:(const unichar[]){ 0 } length:1]; });
        if ([message rangeOfString:zero options:NSLiteralSearch].location != NSNotFound) {
            message = [message stringByReplacingOccurrencesOfString:zero withString:@"\\0" options:NSLiteralSearch
                                                              range:NSMakeRange(0, message.length)];
        }

        const char *text = message.UTF8String;
        size_t length;
        if (text) {
            length = strlen(text);
        } else {
            NSData *lossy = lossyUTF8(message);
            text = lossy.bytes ?: "";
            length = lossy.length;
        }

        // The command-line probe wants to see the log as it happens.
        static BOOL echo;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ echo = getenv("SCTWEAK_LOG_STDERR") != NULL; });
        if (echo) fprintf(stderr, "%.*s\n", (int)length, text);

        writeToFile(text, length);
    }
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
    if (!gOnceKeys) gOnceKeys = [NSMutableSet set];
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
    if (!gEveryTimes) gEveryTimes = [NSMutableDictionary dictionary];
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
