// SCLog — the tweak's log file. On a non-jailbroken iPad this file is the only way to see
// what happened, so everything that can only be learned on hardware is written here.
//
// The file is SCTweak.log next to the dylib (visible in Files under
// On My iPad > LiveContainer > Tweaks > <folder>), or the guest app's Documents folder if
// that location is not writable. Safe to call from any thread, and from the dylib
// constructor before main().
//
// Every line is in the file when the call returns (one write(2) on an O_APPEND descriptor,
// no queue), so the lines written just before a crash are the last lines of the file.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Opens the log and writes a line with the full date, which starts this launch's part of
// the file. `directoryNextToDylib` may be nil. Call once, early; later calls do nothing.
void SCLogOpen(NSString *_Nullable directoryNextToDylib);

// Path of the log file once open, else nil.
NSString *_Nullable SCLogPath(void);

// Directory the log lives in; the config and raw dump use the same one.
NSString *_Nullable SCLogDirectory(void);

// One sentence for the log: which folder the log went to and, when that is not the folder
// SCLogOpen was given, why not. nil before SCLogOpen.
NSString *_Nullable SCLogOpenReport(void);

// The local date and time with the UTC offset, "2026-12-19 20:15:03 +0100 (CET)". The
// lines of the log carry only the time of day; this is for header lines.
NSString *SCLogDateString(void);

void SCLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

// Logs only the first time `key` is seen in this process.
void SCLogOnce(NSString *key, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);

// Logs at most once every `seconds` per `key`.
void SCLogEvery(NSString *key, NSTimeInterval seconds, NSString *format, ...) NS_FORMAT_FUNCTION(3, 4);

// "prefix: 01 02 03 ..." (at most 64 bytes shown).
void SCLogHex(NSString *prefix, const uint8_t *bytes, size_t length);

NSString *SCHexString(const uint8_t *bytes, size_t length);

// Seconds on the uptime clock, the same clock CoreMotion timestamps use.
double SCUptime(void);

NS_ASSUME_NONNULL_END
