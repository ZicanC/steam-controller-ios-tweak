// SCTweakSettings — the tweak's settings as a player edits them, in the test app and in the
// floating menu: the layout of the controls (SCLayout) and the options around it.
//
// Foundation only, so the macOS tests can use it too. For the main thread: titles are in the
// language that is in use (SCLanguage.h).

#import <Foundation/Foundation.h>

#import "SCEditorNames.h"
#include "SCLayout.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Options: the settings outside the layout

typedef NS_ENUM(NSInteger, SCOptionKind) {
    SCOptionChoice,         // one of `choices`
    SCOptionNumber,         // `lowest`..`highest`
    SCOptionSwitch,         // "1" or "0"
};

@interface SCOption : NSObject
@property (nonatomic, readonly) NSString *key;              // as in SCTweak.conf
@property (nonatomic, readonly) NSString *title;
@property (nonatomic, readonly, nullable) NSString *detail; // one sentence of explanation
@property (nonatomic, readonly) SCOptionKind kind;
@property (nonatomic, readonly) NSString *defaultValue;     // the tweak's own default
@property (nonatomic, readonly) NSArray<NSString *> *choices;
@property (nonatomic, readonly) NSArray<NSString *> *choiceTitles;
@property (nonatomic, readonly) double lowest, highest;     // what the tweak takes
@property (nonatomic, readonly) double minimum, maximum, step;  // the slider, which covers what is of use
@property (nonatomic, readonly) NSString *unit;             // shown after a number, or empty
@property (nonatomic, readonly) BOOL needsRestart;          // the tweak reads it only when a game starts
- (NSString *)titleForValue:(NSString *)value;
@end

@interface SCOptionSection : NSObject
@property (nonatomic, readonly) NSString *title;
@property (nonatomic, readonly, nullable) NSString *footer;
@property (nonatomic, readonly) NSArray<SCOption *> *options;
@end

#pragma mark - Templates

// A layout to start from.
@interface SCLayoutTemplate : NSObject
@property (nonatomic, readonly) NSString *title, *detail;
@property (nonatomic, readonly) NSString *text;             // what it changes in the default layout, as "key = value" lines
@end

#pragma mark - The settings

@interface SCTweakSettings : NSObject <NSCopying>

// The tweak's defaults.
- (instancetype)init;

// The layout of the controls; changed with the functions of SCLayout.h.
@property (nonatomic, readonly) SCLayout *layout NS_RETURNS_INNER_POINTER;

+ (NSArray<SCLayoutTemplate *> *)templates;
// Replaces the layout; the options stay.
- (void)useTemplate:(SCLayoutTemplate *)template;
// The template the layout is equal to, or nil.
- (nullable SCLayoutTemplate *)currentTemplate;
// How many things about `source` differ from the default layout, as far as they matter with
// the behavior it has.
- (NSInteger)changesOfSource:(SCSource)source;

// Every option, in the order shown: the controller, rumble, gyro, the language.
+ (NSArray<SCOptionSection *> *)optionSections;
+ (nullable SCOption *)optionForKey:(NSString *)key;
- (NSString *)valueOfOption:(NSString *)key;
// nil goes back to the default. A value the tweak would not take is refused (NO).
- (BOOL)setOption:(NSString *)key value:(nullable NSString *)value;

- (void)resetToDefaults;
- (BOOL)isEqualToSettings:(SCTweakSettings *)other;

// What differs from the tweak's defaults, as "key = value" lines under a heading comment:
// the settings for a dylib or an SCTweak.conf.
- (NSString *)configurationText;

// What has to be written above `base` (the settings below it) to get these settings, or nil
// when nothing has to. A layout is written whole ("layout = full"): it does not change when
// the one below it does.
- (nullable NSString *)textOverBase:(SCTweakSettings *)base;

// Reads "key = value" lines (or "key=value;key=value") on top of what there is, with the
// outcome they have in the tweak. Lines that are not understood are added to `problems` as
// they are.
- (void)applyConfigurationText:(NSString *)text problems:(nullable NSMutableArray<NSString *> *)problems;

// The lines of `text` whose key is none of these settings: one of the tweak's that has no
// place in the editor, or one of somebody else's. For whoever writes a text again.
+ (NSArray<NSString *> *)foreignLinesOf:(NSString *)text;

// Kept between launches of the test app. What version 0.1.0 kept is converted.
- (void)loadFromUserDefaults:(NSUserDefaults *)defaults;
- (void)saveToUserDefaults:(NSUserDefaults *)defaults;

@end

NS_ASSUME_NONNULL_END
