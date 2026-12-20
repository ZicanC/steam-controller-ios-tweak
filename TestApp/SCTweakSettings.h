// SCTweakSettings — the settings a player can choose in the test app, and the configured
// copy of the tweak made from them.
//
// Foundation only, so the macOS tests can use it too.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SCSettingKind) {
    SCSettingChoice,        // one of `choices`
    SCSettingNumber,        // `minimum`..`maximum` in steps of `step`
    SCSettingSwitch,        // "1" or "0"
};

@interface SCSetting : NSObject
@property (nonatomic, readonly) NSString *key;              // as in SCTweak.conf
@property (nonatomic, readonly) NSString *title;
@property (nonatomic, readonly, nullable) NSString *detail; // one sentence under the title
@property (nonatomic, readonly) SCSettingKind kind;
@property (nonatomic, readonly) NSString *defaultValue;     // the tweak's own default
@property (nonatomic, readonly) NSArray<NSString *> *choices;
@property (nonatomic, readonly) NSArray<NSString *> *choiceTitles;
@property (nonatomic, readonly) double minimum, maximum, step;
- (NSString *)titleForValue:(NSString *)value;
@end

@interface SCSettingSection : NSObject
@property (nonatomic, readonly) NSString *title;
@property (nonatomic, readonly, nullable) NSString *footer;
@property (nonatomic, readonly) NSArray<SCSetting *> *settings;
@end

@interface SCTweakSettings : NSObject

// Every setting the app offers, in the order shown.
+ (NSArray<SCSettingSection *> *)sections;
+ (nullable SCSetting *)settingForKey:(NSString *)key;

// Starts from the tweak's defaults.
- (instancetype)init;

// The value in effect for `key` (the default when none was chosen).
- (NSString *)settingValueForKey:(NSString *)key;
// Sets `value`, or goes back to the default when `value` is nil. Values outside a setting's
// choices or range are refused (returns NO).
- (BOOL)setSettingValue:(nullable NSString *)value forKey:(NSString *)key;
- (void)resetToDefaults;

// Only the settings that differ from the defaults, as "key = value" lines with a heading
// comment. Empty (apart from the heading) when everything is at its default.
- (NSString *)configurationText;

// Reads "key = value" lines (or "key=value;key=value"), as written by configurationText or
// by hand. Unknown keys and refused values are listed in `problems`.
- (void)applyConfigurationText:(NSString *)text problems:(NSMutableArray<NSString *> *_Nullable)problems;

// Kept between launches.
- (void)loadFromUserDefaults:(NSUserDefaults *)defaults;
- (void)saveToUserDefaults:(NSUserDefaults *)defaults;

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
