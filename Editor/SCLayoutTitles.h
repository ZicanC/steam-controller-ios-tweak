// SCLayoutTitles — what the parts of a layout are called on the screen, with a sentence of
// explanation where the name does not say it all, and which settings belong together.
//
// Foundation only: a test checks that nothing a layout can contain is without a name.

#import <Foundation/Foundation.h>

#import "SCEditorNames.h"
#include "SCLayout.h"

NS_ASSUME_NONNULL_BEGIN

NSString *SCSourceTitle(SCSource source);

NSString *SCBehaviorTitle(SCSource source, SCBehavior behavior);
NSString *SCBehaviorDetail(SCSource source, SCBehavior behavior);

NSString *SCInputTitle(SCInput input);
NSString *_Nullable SCInputDetail(SCInput input);

NSString *SCTargetTitle(SCTarget target);           // "十字键 上"
NSString *SCTargetShortTitle(SCTarget target);      // "上", for a key in the picture of a controller

NSString *SCPressTitle(SCPressType type);
NSString *SCPressDetail(SCPressType type);

NSString *SCHapticLevelTitle(SCHapticLevel level);

NSString *SCSettingTitle(SCSource source, SCSettingID setting);
NSString *_Nullable SCSettingDetail(SCSource source, SCSettingID setting);
NSString *SCSettingChoiceTitle(SCSettingID setting, int choice);
NSString *_Nullable SCSettingChoiceDetail(SCSettingID setting, int choice);
NSString *SCSettingValueText(SCSettingID setting, int value);       // "75%", "开", "右摇杆"

@interface SCSettingGroup : NSObject
@property (nonatomic, readonly) NSString *title;
@property (nonatomic, readonly) NSArray<NSNumber *> *settings;      // SCSettingID
@end

// Every setting of `source`, each in one group, in the order shown. Which of them have an
// effect depends on the layout: SCSettingApplies.
NSArray<SCSettingGroup *> *SCSettingGroups(SCSource source);

// The command's own name, or what it presses: "A + B", "左 → 右" when it goes through them
// by turns; "什么都不按" without a target.
NSString *SCCommandTitle(const SCCommand *command);
// What makes it more than a plain press: "长按 400 毫秒 · 连发", or nil.
NSString *_Nullable SCCommandNotes(SCInput input, const SCCommand *command);
// All commands of an input in one line: "A · 长按 X", or nil without any.
NSString *_Nullable SCCommandListSummary(const SCCommandList *list);

NS_ASSUME_NONNULL_END
