// scprobe — talks to the controller from a Mac with the same Bluetooth and protocol code the
// tweak uses, and prints what it decodes. It answers the hardware questions (which
// characteristics exist, does the IMU start, which way do the axes point) in minutes,
// without an iPad in the loop.
//
//   make probe && ./build/mac/scprobe
//
// Pair the controller with the Mac first (System Settings > Bluetooth). The full log goes
// to ./SCTweak.log; settings are read from ./SCTweak.conf if present.

#import <Foundation/Foundation.h>

#import "SCBLE.h"
#import "SCConfig.h"
#import "SCCore.h"
#import "SCGameController.h"
#import "SCLog.h"
#import "SCMotion.h"
#import "SCOverlay.h"

// The probe has no game to feed and no screen to show a menu on, so those layers are
// replaced by a printer.

static NSString *buttonNames(uint32_t buttons) {
    static const struct { uint32_t mask; const char *name; } table[] = {
        { SC_BTN_A, "A" }, { SC_BTN_B, "B" }, { SC_BTN_X, "X" }, { SC_BTN_Y, "Y" },
        { SC_BTN_LB, "LB" }, { SC_BTN_RB, "RB" }, { SC_BTN_L3, "L3" }, { SC_BTN_R3, "R3" },
        { SC_BTN_L4, "L4" }, { SC_BTN_L5, "L5" }, { SC_BTN_R4, "R4" }, { SC_BTN_R5, "R5" },
        { SC_BTN_MENU, "Menu" }, { SC_BTN_VIEW, "View" }, { SC_BTN_STEAM, "Steam" }, { SC_BTN_QAM, "QAM" },
        { SC_BTN_DPAD_UP, "Up" }, { SC_BTN_DPAD_DOWN, "Down" }, { SC_BTN_DPAD_LEFT, "Left" }, { SC_BTN_DPAD_RIGHT, "Right" },
        { SC_BTN_LPAD_TOUCH, "LPadTouch" }, { SC_BTN_RPAD_TOUCH, "RPadTouch" },
        { SC_BTN_LPAD_CLICK, "LPadClick" }, { SC_BTN_RPAD_CLICK, "RPadClick" },
        { SC_BTN_LSTICK_TOUCH, "LStickTouch" }, { SC_BTN_RSTICK_TOUCH, "RStickTouch" },
        { SC_BTN_LGRIP_TOUCH, "LGrip" }, { SC_BTN_RGRIP_TOUCH, "RGrip" },
        { SC_BTN_LT_FULL, "LTFull" }, { SC_BTN_RT_FULL, "RTFull" },
    };
    NSMutableArray *names = [NSMutableArray array];
    for (size_t i = 0; i < sizeof(table) / sizeof(table[0]); i++) {
        if (buttons & table[i].mask) [names addObject:@(table[i].name)];
    }
    return names.count ? [names componentsJoinedByString:@" "] : @"-";
}

void SCGCInstallHooks(void) {}
void SCGCAppDidFinishLaunching(void) {}
NSString *SCGCStatusLine(void) { return @""; }

void SCHapticsStopAll(void) { SCBLESetRumble(0, 0); }

void SCOverlayRequested(void) { printf("\n*** the control that opens the floating menu was pressed ***\n\n"); }
void SCOverlaySetChanged(int set) { printf("\n*** action set %d ***\n\n", set + 1); }

// Once the link is up: a short rumble and one pulse on each trackpad, so the haptic
// writes can be checked from the Mac too (the log says whether each write was accepted).
static void hapticCheck(void) {
    printf("Haptics check: rumble for 0.4 s, then a pulse on the left and on the right trackpad.\n");
    SCBLESetRumble(30000, 30000);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SCBLESetRumble(0, 0);
        SCBLEPadPulse(SCPadLeft, 450, 0, 1);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SCBLEPadPulse(SCPadRight, 450, 0, 1);
    });
}

void SCGCSetLinkReady(BOOL ready) {
    if (ready) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ hapticCheck(); });
        });
    }
    printf("\n*** controller %s ***\n\n", ready ? "READY: first input report received" : "LOST");
}

void SCGCFrameAvailable(void) {
    static double lastPrint;
    double now = SCUptime();
    if (now - lastPrint < 0.1) return;
    lastPrint = now;

    SCGamepadFrame frame;
    BOOL followUp = NO;
    if (!SCCoreTakeGamepadFrame(&frame, &followUp)) return;
    SCMotionSample motion = { 0 };
    BOOL hasMotion = SCCoreCopyMotionSample(&motion);

    printf("L %+.2f %+.2f  R(+gyro) %+.2f %+.2f  LT %.2f RT %.2f  dpad %+.0f %+.0f  [%s]\n",
           frame.lx, frame.ly, frame.rx, frame.ry, frame.lt, frame.rt, frame.dpadX, frame.dpadY,
           buttonNames(frame.buttons).UTF8String);
    if (hasMotion && motion.live) {
        printf("   gyro deg/s %+7.1f %+7.1f %+7.1f   accel G %+5.2f %+5.2f %+5.2f  (raw controller axes)\n",
               motion.rawGyroDps.x, motion.rawGyroDps.y, motion.rawGyroDps.z,
               motion.rawAccelG.x, motion.rawAccelG.y, motion.rawAccelG.z);
    } else {
        printf("   IMU not live yet\n");
    }
}

void SCCMInstallHooks(void) {}
void SCCMAppDidFinishLaunching(void) {}
void SCCMSetControllerLive(BOOL live) { printf("\n*** IMU %s ***\n\n", live ? "LIVE: gyro data is arriving" : "stopped"); }
void SCCMSampleAvailable(const SCMotionSample *sample) {}
NSString *SCCMStatusLine(void) { return @""; }

int main(void) {
    @autoreleasepool {
        setenv("SCTWEAK_LOG_STDERR", "1", 0);
        NSString *here = [NSFileManager defaultManager].currentDirectoryPath;
        SCLogOpen(here);
        SCConfigLoad(here);
        SCLog(@"==== scprobe ====");
        SCLog(@"%@", SCConfigLoadReport());
        SCCoreInit();

        printf("Looking for the controller. Pair it in System Settings > Bluetooth first.\n"
               "Then try: press buttons, lay it flat (accel should read about 0 0 +1),\n"
               "turn it left (gyro z should go positive), lift its far edge (gyro x positive).\n"
               "Full log: %s   Ctrl-C to quit.\n\n", SCLogPath().UTF8String);

        dispatch_async(dispatch_get_main_queue(), ^{
            SCBLEStart();
            // Every module has read its settings by now.
            SCLog(@"%@", SCConfigDescription());
            NSString *unused = SCConfigUnusedReport();
            if (unused.length) SCLog(@"%@", unused);
        });

        dispatch_source_t status = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(status, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), 5 * NSEC_PER_SEC, NSEC_PER_SEC);
        dispatch_source_set_event_handler(status, ^{
            SCLog(@"status | %@ | %@", SCBLEStatusLine(), SCCoreStatusLine());
            SCCoreBattery battery;
            if (SCCoreCopyBattery(&battery)) {
                static const char *const states[] = { "state unknown", "in use", "charging", "full" };
                printf("*** battery %d%%, %s ***\n", battery.percent, states[battery.state]);
            }
        });
        dispatch_resume(status);

        [[NSRunLoop mainRunLoop] run];
    }
    return 0;
}
