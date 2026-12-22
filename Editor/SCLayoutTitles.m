// SCLayoutTitles — see SCLayoutTitles.h. The English names are Steam's where it has one.

#import "SCLayoutTitles.h"

#import "SCLanguage.h"

static BOOL isPad(SCSource s) { return s == SCSourceLeftPad || s == SCSourceRightPad; }
static BOOL isTrigger(SCSource s) { return s == SCSourceLeftTrigger || s == SCSourceRightTrigger; }

#pragma mark - Sources, behaviors, inputs

NSString *SCSourceTitle(SCSource source) {
    switch (source) {
        case SCSourceButtons:      return SCText(@"按键", @"Buttons");
        case SCSourceDpad:         return SCText(@"十字键", @"D-Pad");
        case SCSourceLeftTrigger:  return SCText(@"左扳机 LT", @"Left Trigger LT");
        case SCSourceRightTrigger: return SCText(@"右扳机 RT", @"Right Trigger RT");
        case SCSourceLeftStick:    return SCText(@"左摇杆", @"Left Stick");
        case SCSourceRightStick:   return SCText(@"右摇杆", @"Right Stick");
        case SCSourceLeftPad:      return SCText(@"左触控板", @"Left Trackpad");
        case SCSourceRightPad:     return SCText(@"右触控板", @"Right Trackpad");
        case SCSourceCount:        break;
    }
    return @"?";
}

NSString *SCBehaviorTitle(SCSource source, SCBehavior behavior) {
    switch (behavior) {
        case SCBehaviorNone:           return SCText(@"关闭", @"Off");
        case SCBehaviorButtons:        return SCText(@"按键", @"Buttons");
        case SCBehaviorDirectionalPad: return SCText(@"十字键", @"Directional Pad");
        case SCBehaviorButtonPad:      return SCText(@"四个按键", @"Button Pad");
        case SCBehaviorSingleButton:   return SCText(@"一个按键", @"Single Button");
        case SCBehaviorJoystick:       return isPad(source) ? SCText(@"摇杆（按手指位置）", @"Joystick (by Position)") : SCText(@"摇杆", @"Joystick");
        case SCBehaviorAsJoystick:     return SCText(@"滑动转视角（像鼠标）", @"As Joystick (Like a Mouse)");
        case SCBehaviorTrigger:        return SCText(@"扳机", @"Trigger");
        case SCBehaviorCount:          break;
    }
    return @"?";
}

NSString *SCBehaviorDetail(SCSource source, SCBehavior behavior) {
    BOOL pad = isPad(source), dpad = source == SCSourceDpad;
    switch (behavior) {
        case SCBehaviorNone:         return SCText(@"什么都不做", @"Does nothing");
        case SCBehaviorButtons:      return SCText(@"每个键各按各的", @"Each button on its own");
        case SCBehaviorDirectionalPad:
            return pad ? SCText(@"触控板分成上、下、左、右", @"The trackpad is divided into up, down, left and right")
                 : dpad ? SCText(@"上、下、左、右", @"Up, down, left, right")
                 : SCText(@"推摇杆等于按方向键", @"Pushing the stick presses the directions");
        case SCBehaviorButtonPad:
            return pad ? SCText(@"上下左右四个圆形按键，默认是 Y、A、X、B", @"Four round buttons, by default Y, A, X and B")
                       : SCText(@"上下左右变成 Y、A、X、B，也可以各自改", @"Up, down, left and right become Y, A, X and B, or what you choose");
        case SCBehaviorSingleButton: return SCText(@"整块触控板就是一个按键，只看按下和触摸", @"The whole trackpad is one button: only click and touch count");
        case SCBehaviorJoystick:
            return pad ? SCText(@"手指离中心多远，摇杆就推多远；也可以改成手指落下处为中心", @"The stick is pushed as far as the thumb is from the center. The center can also be where the thumb lands")
                 : dpad ? SCText(@"按方向键等于把摇杆推到底", @"Pressing a direction pushes the stick all the way")
                 : SCText(@"原样当摇杆用", @"The stick as it is");
        case SCBehaviorAsJoystick:   return SCText(@"手指滑动时推摇杆，停下就回中，甩一下会继续转", @"Sliding pushes the stick, stopping lets it go, and a flick keeps turning");
        case SCBehaviorTrigger:      return SCText(@"有行程的扳机，轻扣和扣到底还可以各按一个键", @"An analog trigger. A soft pull and a full pull can each press a button as well");
        case SCBehaviorCount:        break;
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
        case SCInputL4: return SCText(@"L4（左上）", @"L4 (Upper Left)");
        case SCInputR4: return SCText(@"R4（右上）", @"R4 (Upper Right)");
        case SCInputL5: return SCText(@"L5（左下）", @"L5 (Lower Left)");
        case SCInputR5: return SCText(@"R5（右下）", @"R5 (Lower Right)");
        case SCInputLGrip: return SCText(@"握住左握把", @"Left Grip");
        case SCInputRGrip: return SCText(@"握住右握把", @"Right Grip");
        case SCInputView: return @"View";
        case SCInputMenu: return @"Menu";
        case SCInputSteam: return @"Steam";
        case SCInputQAM: return SCText(@"“…”键", @"“…” Button");
        case SCInputLTSoft: case SCInputRTSoft: return SCText(@"轻扣", @"Soft Pull");
        case SCInputLTFull: case SCInputRTFull: return SCText(@"扣到底", @"Full Pull");
        case SCInputLStickClick: case SCInputRStickClick: case SCInputLPadClick: case SCInputRPadClick: return SCText(@"按下", @"Click");
        case SCInputLStickTouch: case SCInputRStickTouch: case SCInputLPadTouch: case SCInputRPadTouch: return SCText(@"触摸", @"Touch");
        case SCInputLStickRing: case SCInputRStickRing: case SCInputLPadRing: case SCInputRPadRing: return SCText(@"外圈", @"Outer Ring");
        case SCInputDpadUp: case SCInputLStickUp: case SCInputRStickUp: case SCInputLPadUp: case SCInputRPadUp: return SCText(@"上", @"Up");
        case SCInputDpadDown: case SCInputLStickDown: case SCInputRStickDown: case SCInputLPadDown: case SCInputRPadDown: return SCText(@"下", @"Down");
        case SCInputDpadLeft: case SCInputLStickLeft: case SCInputRStickLeft: case SCInputLPadLeft: case SCInputRPadLeft: return SCText(@"左", @"Left");
        case SCInputDpadRight: case SCInputLStickRight: case SCInputRStickRight: case SCInputLPadRight: case SCInputRPadRight: return SCText(@"右", @"Right");
        case SCInputCount: break;
    }
    return @"?";
}

NSString *SCInputDetail(SCInput input) {
    switch (input) {
        case SCInputLTSoft: case SCInputRTSoft: return SCText(@"扳机过了触发点", @"The trigger is past its soft pull point");
        case SCInputLTFull: case SCInputRTFull: return SCText(@"扳机按到最底", @"The trigger is pulled all the way");
        case SCInputLStickRing: case SCInputRStickRing: return SCText(@"推到靠近边缘，例如用来冲刺", @"The stick is near its edge, for sprinting for example");
        case SCInputLPadRing: case SCInputRPadRing: return SCText(@"手指在靠近边缘处", @"The thumb is near the edge");
        default: return nil;
    }
}

#pragma mark - Targets

NSString *SCTargetTitle(SCTarget target) {
    switch (target) {
        case SCTargetNone: return SCText(@"什么都不按", @"Nothing");
        case SCTargetDpadUp: return SCText(@"十字键 上", @"D-Pad Up");
        case SCTargetDpadDown: return SCText(@"十字键 下", @"D-Pad Down");
        case SCTargetDpadLeft: return SCText(@"十字键 左", @"D-Pad Left");
        case SCTargetDpadRight: return SCText(@"十字键 右", @"D-Pad Right");
        case SCTargetLStickUp: return SCText(@"左摇杆 上", @"Left Stick Up");
        case SCTargetLStickDown: return SCText(@"左摇杆 下", @"Left Stick Down");
        case SCTargetLStickLeft: return SCText(@"左摇杆 左", @"Left Stick Left");
        case SCTargetLStickRight: return SCText(@"左摇杆 右", @"Left Stick Right");
        case SCTargetRStickUp: return SCText(@"右摇杆 上", @"Right Stick Up");
        case SCTargetRStickDown: return SCText(@"右摇杆 下", @"Right Stick Down");
        case SCTargetRStickLeft: return SCText(@"右摇杆 左", @"Right Stick Left");
        case SCTargetRStickRight: return SCText(@"右摇杆 右", @"Right Stick Right");
        case SCTargetPaddleL4: return SCText(@"背键 L4", @"Back Button L4");
        case SCTargetPaddleR4: return SCText(@"背键 R4", @"Back Button R4");
        case SCTargetPaddleL5: return SCText(@"背键 L5", @"Back Button L5");
        case SCTargetPaddleR5: return SCText(@"背键 R5", @"Back Button R5");
        case SCTargetQAM: return SCText(@"“…”键", @"“…” Button");
        default: return SCTargetShortTitle(target);
    }
}

NSString *SCTargetShortTitle(SCTarget target) {
    switch (target) {
        case SCTargetNone: return SCText(@"无", @"None");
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
        // "Down" is wider than a key.
        case SCTargetDpadUp: case SCTargetLStickUp: case SCTargetRStickUp: return SCText(@"上", @"↑");
        case SCTargetDpadDown: case SCTargetLStickDown: case SCTargetRStickDown: return SCText(@"下", @"↓");
        case SCTargetDpadLeft: case SCTargetLStickLeft: case SCTargetRStickLeft: return SCText(@"左", @"←");
        case SCTargetDpadRight: case SCTargetLStickRight: case SCTargetRStickRight: return SCText(@"右", @"→");
        case SCTargetMenu: return @"Menu";
        case SCTargetView: return @"View";
        case SCTargetSteam: return @"Steam";
        case SCTargetPaddleL4: return @"L4";
        case SCTargetPaddleR4: return @"R4";
        case SCTargetPaddleL5: return @"L5";
        case SCTargetPaddleR5: return @"R5";
        case SCTargetQAM: return @"…";
        case SCTargetOverlay: return SCText(@"悬浮菜单", @"Floating Menu");
        case SCTargetCount: break;
    }
    return @"?";
}

#pragma mark - Commands

NSString *SCPressTitle(SCPressType type) {
    switch (type) {
        case SCPressRegular: return SCText(@"普通按下", @"Regular Press");
        case SCPressLong:    return SCText(@"长按", @"Long Press");
        case SCPressDouble:  return SCText(@"双击", @"Double Press");
        case SCPressStart:   return SCText(@"按下瞬间", @"Start Press");
        case SCPressRelease: return SCText(@"松开瞬间", @"Release Press");
        case SCPressTypeCount: break;
    }
    return @"?";
}

NSString *SCPressDetail(SCPressType type) {
    switch (type) {
        case SCPressRegular: return SCText(@"按住多久就按多久", @"On for as long as you hold it");
        case SCPressLong:    return SCText(@"按住超过设定的时间才触发，松开时结束", @"Starts once you have held it for the set time, ends when you let go");
        case SCPressDouble:  return SCText(@"短时间内按第二下时触发，松开时结束", @"Starts when you press a second time shortly after the first, ends when you let go");
        case SCPressStart:   return SCText(@"按下的那一刻点一下", @"A tap at the moment you press");
        case SCPressRelease: return SCText(@"松开的那一刻点一下", @"A tap at the moment you let go");
        case SCPressTypeCount: break;
    }
    return @"";
}

NSString *SCHapticLevelTitle(SCHapticLevel level) {
    switch (level) {
        case SCHapticOff:    return SCText(@"关", @"Off");
        case SCHapticLow:    return SCText(@"低", @"Low");
        case SCHapticMedium: return SCText(@"中", @"Medium");
        case SCHapticHigh:   return SCText(@"高", @"High");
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
        [notes addObject:timed ? [NSString stringWithFormat:SCText(@"%@ %d 毫秒", @"%@ %d ms"), SCPressTitle((SCPressType)command->type), command->pressTime]
                               : SCPressTitle((SCPressType)command->type)];
    }
    if (command->name[0] && command->targetCount) {
        SCCommand plain = *command;
        plain.name[0] = 0;
        [notes addObject:SCCommandTitle(&plain)];
    }
    if (command->repeat) [notes addObject:SCText(@"连发", @"Turbo")];
    if (command->toggle) [notes addObject:SCText(@"按一下保持", @"Toggle")];
    if (command->cycle) [notes addObject:SCText(@"轮流", @"Cycle")];
    if (command->invert) [notes addObject:SCText(@"没按时触发", @"Inverted")];
    if (command->startDelay) [notes addObject:[NSString stringWithFormat:SCText(@"延迟 %d 毫秒", @"Delay %d ms"), command->startDelay]];
    if (command->endDelay) [notes addObject:[NSString stringWithFormat:SCText(@"多按 %d 毫秒", @"Held %d ms Longer"), command->endDelay]];
    if (command->haptics != SCCommandMake(input, (SCPressType)command->type).haptics) {
        [notes addObject:[NSString stringWithFormat:SCText(@"震感%@", @"Haptics %@"), SCHapticLevelTitle((SCHapticLevel)command->haptics)]];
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
        case SCSetRequiresClick: case SCSetButtonRequiresClick: return SCText(@"需要按下", @"Requires Click");
        case SCSetHaptics: return SCText(@"指令的震感", @"Command Haptics");
        case SCSetDpadLayout: return SCText(@"方向布局", @"D-Pad Layout");
        case SCSetOverlap: return SCText(@"斜向范围", @"Overlap Region");
        case SCSetDeadZone: return SCText(@"死区", @"Dead Zone");
        case SCSetPulseInterval: return SCText(@"脉冲间隔", @"Pulse Interval");
        case SCSetPulseShare: return SCText(@"最短按住比例", @"Shortest Pulse");
        case SCSetButtonRadius: return SCText(@"按键大小", @"Button Size");
        case SCSetButtonDistance: return SCText(@"按键离中心的距离", @"Button Distance from the Center");
        case SCSetRingRadius: return SCText(@"外圈半径", @"Outer Ring Radius");
        case SCSetRingInvert: return SCText(@"改成内圈", @"Inner Ring Instead");
        case SCSetTriggerStyle: return SCText(@"轻扣方式", @"Soft Pull Style");
        case SCSetTriggerThreshold: return SCText(@"轻扣触发点", @"Soft Pull Point");
        case SCSetTriggerRepeat: return SCText(@"连发", @"Turbo");
        case SCSetTriggerRepeatInterval: return SCText(@"连发间隔", @"Turbo Interval");
        case SCSetTriggerOutput: return SCText(@"行程交给", @"Analog Output");
        case SCSetRangeStart: return SCText(@"行程起点", @"Range Start");
        case SCSetRangeEnd: return SCText(@"行程终点", @"Range End");
        case SCSetOutputStick: return SCText(@"输出到", @"Output Stick");
        case SCSetOutputAxis: return SCText(@"输出方向", @"Output Axis");
        case SCSetCurve: return SCText(@"响应曲线", @"Response Curve");
        case SCSetCurveExponent: return SCText(@"曲线指数", @"Curve Exponent");
        case SCSetCurveStyle: return SCText(@"曲线的计算", @"Curve Applies To");
        case SCSetScaleX: return SCText(@"左右灵敏度", @"Horizontal Scale");
        case SCSetScaleY: return SCText(@"上下灵敏度", @"Vertical Scale");
        case SCSetInvertX: return SCText(@"左右反转", @"Invert Horizontal Axis");
        case SCSetInvertY: return SCText(@"上下反转", @"Invert Vertical Axis");
        case SCSetRotation: return SCText(@"旋转", @"Rotation");
        case SCSetDeadZoneSource: return SCText(@"死区", @"Dead Zone");
        case SCSetInnerDeadZone: return SCText(@"内死区", @"Inner Dead Zone");
        case SCSetOuterDeadZone: return SCText(@"外死区", @"Outer Dead Zone");
        case SCSetDeadZoneShape: return SCText(@"死区形状", @"Dead Zone Shape");
        case SCSetAntiDeadZone: return SCText(@"抵消游戏的死区", @"Anti-Dead Zone");
        case SCSetAntiDeadZoneBuffer: return SCText(@"抵消的缓冲", @"Anti-Dead Zone Buffer");
        case SCSetFloating: return SCText(@"手指落下处为中心", @"Center Where the Thumb Lands");
        case SCSetFloatingArea: return SCText(@"可以落下的范围", @"Landing Area");
        case SCSetFloatingRange: return SCText(@"推到底的距离", @"Distance to Full Tilt");
        case SCSetSlideHaptics: return SCText(@"滑动震感", @"Slide Haptics");
        case SCSetSensitivity: return SCText(@"灵敏度", @"Sensitivity");
        case SCSetVerticalScale: return SCText(@"上下灵敏度比例", @"Vertical Sensitivity");
        case SCSetPrecision: return SCText(@"慢速精细度", @"Fine Control When Slow");
        case SCSetMoveThreshold: return SCText(@"起动距离", @"Movement Threshold");
        case SCSetMinOutputX: return SCText(@"左右最小输出", @"Minimum Horizontal Output");
        case SCSetMinOutputY: return SCText(@"上下最小输出", @"Minimum Vertical Output");
        case SCSetFriction: return SCText(@"甩动后的摩擦", @"Friction After a Flick");
        case SCSetVerticalFriction: return SCText(@"上下摩擦比例", @"Vertical Friction");
        case SCSetEdgeSpin: return SCText(@"边缘持续转动", @"Edge Spin");
        case SCSetEdgeRadius: return SCText(@"边缘的位置", @"Edge Spin Radius");
        case SCSetDampening: return SCText(@"扣扳机时减速", @"Trigger Dampening");
        case SCSetDampeningAmount: return SCText(@"减速程度", @"Dampening Amount");
        case SCSettingCount: break;
    }
    return @"?";
}

NSString *SCSettingDetail(SCSource source, SCSettingID setting) {
    BOOL pad = isPad(source), trigger = isTrigger(source);
    switch (setting) {
        case SCSetRequiresClick: case SCSetButtonRequiresClick:
            return SCText(@"打开后，要按下触控板才算；关闭时，手指碰到就算", @"On: the trackpad has to be clicked. Off: a touch is enough");
        case SCSetHaptics: return SCText(@"可以统一决定，也可以由每个指令自己定", @"One choice for all, or as each command says");
        case SCSetOverlap: return SCText(@"越大，越容易同时按下两个方向", @"The larger, the easier it is to press two directions at once");
        case SCSetDeadZone: return SCText(@"离中心这么近时，什么方向都不按", @"This close to the center no direction is pressed");
        case SCSetPulseInterval: return SCText(@"方向键多久按一次", @"How often a direction is pressed");
        case SCSetPulseShare: return SCText(@"刚推出死区时，每次按住多久；推得越远按得越久", @"How much of the interval it is held just outside the dead zone. Further out it is held longer");
        case SCSetRingRadius: return SCText(@"超过这个距离时触发“外圈”", @"Beyond this distance the “Outer Ring” is on");
        case SCSetRingInvert: return SCText(@"反过来，在这个距离以内时触发", @"The other way round: on while within this distance");
        case SCSetTriggerThreshold: return SCText(@"扣到多深算“轻扣”", @"How far the trigger is pulled for a “Soft Pull”");
        case SCSetTriggerRepeat: return SCText(@"按住扳机时，“轻扣”和“扣到底”的指令反复按下", @"The commands of “Soft Pull” and “Full Pull” are pressed again and again while the trigger is held");
        case SCSetTriggerOutput: return SCText(@"扳机的行程由游戏的哪个扳机收到", @"Which of the game's triggers follows this one");
        case SCSetRangeStart: return SCText(@"扣到这里之前没有输出，也就是扳机的死区", @"No output up to here: the trigger's dead zone");
        case SCSetRangeEnd: return SCText(@"扣到这里就算 100%", @"From here on it counts as 100%");
        case SCSetCurveExponent: return SCText(@"100% 是线性；越大起步越柔和，越小越灵敏", @"100% is linear. Above it starts more gently, below more quickly");
        case SCSetScaleX: return SCText(@"推到底时左右能到多少", @"How far left and right go at full tilt");
        case SCSetScaleY: return SCText(@"推到底时上下能到多少", @"How far up and down go at full tilt");
        case SCSetRotation: return SCText(@"把所有方向顺时针转过这个角度", @"Turns every direction clockwise by this angle");
        case SCSetInnerDeadZone: return SCText(@"离中心这么近时没有输出", @"No output this close to the center");
        case SCSetOuterDeadZone: return SCText(@"推到这里就算推到底", @"From here on it counts as full tilt");
        case SCSetAntiDeadZone: return SCText(@"一动就至少输出这么多，用来越过游戏自带的死区", @"The least output of any movement, to get past the game's own dead zone");
        case SCSetAntiDeadZoneBuffer: return SCText(@"在这个范围内逐渐加上去，避免一动就跳", @"It is added gradually within this range, so that small movements do not jump");
        case SCSetFloating: return SCText(@"打开后，手指碰到哪里，哪里就是摇杆的中心", @"On: wherever the thumb lands is the center of the stick");
        case SCSetFloatingArea: return SCText(@"落在这个范围以外时，仍以触控板中心为准", @"If it lands outside this area, the center is the trackpad's");
        case SCSetFloatingRange: return SCText(@"手指滑这么远，摇杆就推到底；越小越灵敏", @"How far the thumb slides to push the stick all the way. Less is more sensitive");
        case SCSetSlideHaptics:
            return pad ? SCText(@"手指滑动时的轻微颗粒感", @"Light ticks while the thumb slides") : SCText(@"推动摇杆时的轻微颗粒感", @"Light ticks while the stick moves");
        case SCSetSensitivity: return SCText(@"手指滑得一样快时，视角转得多快", @"How fast the view turns at the same speed of the thumb");
        case SCSetVerticalScale: return SCText(@"上下方向是左右方向的多少", @"Up and down compared with left and right");
        case SCSetPrecision: return SCText(@"越高，慢慢滑动时起步越柔和", @"The higher, the gentler a slow slide starts");
        case SCSetMoveThreshold: return SCText(@"手指落下后滑过这么远才开始转，避免一碰就动", @"How far the thumb slides before the view turns, so that a mere touch does nothing");
        case SCSetMinOutputX: case SCSetMinOutputY:
            return SCText(@"最慢的滑动也至少推这么多，用来越过游戏的死区；太大时会一顿一顿", @"What even the slowest slide gives, to get past the game's dead zone. Too much makes it jerky");
        case SCSetFriction: return SCText(@"手指甩开后，视角继续转多久", @"How long the view keeps turning after a flick");
        case SCSetVerticalFriction: return SCText(@"越大，上下方向停得越快", @"The higher, the sooner up and down stop");
        case SCSetEdgeSpin: return SCText(@"手指停在边缘时，按这个力度一直转；0 为关闭", @"Keeps turning this hard while the thumb rests at the edge. 0 is off");
        case SCSetDampening: return SCText(@"扣扳机时手指难免带动触控板，让它动得少一些", @"Pulling a trigger moves the thumb on the trackpad too. This makes that count for less");
        case SCSetCurve: return trigger ? SCText(@"扳机扣到一半时输出多少", @"How much comes out of a half-pulled trigger") : nil;
        default: return nil;
    }
}

NSString *SCSettingChoiceTitle(SCSettingID setting, int choice) {
    NSArray<NSString *> *titles = @[];
    switch (setting) {
        case SCSetHaptics:
            titles = SCText((@[@"按各个指令的设置", @"关", @"低", @"中", @"高"]), (@[@"As Each Command Says", @"Off", @"Low", @"Medium", @"High"]));
            break;
        case SCSetDpadLayout:
            titles = SCText((@[@"8 方向", @"4 方向", @"模拟摇杆", @"8 方向，斜向收窄"]), (@[@"8 Way", @"4 Way", @"Analog Emulation", @"Cross Gate"]));
            break;
        case SCSetTriggerStyle:
            titles = SCText((@[@"普通", @"灵敏扳机", @"腰射（快）", @"腰射（中）", @"腰射（慢）", @"腰射（二选一）"]),
                            (@[@"Simple Threshold", @"Hair Trigger", @"Hip Fire Aggressive", @"Hip Fire Normal", @"Hip Fire Relaxed", @"Hip Fire Exclusive"]));
            break;
        case SCSetTriggerOutput: titles = SCText((@[@"不输出", @"左扳机 LT", @"右扳机 RT"]), (@[@"Off", @"Left Trigger LT", @"Right Trigger RT"])); break;
        case SCSetOutputStick:   titles = SCText((@[@"左摇杆", @"右摇杆"]), (@[@"Left Stick", @"Right Stick"])); break;
        case SCSetOutputAxis:    titles = SCText((@[@"上下和左右", @"只有左右", @"只有上下"]), (@[@"Both", @"Horizontal Only", @"Vertical Only"])); break;
        case SCSetCurve:         titles = SCText((@[@"线性", @"灵敏", @"柔和", @"很柔和", @"自定义"]), (@[@"Linear", @"Aggressive", @"Relaxed", @"Wide", @"Custom"])); break;
        case SCSetCurveStyle:    titles = SCText((@[@"按离中心的距离", @"左右、上下分开"]), (@[@"Distance from the Center", @"Each Axis on Its Own"])); break;
        case SCSetDeadZoneSource: titles = SCText((@[@"手柄的统一死区", @"没有死区", @"自定义"]), (@[@"The Controller's", @"None", @"Custom"])); break;
        case SCSetDeadZoneShape: titles = SCText((@[@"圆形", @"十字形", @"方形"]), (@[@"Circle", @"Cross", @"Square"])); break;
        case SCSetSlideHaptics:  titles = SCText((@[@"关", @"低", @"中", @"高"]), (@[@"Off", @"Low", @"Medium", @"High"])); break;
        case SCSetFriction:      titles = SCText((@[@"不继续转", @"低", @"中", @"高", @"一直转"]), (@[@"Stops at Once", @"Low", @"Medium", @"High", @"Never Stops"])); break;
        case SCSetDampening:
            titles = SCText((@[@"关", @"扣左扳机时", @"扣右扳机时", @"扣任一扳机时"]), (@[@"Off", @"Left Trigger Pulled", @"Right Trigger Pulled", @"Either Trigger Pulled"]));
            break;
        default: break;
    }
    return choice >= 0 && choice < (int)titles.count ? titles[(NSUInteger)choice] : @"?";
}

NSString *SCSettingChoiceDetail(SCSettingID setting, int choice) {
    NSArray<NSString *> *details = nil;
    switch (setting) {
        case SCSetDpadLayout:
            details = SCText((@[@"两个方向交界的地方会同时按下", @"同一时间只按一个方向", @"方向键一下一下地按，推得越远按得越久", @"更容易按出正的上下左右"]),
                             (@[@"Between two directions both are pressed", @"Only one direction at a time", @"Directions are pressed in pulses, longer the further out",
                                @"8 way, but straight up, down, left and right are easier to hit"]));
            break;
        case SCSetTriggerStyle:
            details = SCText((@[@"过了触发点就按下，退回来就松开", @"往回松一点就松开，再扣一点又按下，适合连点",
                                @"一口气扣到底时，只触发“扣到底”，不触发“轻扣”；判断的时间最短", @"同上，判断的时间适中", @"同上，判断的时间最长",
                                @"每次只触发“轻扣”和“扣到底”中的一个"]),
                             (@[@"On past the soft pull point, off when it comes back", @"Off when let go a little, on again when pulled a little: for quick shots",
                                @"A full pull in one go is only a “Full Pull”, no “Soft Pull”. The least time to decide", @"The same with a medium time to decide",
                                @"The same with the most time to decide", @"Only one of “Soft Pull” and “Full Pull” each time"]));
            break;
        case SCSetCurve:
            details = SCText((@[@"推多少就输出多少", @"中段就接近最大", @"小幅度时更细腻", @"靠近边缘才快起来", @"自己定指数"]),
                             (@[@"As much comes out as goes in", @"Close to the most in the middle already", @"Finer for small movements", @"Fast only near the edge", @"Your own exponent"]));
            break;
        case SCSetCurveStyle:
            details = SCText((@[@"方向不变，只改力度", @"两个方向各按各的曲线，更贴着直线走"]),
                             (@[@"Keeps the direction and changes only the strength", @"A curve for each direction, which keeps closer to straight lines"]));
            break;
        case SCSetDeadZoneSource:
            details = SCText((@[@"在“手柄”页里设置，两根摇杆共用", @"摇杆的原始位置，可能会有轻微漂移", @"只给这一个用"]),
                             (@[@"Set on the “Controller” page, for both sticks", @"The raw position, which may drift a little", @"For this one only"]));
            break;
        case SCSetDeadZoneShape:
            details = SCText((@[@"按离中心的距离算", @"左右、上下各有死区，走直线更稳", @"左右、上下各有死区，斜推也能到最大"]),
                             (@[@"By the distance from the center", @"One for each axis, which keeps straight lines straight", @"One for each axis, and diagonals reach the most"]));
            break;
        case SCSetFriction:
            details = SCText((@[@"手指离开就停", @"转得最久", @"转一会儿", @"很快停下", @"直到再碰触控板"]),
                             (@[@"When the thumb leaves", @"Turns the longest", @"Turns for a while", @"Stops soon", @"Until the trackpad is touched again"]));
            break;
        default: break;
    }
    return choice >= 0 && choice < (int)details.count ? details[(NSUInteger)choice] : nil;
}

NSString *SCSettingValueText(SCSettingID setting, int value) {
    const SCSettingInfo *info = SCSettingInfoFor(setting);
    if (!info) return @"?";
    switch (info->type) {
        case SCSettingIsSwitch: return value ? SCText(@"开", @"On") : SCText(@"关", @"Off");
        case SCSettingIsChoice: return SCSettingChoiceTitle(setting, value);
        case SCSettingIsNumber: {
            NSString *unit = strcmp(info->unit, "ms") == 0 ? SCText(@" 毫秒", @" ms") : @(info->unit) ?: @"";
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
            @[SCText(@"轻扣", @"Soft Pull"), @(SCSetTriggerStyle), @(SCSetTriggerThreshold), @(SCSetTriggerRepeat), @(SCSetTriggerRepeatInterval)],
            @[SCText(@"行程", @"Range"), @(SCSetTriggerOutput), @(SCSetRangeStart), @(SCSetRangeEnd), @(SCSetCurve), @(SCSetCurveExponent)],
        ];
    } else {
        groups = @[
            @[SCText(@"常规", @"General"), @(SCSetDpadLayout), @(SCSetOverlap), @(SCSetPulseInterval), @(SCSetPulseShare), @(SCSetRequiresClick), @(SCSetButtonRequiresClick),
              @(SCSetDeadZone), @(SCSetButtonRadius), @(SCSetButtonDistance), @(SCSetFloating), @(SCSetFloatingRange), @(SCSetFloatingArea)],
            @[SCText(@"灵敏度", @"Sensitivity"), @(SCSetSensitivity), @(SCSetVerticalScale), @(SCSetScaleX), @(SCSetScaleY), @(SCSetInvertX), @(SCSetInvertY),
              @(SCSetCurve), @(SCSetCurveExponent), @(SCSetCurveStyle), @(SCSetPrecision)],
            @[SCText(@"甩动和边缘", @"Flicks and the Edge"), @(SCSetFriction), @(SCSetVerticalFriction), @(SCSetEdgeSpin), @(SCSetEdgeRadius)],
            @[SCText(@"输出", @"Output"), @(SCSetOutputStick), @(SCSetOutputAxis), @(SCSetRotation), @(SCSetMinOutputX), @(SCSetMinOutputY), @(SCSetMoveThreshold),
              @(SCSetDampening), @(SCSetDampeningAmount)],
            @[SCText(@"死区", @"Dead Zone"), @(SCSetDeadZoneSource), @(SCSetInnerDeadZone), @(SCSetOuterDeadZone), @(SCSetDeadZoneShape), @(SCSetAntiDeadZone), @(SCSetAntiDeadZoneBuffer)],
            @[SCText(@"外圈", @"Outer Ring"), @(SCSetRingRadius), @(SCSetRingInvert)],
            @[SCText(@"震感", @"Haptics"), @(SCSetHaptics), @(SCSetSlideHaptics)],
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
