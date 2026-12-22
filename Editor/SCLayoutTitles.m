// SCLayoutTitles — see SCLayoutTitles.h.

#import "SCLayoutTitles.h"

static BOOL isPad(SCSource s) { return s == SCSourceLeftPad || s == SCSourceRightPad; }
static BOOL isTrigger(SCSource s) { return s == SCSourceLeftTrigger || s == SCSourceRightTrigger; }

#pragma mark - Sources, behaviors, inputs

NSString *SCSourceTitle(SCSource source) {
    switch (source) {
        case SCSourceButtons:      return @"按键";
        case SCSourceDpad:         return @"十字键";
        case SCSourceLeftTrigger:  return @"左扳机 LT";
        case SCSourceRightTrigger: return @"右扳机 RT";
        case SCSourceLeftStick:    return @"左摇杆";
        case SCSourceRightStick:   return @"右摇杆";
        case SCSourceLeftPad:      return @"左触控板";
        case SCSourceRightPad:     return @"右触控板";
        case SCSourceCount:        break;
    }
    return @"?";
}

NSString *SCBehaviorTitle(SCSource source, SCBehavior behavior) {
    switch (behavior) {
        case SCBehaviorNone:           return @"关闭";
        case SCBehaviorButtons:        return @"按键";
        case SCBehaviorDirectionalPad: return @"十字键";
        case SCBehaviorButtonPad:      return @"四个按键";
        case SCBehaviorSingleButton:   return @"一个按键";
        case SCBehaviorJoystick:       return isPad(source) ? @"摇杆（按手指位置）" : @"摇杆";
        case SCBehaviorAsJoystick:     return @"滑动转视角（像鼠标）";
        case SCBehaviorTrigger:        return @"扳机";
        case SCBehaviorCount:          break;
    }
    return @"?";
}

NSString *SCBehaviorDetail(SCSource source, SCBehavior behavior) {
    BOOL pad = isPad(source), dpad = source == SCSourceDpad;
    switch (behavior) {
        case SCBehaviorNone:           return @"什么都不做";
        case SCBehaviorButtons:        return @"每个键各按各的";
        case SCBehaviorDirectionalPad: return pad ? @"触控板分成上、下、左、右" : dpad ? @"上、下、左、右" : @"推摇杆等于按方向键";
        case SCBehaviorButtonPad:      return pad ? @"上下左右四个圆形按键，默认是 Y、A、X、B" : @"上下左右变成 Y、A、X、B，也可以各自改";
        case SCBehaviorSingleButton:   return @"整块触控板就是一个按键，只看按下和触摸";
        case SCBehaviorJoystick:       return pad ? @"手指离中心多远，摇杆就推多远；也可以改成手指落下处为中心" : dpad ? @"按方向键等于把摇杆推到底" : @"原样当摇杆用";
        case SCBehaviorAsJoystick:     return @"手指滑动时推摇杆，停下就回中，甩一下会继续转";
        case SCBehaviorTrigger:        return @"有行程的扳机，轻扣和扣到底还可以各按一个键";
        case SCBehaviorCount:          break;
    }
    return @"";
}

NSString *SCInputTitle(SCInput input) {
    switch (input) {
        case SCInputA: return @"A";
        case SCInputB: return @"B";
        case SCInputX: return @"X";
        case SCInputY: return @"Y";
        case SCInputLB: return @"LB";
        case SCInputRB: return @"RB";
        case SCInputL4: return @"L4（左上）";
        case SCInputR4: return @"R4（右上）";
        case SCInputL5: return @"L5（左下）";
        case SCInputR5: return @"R5（右下）";
        case SCInputLGrip: return @"握住左握把";
        case SCInputRGrip: return @"握住右握把";
        case SCInputView: return @"View";
        case SCInputMenu: return @"Menu";
        case SCInputSteam: return @"Steam";
        case SCInputQAM: return @"“…”键";
        case SCInputLTSoft: case SCInputRTSoft: return @"轻扣";
        case SCInputLTFull: case SCInputRTFull: return @"扣到底";
        case SCInputLStickClick: case SCInputRStickClick: case SCInputLPadClick: case SCInputRPadClick: return @"按下";
        case SCInputLStickTouch: case SCInputRStickTouch: case SCInputLPadTouch: case SCInputRPadTouch: return @"触摸";
        case SCInputLStickRing: case SCInputRStickRing: case SCInputLPadRing: case SCInputRPadRing: return @"外圈";
        case SCInputDpadUp: case SCInputLStickUp: case SCInputRStickUp: case SCInputLPadUp: case SCInputRPadUp: return @"上";
        case SCInputDpadDown: case SCInputLStickDown: case SCInputRStickDown: case SCInputLPadDown: case SCInputRPadDown: return @"下";
        case SCInputDpadLeft: case SCInputLStickLeft: case SCInputRStickLeft: case SCInputLPadLeft: case SCInputRPadLeft: return @"左";
        case SCInputDpadRight: case SCInputLStickRight: case SCInputRStickRight: case SCInputLPadRight: case SCInputRPadRight: return @"右";
        case SCInputCount: break;
    }
    return @"?";
}

NSString *SCInputDetail(SCInput input) {
    switch (input) {
        case SCInputLTSoft: case SCInputRTSoft: return @"扳机过了触发点";
        case SCInputLTFull: case SCInputRTFull: return @"扳机按到最底";
        case SCInputLStickRing: case SCInputRStickRing: return @"推到靠近边缘，例如用来冲刺";
        case SCInputLPadRing: case SCInputRPadRing: return @"手指在靠近边缘处";
        default: return nil;
    }
}

#pragma mark - Targets

NSString *SCTargetTitle(SCTarget target) {
    switch (target) {
        case SCTargetNone: return @"什么都不按";
        case SCTargetDpadUp: return @"十字键 上";
        case SCTargetDpadDown: return @"十字键 下";
        case SCTargetDpadLeft: return @"十字键 左";
        case SCTargetDpadRight: return @"十字键 右";
        case SCTargetLStickUp: return @"左摇杆 上";
        case SCTargetLStickDown: return @"左摇杆 下";
        case SCTargetLStickLeft: return @"左摇杆 左";
        case SCTargetLStickRight: return @"左摇杆 右";
        case SCTargetRStickUp: return @"右摇杆 上";
        case SCTargetRStickDown: return @"右摇杆 下";
        case SCTargetRStickLeft: return @"右摇杆 左";
        case SCTargetRStickRight: return @"右摇杆 右";
        case SCTargetPaddleL4: return @"背键 L4";
        case SCTargetPaddleR4: return @"背键 R4";
        case SCTargetPaddleL5: return @"背键 L5";
        case SCTargetPaddleR5: return @"背键 R5";
        case SCTargetOverlay: return @"悬浮菜单";
        case SCTargetQAM: return @"“…”键";
        default: return SCTargetShortTitle(target);
    }
}

NSString *SCTargetShortTitle(SCTarget target) {
    switch (target) {
        case SCTargetNone: return @"无";
        case SCTargetA: return @"A";
        case SCTargetB: return @"B";
        case SCTargetX: return @"X";
        case SCTargetY: return @"Y";
        case SCTargetLB: return @"LB";
        case SCTargetRB: return @"RB";
        case SCTargetLT: return @"LT";
        case SCTargetRT: return @"RT";
        case SCTargetL3: return @"L3";
        case SCTargetR3: return @"R3";
        case SCTargetDpadUp: case SCTargetLStickUp: case SCTargetRStickUp: return @"上";
        case SCTargetDpadDown: case SCTargetLStickDown: case SCTargetRStickDown: return @"下";
        case SCTargetDpadLeft: case SCTargetLStickLeft: case SCTargetRStickLeft: return @"左";
        case SCTargetDpadRight: case SCTargetLStickRight: case SCTargetRStickRight: return @"右";
        case SCTargetMenu: return @"Menu";
        case SCTargetView: return @"View";
        case SCTargetSteam: return @"Steam";
        case SCTargetPaddleL4: return @"L4";
        case SCTargetPaddleR4: return @"R4";
        case SCTargetPaddleL5: return @"L5";
        case SCTargetPaddleR5: return @"R5";
        case SCTargetQAM: return @"…";
        case SCTargetOverlay: return @"悬浮菜单";
        case SCTargetCount: break;
    }
    return @"?";
}

#pragma mark - Commands

NSString *SCPressTitle(SCPressType type) {
    switch (type) {
        case SCPressRegular: return @"普通按下";
        case SCPressLong:    return @"长按";
        case SCPressDouble:  return @"双击";
        case SCPressStart:   return @"按下瞬间";
        case SCPressRelease: return @"松开瞬间";
        case SCPressTypeCount: break;
    }
    return @"?";
}

NSString *SCPressDetail(SCPressType type) {
    switch (type) {
        case SCPressRegular: return @"按住多久就按多久";
        case SCPressLong:    return @"按住超过设定的时间才触发，松开时结束";
        case SCPressDouble:  return @"短时间内按第二下时触发，松开时结束";
        case SCPressStart:   return @"按下的那一刻点一下";
        case SCPressRelease: return @"松开的那一刻点一下";
        case SCPressTypeCount: break;
    }
    return @"";
}

NSString *SCHapticLevelTitle(SCHapticLevel level) {
    switch (level) {
        case SCHapticOff:    return @"关";
        case SCHapticLow:    return @"低";
        case SCHapticMedium: return @"中";
        case SCHapticHigh:   return @"高";
        case SCHapticLevelCount: break;
    }
    return @"?";
}

NSString *SCCommandTitle(const SCCommand *command) {
    if (command->name[0]) return @(command->name) ?: @"?";
    if (command->targetCount == 0) return SCTargetTitle(SCTargetNone);
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (int i = 0; i < command->targetCount; i++) [titles addObject:SCTargetTitle((SCTarget)command->targets[i])];
    return [titles componentsJoinedByString:command->cycle ? @" → " : @" + "];
}

NSString *SCCommandNotes(SCInput input, const SCCommand *command) {
    NSMutableArray<NSString *> *notes = [NSMutableArray array];
    if (command->type != SCPressRegular) {
        BOOL timed = command->type == SCPressLong || command->type == SCPressDouble;
        [notes addObject:timed ? [NSString stringWithFormat:@"%@ %d 毫秒", SCPressTitle((SCPressType)command->type), command->pressTime]
                               : SCPressTitle((SCPressType)command->type)];
    }
    if (command->name[0] && command->targetCount) {
        SCCommand plain = *command;
        plain.name[0] = 0;
        [notes addObject:SCCommandTitle(&plain)];
    }
    if (command->repeat) [notes addObject:@"连发"];
    if (command->toggle) [notes addObject:@"按一下保持"];
    if (command->cycle) [notes addObject:@"轮流"];
    if (command->invert) [notes addObject:@"没按时触发"];
    if (command->startDelay) [notes addObject:[NSString stringWithFormat:@"延迟 %d 毫秒", command->startDelay]];
    if (command->endDelay) [notes addObject:[NSString stringWithFormat:@"多按 %d 毫秒", command->endDelay]];
    if (command->haptics != SCCommandMake(input, (SCPressType)command->type).haptics) {
        [notes addObject:[@"震感" stringByAppendingString:SCHapticLevelTitle((SCHapticLevel)command->haptics)]];
    }
    return notes.count ? [notes componentsJoinedByString:@" · "] : nil;
}

NSString *SCCommandListSummary(const SCCommandList *list) {
    if (list->count == 0) return nil;
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (int i = 0; i < list->count; i++) {
        const SCCommand *command = &list->commands[i];
        NSString *title = SCCommandTitle(command);
        [titles addObject:command->type == SCPressRegular ? title : [NSString stringWithFormat:@"%@ %@", SCPressTitle((SCPressType)command->type), title]];
    }
    return [titles componentsJoinedByString:@" · "];
}

#pragma mark - Settings

NSString *SCSettingTitle(SCSource source, SCSettingID setting) {
    switch (setting) {
        case SCSetRequiresClick: case SCSetButtonRequiresClick: return @"需要按下";
        case SCSetHaptics: return @"指令的震感";
        case SCSetDpadLayout: return @"方向布局";
        case SCSetOverlap: return @"斜向范围";
        case SCSetDeadZone: return @"死区";
        case SCSetPulseInterval: return @"脉冲间隔";
        case SCSetPulseShare: return @"最短按住比例";
        case SCSetButtonRadius: return @"按键大小";
        case SCSetButtonDistance: return @"按键离中心的距离";
        case SCSetRingRadius: return @"外圈半径";
        case SCSetRingInvert: return @"改成内圈";
        case SCSetTriggerStyle: return @"轻扣方式";
        case SCSetTriggerThreshold: return @"轻扣触发点";
        case SCSetTriggerRepeat: return @"连发";
        case SCSetTriggerRepeatInterval: return @"连发间隔";
        case SCSetTriggerOutput: return @"行程交给";
        case SCSetRangeStart: return @"行程起点";
        case SCSetRangeEnd: return @"行程终点";
        case SCSetOutputStick: return @"输出到";
        case SCSetOutputAxis: return @"输出方向";
        case SCSetCurve: return @"响应曲线";
        case SCSetCurveExponent: return @"曲线指数";
        case SCSetCurveStyle: return @"曲线的计算";
        case SCSetScaleX: return @"左右灵敏度";
        case SCSetScaleY: return @"上下灵敏度";
        case SCSetInvertX: return @"左右反转";
        case SCSetInvertY: return @"上下反转";
        case SCSetRotation: return @"旋转";
        case SCSetDeadZoneSource: return @"死区";
        case SCSetInnerDeadZone: return @"内死区";
        case SCSetOuterDeadZone: return @"外死区";
        case SCSetDeadZoneShape: return @"死区形状";
        case SCSetAntiDeadZone: return @"抵消游戏的死区";
        case SCSetAntiDeadZoneBuffer: return @"抵消的缓冲";
        case SCSetFloating: return @"手指落下处为中心";
        case SCSetFloatingArea: return @"可以落下的范围";
        case SCSetFloatingRange: return @"推到底的距离";
        case SCSetSlideHaptics: return @"滑动震感";
        case SCSetSensitivity: return @"灵敏度";
        case SCSetVerticalScale: return @"上下灵敏度比例";
        case SCSetPrecision: return @"慢速精细度";
        case SCSetMoveThreshold: return @"起动距离";
        case SCSetMinOutputX: return @"左右最小输出";
        case SCSetMinOutputY: return @"上下最小输出";
        case SCSetFriction: return @"甩动后的摩擦";
        case SCSetVerticalFriction: return @"上下摩擦比例";
        case SCSetEdgeSpin: return @"边缘持续转动";
        case SCSetEdgeRadius: return @"边缘的位置";
        case SCSetDampening: return @"扣扳机时减速";
        case SCSetDampeningAmount: return @"减速程度";
        case SCSettingCount: break;
    }
    return @"?";
}

NSString *SCSettingDetail(SCSource source, SCSettingID setting) {
    BOOL pad = isPad(source), trigger = isTrigger(source);
    switch (setting) {
        case SCSetRequiresClick: case SCSetButtonRequiresClick: return @"打开后，要按下触控板才算；关闭时，手指碰到就算";
        case SCSetHaptics: return @"可以统一决定，也可以由每个指令自己定";
        case SCSetOverlap: return @"越大，越容易同时按下两个方向";
        case SCSetDeadZone: return @"离中心这么近时，什么方向都不按";
        case SCSetPulseInterval: return @"方向键多久按一次";
        case SCSetPulseShare: return @"刚推出死区时，每次按住多久；推得越远按得越久";
        case SCSetRingRadius: return @"超过这个距离时触发“外圈”";
        case SCSetRingInvert: return @"反过来，在这个距离以内时触发";
        case SCSetTriggerThreshold: return @"扣到多深算“轻扣”";
        case SCSetTriggerRepeat: return @"按住扳机时，“轻扣”和“扣到底”的指令反复按下";
        case SCSetTriggerOutput: return @"扳机的行程由游戏的哪个扳机收到";
        case SCSetRangeStart: return @"扣到这里之前没有输出，也就是扳机的死区";
        case SCSetRangeEnd: return @"扣到这里就算 100%";
        case SCSetCurveExponent: return @"100% 是线性；越大起步越柔和，越小越灵敏";
        case SCSetScaleX: return @"推到底时左右能到多少";
        case SCSetScaleY: return @"推到底时上下能到多少";
        case SCSetRotation: return @"把所有方向顺时针转过这个角度";
        case SCSetInnerDeadZone: return @"离中心这么近时没有输出";
        case SCSetOuterDeadZone: return @"推到这里就算推到底";
        case SCSetAntiDeadZone: return @"一动就至少输出这么多，用来越过游戏自带的死区";
        case SCSetAntiDeadZoneBuffer: return @"在这个范围内逐渐加上去，避免一动就跳";
        case SCSetFloating: return @"打开后，手指碰到哪里，哪里就是摇杆的中心";
        case SCSetFloatingArea: return @"落在这个范围以外时，仍以触控板中心为准";
        case SCSetFloatingRange: return @"手指滑这么远，摇杆就推到底；越小越灵敏";
        case SCSetSlideHaptics: return pad ? @"手指滑动时的轻微颗粒感" : @"推动摇杆时的轻微颗粒感";
        case SCSetSensitivity: return @"手指滑得一样快时，视角转得多快";
        case SCSetVerticalScale: return @"上下方向是左右方向的多少";
        case SCSetPrecision: return @"越高，慢慢滑动时起步越柔和";
        case SCSetMoveThreshold: return @"手指落下后滑过这么远才开始转，避免一碰就动";
        case SCSetMinOutputX: case SCSetMinOutputY: return @"最慢的滑动也至少推这么多，用来越过游戏的死区；太大时会一顿一顿";
        case SCSetFriction: return @"手指甩开后，视角继续转多久";
        case SCSetVerticalFriction: return @"越大，上下方向停得越快";
        case SCSetEdgeSpin: return @"手指停在边缘时，按这个力度一直转；0 为关闭";
        case SCSetDampening: return @"扣扳机时手指难免带动触控板，让它动得少一些";
        case SCSetCurve: return trigger ? @"扳机扣到一半时输出多少" : nil;
        default: return nil;
    }
}

NSString *SCSettingChoiceTitle(SCSettingID setting, int choice) {
    NSArray<NSString *> *titles = @[];
    switch (setting) {
        case SCSetHaptics:         titles = @[@"按各个指令的设置", @"关", @"低", @"中", @"高"]; break;
        case SCSetDpadLayout:      titles = @[@"8 方向", @"4 方向", @"模拟摇杆", @"8 方向，斜向收窄"]; break;
        case SCSetTriggerStyle:    titles = @[@"普通", @"灵敏扳机", @"腰射（快）", @"腰射（中）", @"腰射（慢）", @"腰射（二选一）"]; break;
        case SCSetTriggerOutput:   titles = @[@"不输出", @"左扳机 LT", @"右扳机 RT"]; break;
        case SCSetOutputStick:     titles = @[@"左摇杆", @"右摇杆"]; break;
        case SCSetOutputAxis:      titles = @[@"上下和左右", @"只有左右", @"只有上下"]; break;
        case SCSetCurve:           titles = @[@"线性", @"灵敏", @"柔和", @"很柔和", @"自定义"]; break;
        case SCSetCurveStyle:      titles = @[@"按离中心的距离", @"左右、上下分开"]; break;
        case SCSetDeadZoneSource:  titles = @[@"手柄的统一死区", @"没有死区", @"自定义"]; break;
        case SCSetDeadZoneShape:   titles = @[@"圆形", @"十字形", @"方形"]; break;
        case SCSetSlideHaptics:    titles = @[@"关", @"低", @"中", @"高"]; break;
        case SCSetFriction:        titles = @[@"不继续转", @"低", @"中", @"高", @"一直转"]; break;
        case SCSetDampening:       titles = @[@"关", @"扣左扳机时", @"扣右扳机时", @"扣任一扳机时"]; break;
        default: break;
    }
    return choice >= 0 && choice < (int)titles.count ? titles[(NSUInteger)choice] : @"?";
}

NSString *SCSettingChoiceDetail(SCSettingID setting, int choice) {
    NSArray<NSString *> *details = nil;
    switch (setting) {
        case SCSetDpadLayout:
            details = @[@"两个方向交界的地方会同时按下", @"同一时间只按一个方向", @"方向键一下一下地按，推得越远按得越久", @"更容易按出正的上下左右"];
            break;
        case SCSetTriggerStyle:
            details = @[@"过了触发点就按下，退回来就松开", @"往回松一点就松开，再扣一点又按下，适合连点",
                        @"一口气扣到底时，只触发“扣到底”，不触发“轻扣”；判断的时间最短", @"同上，判断的时间适中", @"同上，判断的时间最长",
                        @"每次只触发“轻扣”和“扣到底”中的一个"];
            break;
        case SCSetCurve:
            details = @[@"推多少就输出多少", @"中段就接近最大", @"小幅度时更细腻", @"靠近边缘才快起来", @"自己定指数"];
            break;
        case SCSetCurveStyle:
            details = @[@"方向不变，只改力度", @"两个方向各按各的曲线，更贴着直线走"];
            break;
        case SCSetDeadZoneSource:
            details = @[@"在“手柄”页里设置，两根摇杆共用", @"摇杆的原始位置，可能会有轻微漂移", @"只给这一个用"];
            break;
        case SCSetDeadZoneShape:
            details = @[@"按离中心的距离算", @"左右、上下各有死区，走直线更稳", @"左右、上下各有死区，斜推也能到最大"];
            break;
        case SCSetFriction:
            details = @[@"手指离开就停", @"转得最久", @"转一会儿", @"很快停下", @"直到再碰触控板"];
            break;
        default: break;
    }
    return choice >= 0 && choice < (int)details.count ? details[(NSUInteger)choice] : nil;
}

NSString *SCSettingValueText(SCSettingID setting, int value) {
    const SCSettingInfo *info = SCSettingInfoFor(setting);
    if (!info) return @"?";
    switch (info->type) {
        case SCSettingIsSwitch: return value ? @"开" : @"关";
        case SCSettingIsChoice: return SCSettingChoiceTitle(setting, value);
        case SCSettingIsNumber: {
            NSString *unit = strcmp(info->unit, "ms") == 0 ? @" 毫秒" : @(info->unit) ?: @"";
            return [NSString stringWithFormat:@"%d%@", value, unit];
        }
    }
    return @"?";
}

#pragma mark - Groups

@interface SCSettingGroup ()
@property (nonatomic, readwrite) NSString *title;
@property (nonatomic, readwrite) NSArray<NSNumber *> *settings;
@end

@implementation SCSettingGroup
@end

NSArray<SCSettingGroup *> *SCSettingGroups(SCSource source) {
    NSArray<NSArray *> *groups;
    if (isTrigger(source)) {
        groups = @[
            @[@"轻扣", @(SCSetTriggerStyle), @(SCSetTriggerThreshold), @(SCSetTriggerRepeat), @(SCSetTriggerRepeatInterval)],
            @[@"行程", @(SCSetTriggerOutput), @(SCSetRangeStart), @(SCSetRangeEnd), @(SCSetCurve), @(SCSetCurveExponent)],
        ];
    } else {
        groups = @[
            @[@"常规", @(SCSetDpadLayout), @(SCSetOverlap), @(SCSetPulseInterval), @(SCSetPulseShare), @(SCSetRequiresClick), @(SCSetButtonRequiresClick),
              @(SCSetDeadZone), @(SCSetButtonRadius), @(SCSetButtonDistance), @(SCSetFloating), @(SCSetFloatingRange), @(SCSetFloatingArea)],
            @[@"灵敏度", @(SCSetSensitivity), @(SCSetVerticalScale), @(SCSetScaleX), @(SCSetScaleY), @(SCSetInvertX), @(SCSetInvertY),
              @(SCSetCurve), @(SCSetCurveExponent), @(SCSetCurveStyle), @(SCSetPrecision)],
            @[@"甩动和边缘", @(SCSetFriction), @(SCSetVerticalFriction), @(SCSetEdgeSpin), @(SCSetEdgeRadius)],
            @[@"输出", @(SCSetOutputStick), @(SCSetOutputAxis), @(SCSetRotation), @(SCSetMinOutputX), @(SCSetMinOutputY), @(SCSetMoveThreshold),
              @(SCSetDampening), @(SCSetDampeningAmount)],
            @[@"死区", @(SCSetDeadZoneSource), @(SCSetInnerDeadZone), @(SCSetOuterDeadZone), @(SCSetDeadZoneShape), @(SCSetAntiDeadZone), @(SCSetAntiDeadZoneBuffer)],
            @[@"外圈", @(SCSetRingRadius), @(SCSetRingInvert)],
            @[@"震感", @(SCSetHaptics), @(SCSetSlideHaptics)],
        ];
    }
    NSMutableArray<SCSettingGroup *> *out = [NSMutableArray array];
    for (NSArray *entry in groups) {
        NSMutableArray<NSNumber *> *settings = [NSMutableArray array];
        for (NSUInteger i = 1; i < entry.count; i++) {
            if (SCSourceHasSetting(source, (SCSettingID)[entry[i] intValue])) [settings addObject:entry[i]];
        }
        if (!settings.count) continue;
        SCSettingGroup *group = [SCSettingGroup new];
        group.title = entry[0];
        group.settings = settings;
        [out addObject:group];
    }
    return out;
}
