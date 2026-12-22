// SCLayoutTitles — what the parts of a layout are called on the screen, with a sentence of
// explanation where the name does not say it all, and which settings belong together.
//
// Foundation only: a test checks that nothing a layout can contain is without a name.
// Action sets and layers go by the names the player gave them. For those of a profile some
// functions take the profile and the set in it that is meant; without one (NULL) sets and
// layers have their numbers.

#import <Foundation/Foundation.h>

#import "SCEditorNames.h"
#include "SCProfile.h"
#include "SCSteamLayout.h"

NS_ASSUME_NONNULL_BEGIN

NSString *SCSourceTitle(SCSource source);

NSString *SCBehaviorTitle(SCSource source, SCBehavior behavior);
NSString *SCBehaviorDetail(SCSource source, SCBehavior behavior);

NSString *SCInputTitle(SCInput input);              // "按下", where it stands below its source
NSString *SCControlTitle(SCInput input);            // "按下右触控板", where it stands alone
// `layout`: the one it belongs to. What it takes can depend on the settings of its source.
NSString *_Nullable SCInputDetail(SCInput input, const SCLayout *layout);

NSString *SCSetTitle(const SCProfile *_Nullable profile, int set);              // "驾驶", "默认", "动作集 2"
NSString *SCLayerTitle(const SCProfile *_Nullable profile, int set, int layer); // "瞄准", "动作层 1"

NSString *SCTargetTitle(SCTarget target, const SCProfile *_Nullable profile, int set);      // "十字键 上", "换到动作集“驾驶”"
NSString *SCTargetShortTitle(SCTarget target);      // "上", for a key in the picture of a controller

NSString *SCPressTitle(SCPressType type);
NSString *SCPressDetail(SCPressType type);

NSString *SCHapticLevelTitle(SCHapticLevel level);

NSString *SCSettingTitle(SCSource source, SCSettingID setting);
NSString *_Nullable SCSettingDetail(SCSource source, SCSettingID setting);
NSString *SCSettingChoiceTitle(SCSettingID setting, int choice);
NSString *_Nullable SCSettingChoiceDetail(SCSettingID setting, int choice);
NSString *SCSettingValueText(SCSettingID setting, int value);       // "75%", "开", "右摇杆", "L4、按下右触控板"

@interface SCSettingGroup : NSObject
@property (nonatomic, readonly) NSString *title;
@property (nonatomic, readonly) NSArray<NSNumber *> *settings;      // SCSettingID
@end

// Every setting of `source`, each in one group, in the order shown. Which of them have an
// effect depends on the layout: SCSettingApplies.
NSArray<SCSettingGroup *> *SCSettingGroups(SCSource source);

// The command's own name, or what it presses: "A + B", "左 → 右" when it goes through them
// by turns; "什么都不按" without a target.
NSString *SCCommandTitle(const SCCommand *command, const SCProfile *_Nullable profile, int set);
// What makes it more than a plain press: "长按 400 毫秒 · 连发", "按住 L4 时", or nil.
NSString *_Nullable SCCommandNotes(SCInput input, const SCCommand *command, const SCProfile *_Nullable profile, int set);

// What is not the same as in a layout from Steam: which control it is about ("L4（左上）", or
// nil), what is said about it ("键盘按键"), and what the file has there ("W、空格", or nil).
NSString *_Nullable SCSteamNotePlace(const SCSteamNote *note);
NSString *SCSteamNoteTitle(const SCSteamNote *note);
NSString *_Nullable SCSteamNoteText(const SCSteamNote *note);

NS_ASSUME_NONNULL_END
