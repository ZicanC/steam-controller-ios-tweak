// SCConfig — settings. Everything that could only be guessed without hardware has a key.
//
// Sources, highest priority first:
//   1. environment variable SCTWEAK_<KEY> (key upper-cased), used by the simulator tests
//   2. what was changed in the floating menu inside this app (SCConfigSetInGame), kept in
//      SCTweak.<bundle id>.conf next to the dylib; it holds for that app only
//   3. SCTweak.conf next to the dylib, "key = value" lines, '#' starts a comment, ';' stands
//      between several settings on one line
//   4. settings built into the dylib (SCConfigSetEmbedded; the test app writes them when it
//      makes a configured copy of the dylib), in the same format
//   5. the default passed by the caller
// Keys are case-insensitive. Safe to call from any thread after SCConfigLoad.
//
// A setting that is silently not applied costs a whole test session on the iPad, so this
// module accounts for everything it was given: where it looked for the file and what it
// found (SCConfigLoadReport), every value that could not be understood (a warning in the
// log and a note in SCConfigDescription), and every key nobody asked for
// (SCConfigUnusedReport).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Settings built into the dylib, in SCTweak.conf format. Call before SCConfigLoad*; nil or
// empty for none.
void SCConfigSetEmbedded(NSString *_Nullable text);

// The app this process is, for the name of its own file (source 2). Call before SCConfigLoad*;
// without it there is no such file.
void SCConfigSetAppIdentifier(NSString *_Nullable identifier);

// Reads SCTweak.conf from `directory`. Logs nothing itself; see SCConfigLoadReport.
void SCConfigLoad(NSString *_Nullable directory);

// The same, looking in several folders in turn and using the first SCTweak.conf found.
void SCConfigLoadFromDirectories(NSArray<NSString *> *directories);

// For the log, one or more lines that each start with "config:". Says, for each folder,
// the path looked for and whether the file was found, missing or unreadable (with the
// error); the text encoding it was read with; when it is missing, the files in that folder
// whose names start with "sctweak" (a config saved as SCTweak.conf.txt, with other
// capitals, or switched off as SCTweak.conf.disabled); and every line of the file that is
// neither empty, a comment, nor "key = value", with its line number.
NSString *SCConfigLoadReport(void);

// A numeric or boolean value that cannot be understood (1,5 / 300 dps / ja), or a whole
// number too large to hold, gives the default, one warning in the log that names the key,
// the text and the default, and a note in SCConfigDescription.
NSString *SCConfigString(NSString *key, NSString *defaultValue);
double    SCConfigDouble(NSString *key, double defaultValue);
NSInteger SCConfigInteger(NSString *key, NSInteger defaultValue);
BOOL      SCConfigBool(NSString *key, BOOL defaultValue);

// Settings that one module reads as a whole (the layout of the controls): calls `visit` for
// each source that has any whose key `owns` accepts, from the lowest priority to the
// highest. `place` names the source in the words of the log. Those keys count as read.
void SCConfigReadGroup(BOOL (^NS_NOESCAPE owns)(NSString *key),
                       void (^NS_NOESCAPE visit)(NSString *place, NSArray<NSString *> *keys, NSArray<NSString *> *values));

typedef NS_ENUM(NSInteger, SCConfigSource) {
    SCConfigSourceBuiltIn,      // built into the dylib
    SCConfigSourceFile,         // SCTweak.conf
    SCConfigSourceInGame,       // the floating menu in this app
};

// The settings of one source as "key = value" lines without comments; nil when it has none.
NSString *_Nullable SCConfigSourceText(SCConfigSource source);

// Replaces everything that was changed in the floating menu. In effect at once for whoever
// asks from now on, and on the disk a moment later (several calls in a row are written
// once). nil or a text without settings removes the file: the sources below hold again.
// `saved` is called on the main queue once the last of them is on the disk, or could not be
// written (`problem`, in the system's words).
void SCConfigSetInGame(NSString *_Nullable text, void (^_Nullable saved)(NSString *_Nullable problem));
// Writes what is still waiting to be written, now. For the moment the app is left.
void SCConfigFlushInGame(void);

// Every key that was read, with the value in effect and where it came from. For the log.
NSString *SCConfigDescription(void);

// Keys that are in the file but that no module has asked for so far, as written in the
// file. Call after every module has read its settings.
NSArray<NSString *> *SCConfigUnusedKeys(void);

// One line for the log about those keys and about SCTWEAK_* environment variables nobody
// asked for: "not used in this run (misspelt, or not applicable to this mode)", with the
// line numbers and the nearest key that was asked for. A variable whose name is not in
// capitals throughout (SCTWEAK_gyroScale) is listed too, because it is never read. nil
// when there is nothing to say (no config file and no stray variable).
NSString *_Nullable SCConfigUnusedReport(void);

NS_ASSUME_NONNULL_END
