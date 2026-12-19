// SCConfig — settings. Everything that could only be guessed without hardware has a key.
//
// Sources, highest priority first:
//   1. environment variable SCTWEAK_<KEY> (key upper-cased), used by the simulator tests
//   2. SCTweak.conf next to the dylib, "key = value" lines, '#' starts a comment
//   3. the default passed by the caller
// Keys are case-insensitive. Safe to call from any thread after SCConfigLoad.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

void SCConfigLoad(NSString *_Nullable directory);

NSString *SCConfigString(NSString *key, NSString *defaultValue);
double    SCConfigDouble(NSString *key, double defaultValue);
NSInteger SCConfigInteger(NSString *key, NSInteger defaultValue);
BOOL      SCConfigBool(NSString *key, BOOL defaultValue);

// Every key that was read, with the value in effect and where it came from. For the log.
NSString *SCConfigDescription(void);

NS_ASSUME_NONNULL_END
