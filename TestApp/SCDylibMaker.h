// SCDylibMaker — makes a copy of the tweak that carries settings inside itself.
//
// Foundation only, so the macOS tests can use it too. Not part of the shared editor: the
// tweak must not contain the text that marks its settings block a second time.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface SCDylibMaker : NSObject

// A copy of `templateDylib` (the tweak as built) that carries `text` as built-in settings.
// nil with `error` set when the template has no settings block, more than one, or the text
// does not fit.
+ (nullable NSData *)configuredDylibFromTemplate:(NSData *)templateDylib
                                        settings:(NSString *)text
                                           error:(NSString *_Nullable *_Nullable)error;

// The built-in settings of a dylib made that way (empty string for a plain build), or nil
// when it has no settings block.
+ (nullable NSString *)settingsInDylib:(NSData *)dylib;

// How many bytes of settings text a dylib can carry.
+ (NSUInteger)capacity;

@end

NS_ASSUME_NONNULL_END
