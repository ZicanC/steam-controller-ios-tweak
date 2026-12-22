// SCTweakSettings — the tweak's settings as a player edits them, in the test app and in the
// floating menu: what the controls do, in one or more action sets with layers (SCProfile),
// and the options around it.
//
// Foundation only, so the macOS tests can use it too. For the main thread: titles are in the
// language that is in use (SCLanguage.h).

#import <Foundation/Foundation.h>

#import "SCEditorNames.h"
#include "SCProfile.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Options: the settings that are not about a control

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

// What the controls of a set can start from.
@interface SCLayoutTemplate : NSObject
@property (nonatomic, readonly) NSString *title, *detail;
@property (nonatomic, readonly) NSString *text;             // what it changes in the default layout, as "key = value" lines
@end

#pragma mark - The settings

@interface SCTweakSettings : NSObject <NSCopying>

// The tweak's defaults.
- (instancetype)init;

#pragma mark The controls

// What is being edited: an action set, counted from 0, and one of its layers, or -1 for the
// set itself. The first set to begin with. NO, and nothing changes, if it is not there.
@property (nonatomic, readonly) int set, layer;
- (BOOL)editSet:(int)set layer:(int)layer;

// What the controls do there; it is changed with the functions of SCLayout.h. Of a layer it
// is the set with that layer on, and what is changed about it is the layer's. The pointer is
// good for as long as these settings are; what it shows depends on what is being edited.
@property (nonatomic, readonly) SCLayout *layout NS_RETURNS_INNER_POINTER;

// What they would do there if the player had chosen nothing but the behaviors, on which the
// rest depends: the defaults or, for a layer, what the set says.
@property (nonatomic, readonly) const SCLayout *usual NS_RETURNS_INNER_POINTER;
// Whether the player chose something else for this set, or for this layer.
- (BOOL)hasOwnBehavior:(SCSource)source;
- (BOOL)hasOwnValue:(SCSettingID)setting of:(SCSource)source;
- (BOOL)hasOwnCommands:(SCInput)input;
// Another behavior. In a layer the inputs of the source start afresh with it; with the
// behavior of the set they do what they do there.
- (void)setBehavior:(SCBehavior)behavior of:(SCSource)source;
// Back to the usual.
- (void)resetBehaviorOf:(SCSource)source;
- (void)resetCommands:(SCInput)input;
// The two sides of a source change places, in a set also those of its layers.
- (void)swapSidesOf:(SCSource)source;

// How many things about `source` the player chose, as far as they matter with the behavior
// it has. (What a set does without any button being pressed is not counted with the buttons.)
- (NSInteger)changesOfSource:(SCSource)source;

+ (NSArray<SCLayoutTemplate *> *)templates;
// Replaces what the controls of the set do. The gyro, the set's layers and the options stay.
- (void)useTemplate:(SCLayoutTemplate *)template;
// The template it is the same as, or nil, as for a layer.
- (nullable SCLayoutTemplate *)currentTemplate;

#pragma mark Action sets and layers

@property (nonatomic, readonly) const SCProfile *profile NS_RETURNS_INNER_POINTER;
// Whether there is more than the one set.
@property (nonatomic, readonly) BOOL hasSets;

// Both return the number of the new one, or -1 when there are as many as there can be. It is
// a copy of `like`, or, with -1, a set with the default layout or a layer that changes nothing.
- (int)addSetLike:(int)like name:(nullable NSString *)name;
- (int)addLayerTo:(int)set like:(int)like name:(nullable NSString *)name;
// Buttons that changed to it no longer do. The last set stays.
- (void)removeSet:(int)set;
- (void)removeLayer:(int)layer ofSet:(int)set;
// `layer` -1 names the set.
- (void)setName:(nullable NSString *)name ofSet:(int)set layer:(int)layer;

// How many things a layer changes.
- (NSInteger)changesOfLayer:(int)layer inSet:(int)set;
// The one source that a layer changes, or SCSourceCount if it is none or several, or a button.
- (SCSource)onlySourceOfLayer:(int)layer inSet:(int)set;
// Every command in the set itself (not in its layers) that presses `target`: the input, and
// which of its commands it is.
- (void)eachCommandInSet:(int)set pressing:(SCTarget)target do:(void (NS_NOESCAPE ^)(SCInput input, int index, const SCCommand *command))visit;

// Gives `input` a command that presses `target` in the set, beside what it does already. The
// signal of its own that a back button comes with, which few games know, makes way for it.
// NO if there is no room for another command.
- (BOOL)addTarget:(SCTarget)target to:(SCInput)input type:(SCPressType)type inSet:(int)set;
// `input` changes to the set, from every other one, and back to the first with the next press.
// Where it does something already, it takes a long press. NO, and nothing changes, if there is
// no room for that somewhere.
- (BOOL)addSwitchToSet:(int)set with:(SCInput)input;

// Another behavior for `source` for as long as `input` is held: a layer of the set being
// edited. Returns its number, or -1 if there is no room for it.
- (int)addModeShiftOf:(SCSource)source to:(SCBehavior)behavior heldBy:(SCInput)input;

#pragma mark Options

// Every option, in the order shown: the controller, rumble, motion, the language.
+ (NSArray<SCOptionSection *> *)optionSections;
+ (nullable SCOption *)optionForKey:(NSString *)key;
- (NSString *)valueOfOption:(NSString *)key;
// nil goes back to the default. A value the tweak would not take is refused (NO).
- (BOOL)setOption:(NSString *)key value:(nullable NSString *)value;

#pragma mark All of it

// YES once the sets have been exchanged for others altogether (-resetToDefaults,
// -useProfile:), not just changed. Whoever has the tweak use these settings tells it, and
// sets this back to NO.
@property (nonatomic) BOOL startsOver;

- (void)resetToDefaults;
// (What is being edited does not count.)
- (BOOL)isEqualToSettings:(SCTweakSettings *)other;

// What differs from the tweak's defaults, as "key = value" lines under a heading comment:
// the settings for a dylib or an SCTweak.conf.
- (NSString *)configurationText;

// Puts these controls, with all their sets and layers, in place of the present ones. The
// options stay. The first set is being edited then. NO, and nothing changes, without memory.
- (BOOL)useProfile:(const SCProfile *)profile;

// What has to be written above `base` (the settings below it) to get these settings, or nil
// when nothing has to. What the controls do is written whole ("layout = new"): it does not
// change when what is below it does.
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

// Puts a player's text into the name of a command, a set or a layer: as much of it as fits,
// without splitting a character, and without blanks around it.
void SCNameTake(char name[_Nonnull SC_NAME_BYTES], NSString *_Nullable text);

NS_ASSUME_NONNULL_END
