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
        case SCSourceGyro:         return SCText(@"陀螺仪", @"Gyro");
        case SCSourceCount:        break;
    }
    return @"?";
}

NSString *SCBehaviorTitle(SCSource source, SCBehavior behavior) {
    BOOL gyro = source == SCSourceGyro;
    switch (behavior) {
        // Off, the gyro still is what it is: the motion of the controller.
        case SCBehaviorNone:           return gyro ? SCText(@"只作为体感", @"Motion Only") : SCText(@"关闭", @"Off");
        case SCBehaviorButtons:        return SCText(@"按键", @"Buttons");
        case SCBehaviorDirectionalPad: return SCText(@"十字键", @"Directional Pad");
        case SCBehaviorButtonPad:      return SCText(@"四个按键", @"Button Pad");
        case SCBehaviorSingleButton:   return SCText(@"一个按键", @"Single Button");
        case SCBehaviorJoystick:       return isPad(source) ? SCText(@"摇杆（按手指位置）", @"Joystick (by Position)") : SCText(@"摇杆", @"Joystick");
        case SCBehaviorAsJoystick:     return SCText(@"滑动转视角（像鼠标）", @"As Joystick (Like a Mouse)");
        case SCBehaviorTrigger:        return SCText(@"扳机", @"Trigger");
        case SCBehaviorSwipe:          return gyro ? SCText(@"快速甩动", @"Directional Swipe") : SCText(@"四向滑动", @"Directional Swipe");
        case SCBehaviorWheel:          return SCText(@"滚轮（画圈）", @"Scroll Wheel");
        case SCBehaviorFlickStick:     return SCText(@"甩动转身（Flick Stick）", @"Flick Stick");
        case SCBehaviorGyroCamera:     return SCText(@"转动手柄推摇杆", @"Gyro to Joystick Camera");
        case SCBehaviorGyroTilt:       return SCText(@"倾斜当摇杆", @"Gyro to Joystick Deflection");
        case SCBehaviorCount:          break;
    }
    return @"?";
}

NSString *SCBehaviorDetail(SCSource source, SCBehavior behavior) {
    BOOL pad = isPad(source), dpad = source == SCSourceDpad, gyro = source == SCSourceGyro;
    switch (behavior) {
        case SCBehaviorNone:
            return gyro ? SCText(@"游戏直接收到手柄的体感，适合自带陀螺仪瞄准的游戏", @"Games get the controller's motion itself. Right for games that have gyro aiming")
                        : SCText(@"什么都不做", @"Does nothing");
        case SCBehaviorButtons:      return SCText(@"每个键各按各的", @"Each button on its own");
        case SCBehaviorDirectionalPad:
            return gyro ? SCText(@"往哪边倾斜，就按哪个方向", @"Tilting the controller presses that direction")
                 : pad ? SCText(@"触控板分成上、下、左、右", @"The trackpad is divided into up, down, left and right")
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
        case SCBehaviorSwipe:
            return gyro ? SCText(@"手柄往一边猛地一转，就点一下按键", @"A quick turn of the controller to one side taps a button")
                        : SCText(@"手指往一边滑，就点一下按键，默认是十字键", @"Sliding to one side taps a button, by default the d-pad's");
        case SCBehaviorWheel:
            return pad ? SCText(@"手指画圈，每转过一格点一下按键，默认是十字键的上和下", @"Circling with the thumb taps a button at every notch, by default up and down on the d-pad")
                       : SCText(@"摇杆画圈，每转过一格点一下按键，默认是十字键的上和下", @"Circling with the stick taps a button at every notch, by default up and down on the d-pad");
        case SCBehaviorFlickStick:
            return SCText(@"往哪边推，视角就转向哪边；再沿着边缘转圈，视角跟着转。每个游戏都要校准一次",
                          @"The view turns to where you push, and along with you when you circle on the edge. It has to be calibrated for each game");
        case SCBehaviorGyroCamera:
            return SCText(@"手柄转得多快，转视角的摇杆就推多少；给没有陀螺仪瞄准的游戏用", @"Turning the controller pushes the stick that turns the view, for games without gyro aiming");
        case SCBehaviorGyroTilt:
            return SCText(@"手柄倾斜多少，摇杆就推多少，像方向盘", @"The stick is pushed as far as the controller is tilted, like a steering wheel");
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
        case SCInputDpadUp: case SCInputLStickUp: case SCInputRStickUp: case SCInputLPadUp: case SCInputRPadUp: case SCInputGyroUp: return SCText(@"上", @"Up");
        case SCInputDpadDown: case SCInputLStickDown: case SCInputRStickDown: case SCInputLPadDown: case SCInputRPadDown: case SCInputGyroDown: return SCText(@"下", @"Down");
        case SCInputDpadLeft: case SCInputLStickLeft: case SCInputRStickLeft: case SCInputLPadLeft: case SCInputRPadLeft: case SCInputGyroLeft: return SCText(@"左", @"Left");
        case SCInputDpadRight: case SCInputLStickRight: case SCInputRStickRight: case SCInputLPadRight: case SCInputRPadRight: case SCInputGyroRight: return SCText(@"右", @"Right");
        case SCInputLStickClockwise: case SCInputRStickClockwise: case SCInputLPadClockwise: case SCInputRPadClockwise: return SCText(@"顺时针", @"Clockwise");
        case SCInputLStickCounter: case SCInputRStickCounter: case SCInputLPadCounter: case SCInputRPadCounter: return SCText(@"逆时针", @"Counterclockwise");
        case SCInputAlways: return SCText(@"始终执行", @"Always On");
        case SCInputCount: break;
    }
    return @"?";
}

NSString *SCControlTitle(SCInput input) {
    switch (input) {
        case SCInputL4: return @"L4";
        case SCInputR4: return @"R4";
        case SCInputL5: return @"L5";
        case SCInputR5: return @"R5";
        case SCInputLTSoft: return SCText(@"轻扣 LT", @"LT Soft Pull");
        case SCInputRTSoft: return SCText(@"轻扣 RT", @"RT Soft Pull");
        case SCInputLTFull: return SCText(@"LT 扣到底", @"LT Full Pull");
        case SCInputRTFull: return SCText(@"RT 扣到底", @"RT Full Pull");
        case SCInputLStickClick: case SCInputRStickClick: case SCInputLPadClick: case SCInputRPadClick:
        case SCInputLStickTouch: case SCInputRStickTouch: case SCInputLPadTouch: case SCInputRPadTouch: {
            NSString *source = SCSourceTitle(SCInputSource(input)), *way = SCInputTitle(input);
            return SCText([way stringByAppendingString:source], ([NSString stringWithFormat:@"%@ %@", source, way]));
        }
        default: {
            SCSource source = SCInputSource(input);
            return source == SCSourceButtons ? SCInputTitle(input) : [NSString stringWithFormat:@"%@ %@", SCSourceTitle(source), SCInputTitle(input)];
        }
    }
}

NSString *SCInputDetail(SCInput input, const SCLayout *layout) {
    SCSource source = SCInputSource(input);
    BOOL swipe = layout->behavior[source] == SCBehaviorSwipe;
    int motion = isPad(source) ? layout->values[source][SCSetWheelMotion] : SCWheelCircular;
    switch (input) {
        case SCInputLTSoft: case SCInputRTSoft: return SCText(@"扳机过了触发点", @"The trigger is past its soft pull point");
        case SCInputLTFull: case SCInputRTFull: return SCText(@"扳机按到最底", @"The trigger is pulled all the way");
        case SCInputLStickRing: case SCInputRStickRing: return SCText(@"推到靠近边缘，例如用来冲刺", @"The stick is near its edge, for sprinting for example");
        case SCInputLPadRing: case SCInputRPadRing: return SCText(@"手指在靠近边缘处", @"The thumb is near the edge");
        case SCInputLPadClockwise: case SCInputRPadClockwise:
            return motion == SCWheelHorizontal ? SCText(@"手指向右滑", @"Sliding to the right") : motion == SCWheelVertical ? SCText(@"手指向下滑", @"Sliding down") : nil;
        case SCInputLPadCounter: case SCInputRPadCounter:
            return motion == SCWheelHorizontal ? SCText(@"手指向左滑", @"Sliding to the left") : motion == SCWheelVertical ? SCText(@"手指向上滑", @"Sliding up") : nil;
        // The view goes up when the far edge does. A stick goes up when it is pushed away.
        case SCInputGyroUp: return swipe ? SCText(@"手柄前端猛地向上抬", @"The far edge jerked up") : SCText(@"手柄前端向下倾", @"Tilted away from you");
        case SCInputGyroDown: return swipe ? SCText(@"手柄前端猛地向下压", @"The far edge jerked down") : SCText(@"手柄前端向上抬", @"Tilted towards you");
        case SCInputGyroLeft: return swipe ? SCText(@"猛地向左转", @"Jerked to the left") : SCText(@"向左倾斜", @"Tilted to the left");
        case SCInputGyroRight: return swipe ? SCText(@"猛地向右转", @"Jerked to the right") : SCText(@"向右倾斜", @"Tilted to the right");
        case SCInputAlways: return SCText(@"不用按任何键，一直按着", @"Held all the time, without any button");
        default: return nil;
    }
}

#pragma mark - Action sets and layers

// NULL without a name.
static NSString *nameOf(const char *name) { return name && name[0] ? @(name) ?: @"?" : nil; }

static NSString *setName(const SCProfile *profile, int set) { return profile && set < profile->setCount ? nameOf(profile->sets[set]->name) : nil; }

static NSString *layerName(const SCProfile *profile, int set, int layer) {
    return profile && set < profile->setCount && layer < profile->sets[set]->layerCount ? nameOf(profile->sets[set]->layers[layer]->name) : nil;
}

NSString *SCSetTitle(const SCProfile *profile, int set) {
    return setName(profile, set) ?: profile && set == 0 ? SCText(@"默认", @"Default") : [NSString stringWithFormat:SCText(@"动作集 %d", @"Action Set %d"), set + 1];
}

NSString *SCLayerTitle(const SCProfile *profile, int set, int layer) {
    return layerName(profile, set, layer) ?: [NSString stringWithFormat:SCText(@"动作层 %d", @"Layer %d"), layer + 1];
}

#pragma mark - Targets

// `kind` is what it is, "动作层", and `title` what it is called: "动作层“瞄准”", but "动作层 1".
static NSString *quoted(NSString *kind, NSString *title) {
    return [title hasPrefix:kind] ? title : [NSString stringWithFormat:SCText(@"%@“%@”", @"%@ “%@”"), kind, title];
}

static NSString *switchTitle(SCTarget target, const SCProfile *profile, int set) {
    NSString *layerKind = SCText(@"动作层", @"Layer");
    if (target < SCTargetAddLayer) {
        return [SCText(@"换到", @"Change to ") stringByAppendingString:quoted(SCText(@"动作集", @"Action Set"), SCSetTitle(profile, target - SCTargetSet))];
    }
    if (target < SCTargetRemoveLayer) return [SCText(@"打开", @"Add ") stringByAppendingString:quoted(layerKind, SCLayerTitle(profile, set, target - SCTargetAddLayer))];
    if (target < SCTargetHoldLayer) return [SCText(@"关闭", @"Remove ") stringByAppendingString:quoted(layerKind, SCLayerTitle(profile, set, target - SCTargetRemoveLayer))];
    return [SCText(@"按住时用", @"Hold ") stringByAppendingString:quoted(layerKind, SCLayerTitle(profile, set, target - SCTargetHoldLayer))];
}

NSString *SCTargetTitle(SCTarget target, const SCProfile *profile, int set) {
    if (target >= SCTargetSet && target < SCTargetCount) return switchTitle(target, profile, set);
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
        default: break;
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
        case SCPressChord:   return SCText(@"组合键", @"Button Chord");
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
        case SCPressChord:   return SCText(@"先按住另一个键，再按这个键时触发，松开时结束", @"Starts when you press while another button is held, ends when you let go");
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

NSString *SCCommandTitle(const SCCommand *command, const SCProfile *profile, int set) {
    if (command->name[0]) return nameOf(command->name);
    if (command->targetCount == 0) return SCTargetTitle(SCTargetNone, NULL, 0);
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (int i = 0; i < command->targetCount; i++) [titles addObject:SCTargetTitle((SCTarget)command->targets[i], profile, set)];
    return [titles componentsJoinedByString:command->cycle ? @" → " : @" + "];
}

NSString *SCCommandNotes(SCInput input, const SCCommand *command, const SCProfile *profile, int set) {
    NSMutableArray<NSString *> *notes = [NSMutableArray array];
    if (command->type == SCPressChord) {
        [notes addObject:[NSString stringWithFormat:SCText(@"按住 %@ 时", @"With %@ Held"), SCControlTitle((SCInput)command->partner)]];
    } else if (command->type != SCPressRegular) {
        BOOL timed = command->type == SCPressLong || command->type == SCPressDouble;
        [notes addObject:timed ? [NSString stringWithFormat:SCText(@"%@ %d 毫秒", @"%@ %d ms"), SCPressTitle((SCPressType)command->type), command->pressTime]
                               : SCPressTitle((SCPressType)command->type)];
    }
    if (command->name[0] && command->targetCount) {
        SCCommand plain = *command;
        plain.name[0] = 0;
        [notes addObject:SCCommandTitle(&plain, profile, set)];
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

#pragma mark - A layout from Steam

NSString *SCSteamNotePlace(const SCSteamNote *note) {
    if (note->input < SCInputCount) return SCControlTitle(note->input);
    return note->source < SCSourceCount ? SCSourceTitle(note->source) : nil;
}

// More of something than there can be.
static NSString *tooManyTitle(const char *what) {
    if (!strcmp(what, "set")) return [NSString stringWithFormat:SCText(@"动作集太多，最多 %d 个", @"Too Many Action Sets, at Most %d"), SC_MAX_SETS];
    if (!strcmp(what, "layer")) return [NSString stringWithFormat:SCText(@"动作层太多，一个动作集最多 %d 个", @"Too Many Layers, at Most %d in a Set"), SC_MAX_LAYERS];
    if (!strcmp(what, "button")) return [NSString stringWithFormat:SCText(@"一次按的键太多，最多 %d 个", @"Too many buttons at once, at most %d"), SC_MAX_TARGETS];
    return [NSString stringWithFormat:SCText(@"指令太多，一个键最多 %d 个", @"Too many commands, at most %d for a control"), SC_MAX_COMMANDS];
}

NSString *SCSteamNoteTitle(const SCSteamNote *note) {
    switch (note->kind) {
        case SCSteamKey:            return SCText(@"键盘按键", @"Keyboard key");
        case SCSteamMouseButton:    return SCText(@"鼠标按键", @"Mouse button");
        case SCSteamGameAction:     return SCText(@"游戏自己的动作，只有它的 Steam 版认识", @"Action of the game, known only to its version for Steam");
        case SCSteamFunction:       return SCText(@"Steam 自己的功能", @"Function of Steam");
        case SCSteamMenu:           return SCText(@"屏幕上的菜单", @"Menu on the screen");
        case SCSteamMouseRegion:    return SCText(@"鼠标区域", @"Mouse region");
        case SCSteamGyroMouse:      return SCText(@"原来控制鼠标，现在只作为体感", @"Moved the mouse. Now it is motion only");
        case SCSteamCenterPad:      return SCText(@"PlayStation 手柄中间的触摸板", @"Touchpad in the Middle of a PlayStation Controller");
        case SCSteamWheelList:      return SCText(@"转圈时轮流执行的一串指令", @"List of commands to go through by circling");
        case SCSteamChordOfSeveral: return SCText(@"要先按住好几个键的组合键", @"Button chord with several buttons held");
        case SCSteamTooMany:        return tooManyTitle(note->text);
        case SCSteamMissing:
            if (!strcmp(note->text, "set")) return SCText(@"换到一个文件里没有的动作集", @"Changes to an action set that is not in the file");
            if (!strcmp(note->text, "layer")) {
                return note->source < SCSourceCount ? SCText(@"用到一个这个动作集里没有的动作层", @"Uses a layer that this action set does not have")
                                                    : SCText(@"动作层所属的动作集不在文件里", @"Layer of an Action Set That Is Not in the File");
            }
            return SCText(@"文件里缺少的部分", @"Part that is not in the file");
        case SCSteamModeShift:      return SCText(@"模式切换，换成的用法都搬不过来", @"Mode shift to something that cannot be taken over");
        case SCSteamUnknown:        return SCText(@"这个版本不认识的内容", @"Not known to this version");
        case SCSteamPointerSet:     return SCText(@"鼠标指针出现或消失时自动换动作集", @"Changes the Action Set When the Mouse Pointer Comes or Goes");
        case SCSteamBrokenOff:      return SCText(@"文件到一半就断了，后面的内容可能没搬过来", @"The File Breaks Off, so Something May Be Missing");
        case SCSteamPadMouse:
        case SCSteamStickMouse:     return SCText(@"原来控制鼠标，现在推右摇杆。灵敏度可能要自己调", @"Moved the mouse, and pushes the right stick now. You may want to adjust the sensitivity");
        case SCSteamGyroStick:
            return [NSString stringWithFormat:SCText(@"按这个布局的设置去推摇杆。不想要的话，把它的行为改成“%@”", @"Pushes a stick, as the layout wants it. If you do not, change its behavior to “%@”"),
                                              SCBehaviorTitle(SCSourceGyro, SCBehaviorNone)];
        case SCSteamFlickStick:     return SCText(@"要按游戏校准转动的速度，不然转得太多或太少", @"The turning speed has to be calibrated for the game, or it turns too far or not far enough");
        case SCSteamSoftPress:      return SCText(@"轻按触控板的指令，按下时执行", @"Commands for a Light Press Are Done with Any Press");
        case SCSteamNoteKindCount:  break;
    }
    return @"?";
}

// Of what the file calls keys, mouse buttons, functions of Steam and parts of the controller,
// those that have a better name: for a key, what is printed on it.
static NSString *steamName(SCSteamNoteKind kind, NSString *name) {
    NSDictionary<NSString *, NSString *> *names = nil;
    if (kind == SCSteamKey) {
        names = @{
            @"Left Arrow": @"←", @"Right Arrow": @"→", @"Up Arrow": @"↑", @"Down Arrow": @"↓",
            @"Left Bracket": @"[", @"Right Bracket": @"]", @"Semicolon": @";", @"Comma": @",", @"Period": @".", @"Forward Slash": @"/", @"Backslash": @"\\",
            @"Dash": @"-", @"Equals": @"=", @"Back Tick": @"`", @"Single Quote": @"'",
            @"Space": SCText(@"空格", @"Space"), @"Return": SCText(@"回车", @"Return"), @"Enter": SCText(@"回车", @"Enter"),
        };
        if (names[name]) return names[name];
        // There are two of these.
        NSDictionary<NSString *, NSString *> *sides = @{ @"Left ": SCText(@"左 ", @"Left "), @"Right ": SCText(@"右 ", @"Right "), @"Keypad ": SCText(@"小键盘 ", @"Keypad ") };
        for (NSString *side in sides) if ([name hasPrefix:side]) return [sides[side] stringByAppendingString:[name substringFromIndex:side.length]];
    } else if (kind == SCSteamMouseButton) {
        names = @{
            @"Left": SCText(@"左键", @"Left"), @"Right": SCText(@"右键", @"Right"), @"Middle": SCText(@"中键", @"Middle"),
            @"Back": SCText(@"后退键", @"Back"), @"Forward": SCText(@"前进键", @"Forward"),
            @"Scroll Up": SCText(@"滚轮向上", @"Wheel Up"), @"Scroll Down": SCText(@"滚轮向下", @"Wheel Down"),
            @"Scroll Left": SCText(@"滚轮向左", @"Wheel Left"), @"Scroll Right": SCText(@"滚轮向右", @"Wheel Right"),
        };
    } else if (kind == SCSteamFunction) {
        if ([name hasPrefix:@"Ts "]) return SCText(@"触摸屏模式", @"Touchscreen Mode");
        if ([name hasPrefix:@"Sr "]) return SCText(@"屏幕阅读器", @"Screen Reader");
        names = @{
            @"Show Keyboard": SCText(@"显示键盘", @"Show Keyboard"), @"Screenshot": SCText(@"截图", @"Screenshot"),
            @"Set Led": SCText(@"手柄灯光", @"Controller Light"), @"Toggle Magnifier": SCText(@"放大镜", @"Magnifier"),
            @"System Key 1": SCText(@"快速访问菜单", @"Quick Access Menu"), @"Controller Poweroff": SCText(@"关闭手柄", @"Turn Off the Controller"),
            @"Quit Application": SCText(@"强制退出游戏", @"Force the Game to Quit"),
            @"Gr Toggle": SCText(@"开始或停止录像", @"Start or Stop Recording"), @"Gr Marker": SCText(@"录像标记", @"Timeline Marker"), @"Gr Clip": SCText(@"保存录像片段", @"Save a Clip"),
            @"Mouse Position": SCText(@"移动鼠标", @"Move the Mouse"), @"Mouse Delta": SCText(@"移动鼠标", @"Move the Mouse"),
            @"Camera Reset": SCText(@"视角回正", @"Reset the Camera"), @"Turn To Face Direction": SCText(@"转到一个方向", @"Face a Direction"),
            @"Dots Per 360 Calibration Spin": SCText(@"校准用的转圈", @"Calibration Spin"),
            @"Brightness Up": SCText(@"调亮屏幕", @"Brightness Up"), @"Brightness Down": SCText(@"调暗屏幕", @"Brightness Down"),
            @"Host Suspend": SCText(@"电脑睡眠", @"Suspend the Computer"), @"Host Restart": SCText(@"重启电脑", @"Restart the Computer"), @"Host Poweroff": SCText(@"电脑关机", @"Turn Off the Computer"),
        };
    } else {
        names = @{
            @"switch": SCSourceTitle(SCSourceButtons), @"button_diamond": @"ABXY", @"dpad": SCSourceTitle(SCSourceDpad), @"gyro": SCSourceTitle(SCSourceGyro),
            @"left_trigger": SCSourceTitle(SCSourceLeftTrigger), @"right_trigger": SCSourceTitle(SCSourceRightTrigger),
            @"joystick": SCSourceTitle(SCSourceLeftStick), @"right_joystick": SCSourceTitle(SCSourceRightStick),
            @"left_trackpad": SCSourceTitle(SCSourceLeftPad), @"right_trackpad": SCSourceTitle(SCSourceRightPad), @"center_trackpad": SCText(@"中间的触摸板", @"Center Touchpad"),
        };
    }
    return names[name] ?: name;
}

NSString *SCSteamNoteText(const SCSteamNote *note) {
    // Here it only says what the title says already.
    if (note->kind == SCSteamTooMany || (note->kind == SCSteamMissing && (!strcmp(note->text, "set") || !strcmp(note->text, "layer")))) return nil;
    NSString *text = nameOf(note->text);
    if (!text) return nil;
    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
    for (NSString *name in [text componentsSeparatedByString:@", "]) [names addObject:steamName(note->kind, name)];
    return [names.array componentsJoinedByString:SCText(@"、", @", ")];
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
        case SCSetSwipeDistance: return SCText(@"滑动距离", @"Swipe Distance");
        case SCSetSwipeRepeat: return SCText(@"一直滑就一直触发", @"Repeat While Sliding");
        case SCSetWheelMotion: return SCText(@"滚动方式", @"Wheel Motion");
        case SCSetWheelStep: return SCText(@"每格的角度", @"Degrees per Notch");
        case SCSetFlickRadius: return SCText(@"甩动的触发距离", @"Flick Distance");
        case SCSetFlickSnap: return SCText(@"甩动方向的对齐", @"Flick Snap");
        case SCSetFlickSensitivity: return SCText(@"转圈的灵敏度", @"Turning Sensitivity");
        case SCSetTurnSpeed: return SCText(@"游戏的转身速度", @"The Game's Turning Speed");
        case SCSetCameraStick: return SCText(@"转视角的摇杆", @"Camera Stick");
        case SCSetMinOutput: return SCText(@"最小输出", @"Minimum Output");
        case SCSetGyroEnable: return SCText(@"什么时候起作用", @"Gyro Activation");
        case SCSetGyroButtons: return SCText(@"控制键", @"Gyro Buttons");
        case SCSetGyroButtonsNeeded: return SCText(@"有多个控制键时", @"With Several Buttons");
        case SCSetGyroFullSpeed: return SCText(@"推到底所需的转速", @"Turning Speed for Full Tilt");
        case SCSetGyroDeadZone: return SCText(@"转速死区", @"Speed Dead Zone");
        case SCSetGyroSmoothing: return SCText(@"平滑", @"Smoothing");
        case SCSetGyroSteer: return SCText(@"左右方向看", @"Left and Right Follow");
        case SCSetTiltAxis: return SCText(@"倾斜方向", @"Tilt Axis");
        case SCSetTiltRange: return SCText(@"推到底的倾斜角度", @"Tilt for Full Deflection");
        case SCSetTiltDeadZone: return SCText(@"倾斜死区", @"Tilt Dead Zone");
        case SCSetGyroSwipeSpeed: return SCText(@"甩动速度", @"Swipe Speed");
        case SCSettingCount: break;
    }
    return @"?";
}

NSString *SCSettingDetail(SCSource source, SCSettingID setting) {
    BOOL pad = isPad(source), trigger = isTrigger(source), gyro = source == SCSourceGyro;
    switch (setting) {
        case SCSetRequiresClick: case SCSetButtonRequiresClick:
            return SCText(@"打开后，要按下触控板才算；关闭时，手指碰到就算", @"On: the trackpad has to be clicked. Off: a touch is enough");
        case SCSetHaptics: return SCText(@"可以统一决定，也可以由每个指令自己定", @"One choice for all, or as each command says");
        case SCSetOverlap: return SCText(@"越大，越容易同时按下两个方向", @"The larger, the easier it is to press two directions at once");
        case SCSetDeadZone:
            return gyro ? SCText(@"倾斜得比这少时，什么方向都不按；32767 等于“推到底的倾斜角度”", @"Tilted less than this, no direction is pressed. 32767 is the “Tilt for Full Deflection”")
                        : SCText(@"离中心这么近时，什么都不触发", @"This close to the center nothing is triggered");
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
        case SCSetSwipeDistance: return SCText(@"手指滑过这么远才算一次", @"How far the thumb has to slide");
        case SCSetSwipeRepeat: return SCText(@"每滑过这么远就触发一次；关闭时，手指抬起前只触发一次", @"Every such distance counts. Off: once until the thumb is lifted");
        case SCSetWheelStep:
            return pad ? SCText(@"每转过这个角度触发一次；左右滑或上下滑时，滑过半块触控板算 90°", @"It triggers each time you have circled this far. For straight slides, half the trackpad counts as 90°")
                       : SCText(@"每转过这个角度触发一次", @"It triggers each time you have circled this far");
        case SCSetFlickRadius: return SCText(@"推到离中心这么远时转身", @"Pushed out this far, the view turns");
        case SCSetFlickSensitivity: return SCText(@"沿着边缘转一圈，视角转多少；100% 是正好一圈", @"How far the view turns when you circle on the edge. At 100% a full circle is a full turn");
        case SCSetTurnSpeed:
            return SCText(@"摇杆推到底时，游戏的视角每秒转多少度。转身不够就调低，转过头就调高",
                          @"How many degrees a second the game turns the view with the stick at its limit. Lower it if turns fall short, raise it if they go too far");
        case SCSetCameraStick: return SCText(@"游戏用哪根摇杆转视角", @"The stick the game turns the view with");
        case SCSetMinOutput:
            return SCText(@"再慢的动作也至少推这么多，用来越过游戏的死区；太大时会一顿一顿", @"What even the slowest movement gives, to get past the game's dead zone. Too much makes it jerky");
        case SCSetGyroButtons: return SCText(@"可以选多个；一个都不选时，始终起作用", @"One or several. Without any the gyro is always on");
        case SCSetGyroFullSpeed: return SCText(@"手柄转得这么快时，摇杆推到底；越小越灵敏", @"The stick is at its limit when the controller turns this fast. Less is more sensitive");
        case SCSetGyroDeadZone: return SCText(@"转得比这慢时不动，用来滤掉手抖", @"Slower than this nothing moves, which keeps out a trembling hand");
        case SCSetGyroSmoothing: return SCText(@"越高越稳，但反应也越慢", @"The higher, the steadier, but also the slower to react");
        case SCSetGyroSteer: return SCText(@"怎样转动手柄算左右转", @"Which movement of the controller counts as turning left and right");
        case SCSetTiltRange: return SCText(@"倾斜到这个角度就算推到底；越小越灵敏", @"Tilted this far, it is at its limit. Less is more sensitive");
        case SCSetTiltDeadZone: return SCText(@"倾斜得比这少时没有输出", @"Tilted less than this, nothing comes out");
        case SCSetGyroSwipeSpeed: return SCText(@"转得这么快才算一次甩动；越小越容易触发", @"How fast the controller has to turn. Less triggers more easily");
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
        case SCSetWheelMotion:   titles = SCText((@[@"画圈", @"左右滑", @"上下滑"]), (@[@"Circular", @"Horizontal", @"Vertical"])); break;
        case SCSetFlickSnap:
            titles = SCText((@[@"不对齐", @"8 个方向", @"6 个方向", @"4 个方向", @"只有前后", @"不甩动，只转圈"]),
                            (@[@"None", @"8 Directions", @"6 Directions", @"4 Directions", @"Front and Back", @"Forward Only"]));
            break;
        case SCSetCameraStick:   titles = SCText((@[@"左摇杆", @"右摇杆"]), (@[@"Left Stick", @"Right Stick"])); break;
        case SCSetGyroEnable:
            titles = SCText((@[@"按住控制键时", @"不按控制键时", @"按一下开，再按一下关", @"始终"]), (@[@"Hold to Enable", @"Hold to Suppress", @"Toggle", @"Always On"]));
            break;
        case SCSetGyroButtonsNeeded: titles = SCText((@[@"按任意一个", @"要全部按住"]), (@[@"Any of Them", @"All of Them"])); break;
        case SCSetGyroSteer:     titles = SCText((@[@"平着转（偏航）", @"相对地面转", @"像方向盘那样倾（横滚）"]), (@[@"Yaw", @"World", @"Roll"])); break;
        case SCSetTiltAxis:      titles = SCText((@[@"前后和左右", @"只有左右", @"只有前后"]), (@[@"Both", @"Horizontal Only", @"Vertical Only"])); break;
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
        case SCSetWheelMotion:
            details = SCText((@[@"手指绕着触控板中心转", @"向右算“顺时针”，向左算“逆时针”", @"向下算“顺时针”，向上算“逆时针”"]),
                             (@[@"The thumb goes round the center of the trackpad", @"To the right is “Clockwise”, to the left “Counterclockwise”", @"Down is “Clockwise”, up “Counterclockwise”"]));
            break;
        case SCSetFlickSnap:
            details = SCText((@[@"往哪推就正好转向哪", @"转到最近的 45°", @"转到最近的 60°", @"转到最近的 90°", @"往后推就转身 180°", @"推出去时不转身"]),
                             (@[@"The view turns exactly to where you push", @"To the nearest 45°", @"To the nearest 60°", @"To the nearest 90°", @"Pushing back turns you round", @"Pushing it out turns nothing"]));
            break;
        case SCSetGyroEnable:
            details = SCText((@[@"松开就停", @"按住时暂停，方便把手柄转回来", @"不用一直按着", @"不需要控制键"]),
                             (@[@"It stops when you let go", @"Pauses while they are held, to bring the controller back", @"Nothing has to be held", @"No button needed"]));
            break;
        case SCSetGyroSteer:
            details = SCText((@[@"以手柄自己为准，平放时最自然", @"始终以地面为准，手柄怎么倾斜都一样", @"往左右倾斜手柄来转视角"]),
                             (@[@"As seen from the controller: natural while it lies flat", @"As seen from the ground, however the controller is tilted", @"Tilting the controller to the side, like a steering wheel"]));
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
            return info->decimals ? [NSString stringWithFormat:@"%g%@", value / 10.0, unit] : [NSString stringWithFormat:@"%d%@", value, unit];
        }
        case SCSettingIsControls: {
            NSMutableArray<NSString *> *titles = [NSMutableArray array];
            for (int bit = 0; bit < SC_HOLD_INPUTS; bit++) if (value & 1 << bit) [titles addObject:SCControlTitle(SCHoldInput(bit))];
            return titles.count ? [titles componentsJoinedByString:SCText(@"、", @", ")] : SCText(@"没有（始终起作用）", @"None (Always On)");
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
    if (source == SCSourceGyro) {
        groups = @[
            @[SCText(@"启用", @"Activation"), @(SCSetGyroEnable), @(SCSetGyroButtons), @(SCSetGyroButtonsNeeded)],
            @[SCText(@"动作", @"Movement"), @(SCSetGyroFullSpeed), @(SCSetGyroSteer), @(SCSetGyroDeadZone), @(SCSetGyroSmoothing), @(SCSetTiltAxis), @(SCSetTiltRange),
              @(SCSetTiltDeadZone), @(SCSetGyroSwipeSpeed), @(SCSetDpadLayout), @(SCSetOverlap), @(SCSetPulseInterval), @(SCSetPulseShare), @(SCSetDeadZone)],
            @[SCText(@"灵敏度", @"Sensitivity"), @(SCSetCurve), @(SCSetCurveExponent), @(SCSetInvertX), @(SCSetInvertY)],
            @[SCText(@"输出", @"Output"), @(SCSetCameraStick), @(SCSetOutputStick), @(SCSetOutputAxis), @(SCSetMinOutput)],
            @[SCText(@"震感", @"Haptics"), @(SCSetHaptics)],
        ];
    } else if (isTrigger(source)) {
        groups = @[
            @[SCText(@"轻扣", @"Soft Pull"), @(SCSetTriggerStyle), @(SCSetTriggerThreshold), @(SCSetTriggerRepeat), @(SCSetTriggerRepeatInterval)],
            @[SCText(@"行程", @"Range"), @(SCSetTriggerOutput), @(SCSetRangeStart), @(SCSetRangeEnd), @(SCSetCurve), @(SCSetCurveExponent)],
        ];
    } else {
        groups = @[
            @[SCText(@"常规", @"General"), @(SCSetTurnSpeed), @(SCSetFlickSnap), @(SCSetFlickSensitivity), @(SCSetFlickRadius), @(SCSetWheelMotion), @(SCSetWheelStep),
              @(SCSetSwipeDistance), @(SCSetSwipeRepeat), @(SCSetDpadLayout), @(SCSetOverlap), @(SCSetPulseInterval), @(SCSetPulseShare), @(SCSetRequiresClick), @(SCSetButtonRequiresClick),
              @(SCSetDeadZone), @(SCSetButtonRadius), @(SCSetButtonDistance), @(SCSetFloating), @(SCSetFloatingRange), @(SCSetFloatingArea)],
            @[SCText(@"灵敏度", @"Sensitivity"), @(SCSetSensitivity), @(SCSetVerticalScale), @(SCSetScaleX), @(SCSetScaleY), @(SCSetInvertX), @(SCSetInvertY),
              @(SCSetCurve), @(SCSetCurveExponent), @(SCSetCurveStyle), @(SCSetPrecision)],
            @[SCText(@"甩动和边缘", @"Flicks and the Edge"), @(SCSetFriction), @(SCSetVerticalFriction), @(SCSetEdgeSpin), @(SCSetEdgeRadius)],
            @[SCText(@"输出", @"Output"), @(SCSetCameraStick), @(SCSetMinOutput), @(SCSetOutputStick), @(SCSetOutputAxis), @(SCSetRotation), @(SCSetMinOutputX), @(SCSetMinOutputY), @(SCSetMoveThreshold),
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
