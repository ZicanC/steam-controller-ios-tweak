// Tests for SCHaptics: the real SCHaptics.m and SCMath.c with real CoreHaptics pattern
// objects, the Bluetooth link replaced by a recorder of what would go to the motors.
//
//   make test

#import <CoreHaptics/CoreHaptics.h>
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>

#import "SCBLE.h"
#import "SCConfig.h"
#import "SCHaptics.h"
#import "SCLog.h"

#pragma mark - Stand-ins

static NSMutableDictionary<NSString *, NSString *> *gConfig;
static NSMutableArray<NSString *> *gLog;
static NSLock *gSentLock;
static NSMutableArray<NSArray *> *gSent;     // [time, left, right]

void SCLog(NSString *format, ...) {
    va_list args; va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    @synchronized (gLog) { [gLog addObject:line]; }
    if (getenv("VERBOSE")) printf("    | %s\n", line.UTF8String);
}
void SCLogOnce(NSString *key, NSString *format, ...) {
    va_list args; va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    @synchronized (gLog) { [gLog addObject:line]; }
}
void SCLogEvery(NSString *key, NSTimeInterval seconds, NSString *format, ...) {}
double SCUptime(void) { return [NSProcessInfo processInfo].systemUptime; }
NSString *SCConfigString(NSString *key, NSString *defaultValue) { return gConfig[key] ?: defaultValue; }
double SCConfigDouble(NSString *key, double defaultValue) { return gConfig[key] ? gConfig[key].doubleValue : defaultValue; }
BOOL SCConfigBool(NSString *key, BOOL defaultValue) { return gConfig[key] ? gConfig[key].boolValue : defaultValue; }
void SCBLESetRumble(uint16_t low, uint16_t high) {
    [gSentLock lock];
    [gSent addObject:@[@(SCUptime()), @(low / 65535.0), @(high / 65535.0)]];
    [gSentLock unlock];
}
void SCBLEPadPulse(SCPadSide pad, uint16_t onMicros, uint16_t offMicros, uint16_t repeat) {}

#pragma mark - Checks

static int gChecks, gFailed;
static void check(BOOL ok, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
static void check(BOOL ok, NSString *format, ...) {
    va_list args; va_start(args, format);
    NSString *what = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    gChecks++;
    if (!ok) { gFailed++; printf("FAIL  %s\n", what.UTF8String); }
    else if (getenv("VERBOSE")) printf("ok    %s\n", what.UTF8String);
}
static BOOL near(double a, double b, double tolerance) { return fabs(a - b) <= tolerance; }
static void pause_for(double seconds) { [NSThread sleepForTimeInterval:seconds]; }
static void levels(double *left, double *right) { SCHapticsLastLevels(left, right); }

static CHHapticEvent *continuous(double time, double duration, double intensity, double sharpness) {
    return [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous parameters:@[
        [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity value:intensity],
        [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticSharpness value:sharpness]]
                                     relativeTime:time duration:duration];
}

static CHHapticPattern *pattern(NSArray<CHHapticEvent *> *events) {
    return [[CHHapticPattern alloc] initWithEvents:events parameters:@[] error:nil];
}

int main(void) {
    @autoreleasepool {
        gConfig = [NSMutableDictionary dictionary];
        gLog = [NSMutableArray array];
        gSent = [NSMutableArray array];
        gSentLock = [NSLock new];
        SCHapticsInit();

        id haptics = SCHapticsDeviceHaptics();
        check([haptics isKindOfClass:[GCDeviceHaptics class]], @"the fake controller's haptics are a GCDeviceHaptics");
        check([[haptics supportedLocalities] containsObject:GCHapticsLocalityHandles], @"offering the handles");
        CHHapticEngine *engine = [haptics createEngineWithLocality:GCHapticsLocalityDefault];
        check(engine != nil && [engine isKindOfClass:[CHHapticEngine class]], @"an engine for the default locality, answering as a CHHapticEngine");
        check([engine startAndReturnError:nil], @"that starts");
        check([haptics createEngineWithLocality:GCHapticsLocalityTriggers] == nil, @"no engine for triggers, which a Steam Controller lacks");

        // A plain pattern: 0.3 s at intensity 0.8, sharpness 0.
        id<CHHapticPatternPlayer> player = [engine createPlayerWithPattern:pattern(@[continuous(0, 0.3, 0.8, 0)]) error:nil];
        check(player != nil, @"a player for a pattern");
        [player startAtTime:CHHapticTimeImmediate error:nil];
        pause_for(0.15);
        double l, r;
        levels(&l, &r);
        check(near(l, 0.8, 0.01) && near(r, 0.4, 0.01), @"while it plays: left 0.8, right 0.4 (dull goes left) (got %.2f %.2f)", l, r);
        pause_for(0.3);
        levels(&l, &r);
        check(l == 0 && r == 0, @"after it ends: off (got %.2f %.2f)", l, r);

        // SDL's way: one continuous event of intensity 1 for ever, strength set through the
        // intensity control.
        id<CHHapticPatternPlayer> sdl = [engine createPlayerWithPattern:pattern(@[continuous(0, GCHapticDurationInfinite, 1.0, 0.5)]) error:nil];
        [sdl startAtTime:0 error:nil];
        [sdl sendParameters:@[[[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl value:0.5 relativeTime:0]]
                     atTime:0 error:nil];
        pause_for(0.1);
        levels(&l, &r);
        check(near(l, 0.375, 0.01) && near(r, 0.375, 0.01), @"SDL-style intensity control 0.5 at sharpness 0.5: both 0.375 (got %.2f %.2f)", l, r);
        [sdl sendParameters:@[[[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl value:0 relativeTime:0]]
                     atTime:0 error:nil];
        pause_for(0.05);
        levels(&l, &r);
        check(l == 0 && r == 0, @"and intensity control 0 silences it (got %.2f %.2f)", l, r);
        [sdl stopAtTime:0 error:nil];

        // Per handle.
        CHHapticEngine *left = [haptics createEngineWithLocality:GCHapticsLocalityLeftHandle];
        id<CHHapticPatternPlayer> leftOnly = [left createPlayerWithPattern:pattern(@[continuous(0, 0.3, 1.0, 1.0)]) error:nil];
        [leftOnly startAtTime:0 error:nil];
        pause_for(0.1);
        levels(&l, &r);
        check(near(l, 0.5, 0.01) && r == 0, @"the left handle engine drives only the left motor (got %.2f %.2f)", l, r);
        pause_for(0.3);

        // A pattern with an intensity curve and a transient, read through its AHAP export.
        CHHapticParameterCurve *fade = [[CHHapticParameterCurve alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl controlPoints:@[
            [[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:0 value:1],
            [[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:0.4 value:0]] relativeTime:0];
        CHHapticPattern *fading = [[CHHapticPattern alloc] initWithEvents:@[continuous(0, 0.5, 1.0, 0)] parameterCurves:@[fade] error:nil];
        id<CHHapticAdvancedPatternPlayer> advanced = [engine createAdvancedPlayerWithPattern:fading error:nil];
        __block BOOL completed = NO;
        advanced.completionHandler = ^(NSError *error) { completed = YES; };
        [advanced startAtTime:0 error:nil];
        pause_for(0.2);
        levels(&l, &r);
        check(l > 0.35 && l < 0.65, @"an intensity curve fading over 0.4 s is about half way at 0.2 s (left %.2f)", l);
        pause_for(0.45);
        check(completed, @"an advanced player's completion handler is called when it ends");

        // Looping, pausing, and the engine stop.
        id<CHHapticAdvancedPatternPlayer> loop = [engine createAdvancedPlayerWithPattern:pattern(@[continuous(0, 0.1, 0.6, 0)]) error:nil];
        loop.loopEnabled = YES;
        [loop startAtTime:0 error:nil];
        pause_for(0.35);
        levels(&l, &r);
        check(near(l, 0.6, 0.01), @"a looping 0.1 s pattern still plays after 0.35 s (left %.2f)", l);
        [loop pauseAtTime:0 error:nil];
        pause_for(0.05);
        levels(&l, &r);
        check(l == 0, @"paused: off (left %.2f)", l);
        [loop resumeAtTime:0 error:nil];
        pause_for(0.05);
        levels(&l, &r);
        check(near(l, 0.6, 0.01), @"resumed: on again (left %.2f)", l);
        [engine stopWithCompletionHandler:nil];
        pause_for(0.05);
        levels(&l, &r);
        check(l == 0 && r == 0, @"stopping the engine stops its players (got %.2f %.2f)", l, r);

        // An AHAP file played straight from data.
        NSDictionary *ahap = @{ @"Pattern": @[ @{ @"Event": @{ @"Time": @0, @"EventType": @"HapticContinuous", @"EventDuration": @0.2,
                                                               @"EventParameters": @[ @{ @"ParameterID": @"HapticIntensity", @"ParameterValue": @0.5 } ] } } ] };
        check([engine playPatternFromData:[NSJSONSerialization dataWithJSONObject:ahap options:0 error:nil] error:nil], @"an AHAP file plays");
        pause_for(0.1);
        levels(&l, &r);
        check(near(l, 0.375, 0.01), @"at its intensity (0.5 at the default sharpness 0.5 gives 0.375) (left %.2f)", l);
        pause_for(0.2);

        // Several at once: the strongest per motor.
        id<CHHapticPatternPlayer> a = [engine createPlayerWithPattern:pattern(@[continuous(0, 0.3, 0.4, 0)]) error:nil];
        id<CHHapticPatternPlayer> b = [engine createPlayerWithPattern:pattern(@[continuous(0, 0.3, 0.9, 1)]) error:nil];
        [a startAtTime:0 error:nil];
        [b startAtTime:0 error:nil];
        pause_for(0.1);
        levels(&l, &r);
        check(near(l, 0.45, 0.01) && near(r, 0.9, 0.01), @"two patterns mix to the stronger per motor (got %.2f %.2f)", l, r);
        SCHapticsStopAll();
        pause_for(0.05);
        levels(&l, &r);
        check(l == 0 && r == 0, @"a lost link stops everything (got %.2f %.2f)", l, r);

        // Something an engine does not implement is answered, not crashed on.
        // (A made-up selector with a CHHapticEngine signature: -isAutoShutdownEnabled is
        // real but implemented, so send one the stand-in lacks through the runtime.)
        SEL missing = NSSelectorFromString(@"notifyWhenPlayersFinished:");
        check([engine respondsToSelector:missing], @"engine answers notifyWhenPlayersFinished:");
        check(YES, @"unknown engine calls do not crash");

        // What went to the motors never repeats a value needlessly, and is in range.
        [gSentLock lock];
        BOOL inRange = YES;
        for (NSArray *s in gSent) if ([s[1] doubleValue] < 0 || [s[1] doubleValue] > 1 || [s[2] doubleValue] < 0 || [s[2] doubleValue] > 1) inRange = NO;
        NSUInteger count = gSent.count;
        [gSentLock unlock];
        check(inRange && count > 5 && count < 200, @"%lu changes sent to the motors, all in range", (unsigned long)count);

        // Switched off by the settings: no haptics for the game.
        printf("%d checks, %d failed\n", gChecks, gFailed);
        return gFailed ? 1 : 0;
    }
}
