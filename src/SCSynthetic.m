// SCSynthetic — see SCSynthetic.h.

#import "SCSynthetic.h"

#import "SCConfig.h"
#import "SCCore.h"
#import "SCLog.h"

// The controller sends roughly this many reports a second over BLE.
static const double kReportHz = 150.0;
static const int16_t kOneG = 16384;
// 100 deg/s in raw gyro counts.
static const int16_t kHundredDps = 1638;
// How often SCCore is told the time while the "link" is ready (SCCoreNoteSilence), so that a
// gap in the stream is handled as it would be on the real link.
static const double kSilenceTick = 0.05;

typedef NS_ENUM(NSInteger, SCPattern) {
    SCPatternIdle,      // at rest, lying flat
    SCPatternButtons,   // a fixed set of buttons, sticks and triggers held
    SCPatternYaw,       // turning left at a steady 100 deg/s
    SCPatternPitch,     // far edge rising at a steady 100 deg/s
    SCPatternTap,       // A pressed for a single report twice a second
    SCPatternNoImu,     // reports arrive but the IMU timestamp never moves
    SCPatternStall,     // turns left for 3 s, then sends nothing for 3 s, without "disconnecting"
    SCPatternPads,      // left pad held right of centre; right pad lands, then slides right by 0.2 and stays
    SCPatternBack,      // the four back buttons held
    SCPatternFlick,     // the right pad: the thumb slides right, all the way across, once a second
    SCPatternHold,      // B held from half a second on, for good
    SCPatternMenu,      // the "..." button pressed for a moment two seconds in, and again every ten seconds
    SCPatternDemo,      // cycles through everything, for looking at on screen
};

// Reports, link changes and silence ticks all come from this one serial queue, as SCCore
// requires of a transport.
static dispatch_queue_t gQueue;
static dispatch_source_t gTimer;
static dispatch_source_t gSilenceTimer;
static double gLastSilenceNote;     // gQueue only
static SCPattern gPattern;
static SCReportKind gLayout;
static double gBatteryPercent;
static BOOL gCharging;
static uint64_t gTick;
static BOOL gAnnounced;

static SCPattern patternNamed(NSString *name) {
    NSDictionary<NSString *, NSNumber *> *names = @{
        @"idle": @(SCPatternIdle), @"buttons": @(SCPatternButtons), @"yaw": @(SCPatternYaw),
        @"pitch": @(SCPatternPitch), @"tap": @(SCPatternTap), @"noimu": @(SCPatternNoImu),
        @"stall": @(SCPatternStall), @"pads": @(SCPatternPads), @"back": @(SCPatternBack),
        @"flick": @(SCPatternFlick), @"hold": @(SCPatternHold), @"menu": @(SCPatternMenu), @"demo": @(SCPatternDemo),
    };
    NSNumber *found = names[name.lowercaseString];
    if (!found) SCLog(@"synthetic: unknown synthPattern '%@', using demo", name);
    return found ? (SCPattern)found.integerValue : SCPatternDemo;
}

static void fillButtons(SCRawState *s) {
    s->buttons = SC_BTN_A | SC_BTN_DPAD_UP | SC_BTN_LB | SC_BTN_MENU | SC_BTN_RT_FULL;
    s->lx = 16384;  s->ly = -16384;
    s->trigL = 8192; s->trigR = 32767;
}

static void fillPads(SCRawState *s, double t) {
    s->buttons = SC_BTN_LPAD_TOUCH | SC_BTN_RPAD_TOUCH;
    s->lpadX = 19661;                               // 0.6 of the way to the right edge
    s->rpadX = t < 0.5 ? -6553 : 0;                 // lands at -0.2, then 0.2 to the right of that
}

// Slides from -0.8 to 0.8 in 0.8 s and then lifts for the rest of the second.
static void fillFlick(SCRawState *s, double t) {
    double phase = fmod(t, 1.0);
    if (phase >= 0.8) return;
    s->buttons = SC_BTN_RPAD_TOUCH;
    s->rpadX = (int16_t)(32767 * (-0.8 + 2.0 * phase));
}

static void fillDemo(SCRawState *s, double t) {
    double phase = fmod(t, 12.0);
    if (phase < 2.0) {
        // rest
    } else if (phase < 4.0) {                       // left stick circle
        double a = (phase - 2.0) * M_PI;
        s->lx = (int16_t)(30000 * cos(a)); s->ly = (int16_t)(30000 * sin(a));
    } else if (phase < 6.0) {                       // face buttons one after another
        const uint32_t order[] = { SC_BTN_A, SC_BTN_B, SC_BTN_X, SC_BTN_Y };
        s->buttons = order[(int)((phase - 4.0) * 2.0) % 4];
        s->trigL = (int16_t)(32767 * (phase - 4.0) / 2.0);
    } else if (phase < 9.0) {                       // yaw left then right
        s->gyro[2] = (int16_t)(kHundredDps * sin((phase - 6.0) * 2.0 * M_PI / 3.0));
    } else {                                        // pitch up then down
        s->gyro[0] = (int16_t)(kHundredDps * sin((phase - 9.0) * 2.0 * M_PI / 3.0));
    }
}

// The battery every ten seconds: `synthBattery` percent and falling by one a minute, or
// charging with synthCharging = 1.
static void emitBattery(double t) {
    double percent = fmax(0, fmin(100, gBatteryPercent - floor(t / 60.0)));
    uint16_t millivolts = (uint16_t)(3500 + 7 * percent);
    uint8_t bytes[SC_BATTERY_LEN] = { gCharging ? SC_CHARGE_CHARGING : SC_CHARGE_DISCHARGING, (uint8_t)percent,
                                      (uint8_t)millivolts, (uint8_t)(millivolts >> 8) };
    SCCoreHandleNotification(SCReportBattery, bytes, sizeof(bytes), SCUptime());
}

static void emitReport(void) {
    double t = gTick / kReportHz;
    // The stall: the stream stops in mid-turn and the link stays "ready", which is what a
    // radio shadow looks like. Only the silence tick tells the core that time passes.
    if (gPattern == SCPatternStall && fmod(t, 6.0) >= 3.0) { gTick++; return; }
    SCRawState s = { 0 };
    s.kind = gLayout;
    s.seq = (uint8_t)gTick;
    s.accel[2] = kOneG;    // lying flat, face up

    switch (gPattern) {
        case SCPatternIdle:    break;
        case SCPatternButtons: fillButtons(&s); break;
        case SCPatternYaw:     s.gyro[2] = kHundredDps; break;
        case SCPatternPitch:   s.gyro[0] = kHundredDps; break;
        case SCPatternTap:     if (gTick % 75 == 10) s.buttons = SC_BTN_A; break;
        case SCPatternNoImu:   break;
        case SCPatternStall:   s.gyro[2] = kHundredDps; break;
        case SCPatternPads:    fillPads(&s, t); break;
        case SCPatternBack:    s.buttons = SC_BTN_L4 | SC_BTN_L5 | SC_BTN_R4 | SC_BTN_R5; break;
        case SCPatternFlick:   fillFlick(&s, t); break;
        case SCPatternHold:    if (t >= 0.5) s.buttons = SC_BTN_B; break;
        case SCPatternMenu:    if (t >= 2.0 && fmod(t - 2.0, 10.0) < 0.2) s.buttons = SC_BTN_QAM; break;
        case SCPatternDemo:    fillDemo(&s, t); break;
    }

    if (gPattern != SCPatternNoImu) {
        // Layout A counts microseconds in 32 bits, layout B counts 32 us ticks in 16 bits.
        double micros = t * 1e6;
        s.imuTimestamp = gLayout == SCReportStateB ? (uint16_t)(uint64_t)(micros / 32.0) : (uint32_t)(uint64_t)micros;
    }

    uint8_t bytes[SC_STATE_LEN];
    SCEncodeState(&s, bytes);
    SCCoreHandleNotification(gLayout, bytes, sizeof(bytes), SCUptime());
    if (!gAnnounced) {
        gAnnounced = YES;
        SCCoreSetLinkReady(YES);
    }
    if (gTick % (uint64_t)(kReportHz * 10) == (uint64_t)kReportHz / 2) emitBattery(t);
    gTick++;
}

#pragma mark - Silence tick

// gQueue only. Tells the core the time, once the first report has announced the link.
static void noteSilence(void) {
    if (!gAnnounced) return;
    gLastSilenceNote = SCUptime();
    SCCoreNoteSilence(gLastSilenceNote);
}

// gQueue only. The same for the replay, which has no timer: only if a tick is due.
static void noteSilenceIfDue(void) {
    if (SCUptime() - gLastSilenceNote >= kSilenceTick * 0.9) noteSilence();
}

// gQueue only. The replay occupies the queue for as long as it runs, so a timer on the
// queue would never fire during a gap in the recording; the gap is slept through in
// slices instead, each ending when the next tick is due.
static void waitNotingSilence(double seconds) {
    double end = SCUptime() + seconds;
    for (;;) {
        double now = SCUptime(), left = end - now;
        if (left <= 0) return;
        double untilTick = gAnnounced ? gLastSilenceNote + kSilenceTick - now : kSilenceTick;
        [NSThread sleepForTimeInterval:MIN(left, MAX(untilTick, 0.001))];
        noteSilenceIfDue();
    }
}

#pragma mark - Replay

// One line of a raw dump: "<seconds> <kind hex> <payload hex>".
static BOOL parseDumpLine(NSString *line, double *time, SCReportKind *kind, NSMutableData *payload) {
    NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
    if (parts.count != 3) return NO;
    *time = parts[0].doubleValue;
    unsigned kindValue = 0;
    if (![[NSScanner scannerWithString:parts[1]] scanHexInt:&kindValue]) return NO;
    *kind = (SCReportKind)kindValue;
    NSString *hex = parts[2];
    if (hex.length % 2) return NO;
    payload.length = 0;
    for (NSUInteger i = 0; i < hex.length; i += 2) {
        unsigned byte = 0;
        if (![[NSScanner scannerWithString:[hex substringWithRange:NSMakeRange(i, 2)]] scanHexInt:&byte]) return NO;
        uint8_t b = (uint8_t)byte;
        [payload appendBytes:&b length:1];
    }
    return YES;
}

static void startReplay(NSString *path) {
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSASCIIStringEncoding error:nil];
    if (!text) {
        SCLog(@"synthetic: replayFile '%@' could not be read", path);
        return;
    }
    NSArray<NSString *> *lines = [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    BOOL loop = SCConfigBool(@"replayLoop", YES);
    SCLog(@"synthetic: replaying %lu lines from %@%@", (unsigned long)lines.count, path, loop ? @" in a loop" : @"");

    dispatch_async(gQueue, ^{
        NSMutableData *payload = [NSMutableData data];
        do {
            double firstTime = -1, startHost = SCUptime();
            for (NSString *line in lines) {
                // This block runs for as long as the replay does, so without a pool of
                // its own every temporary object of every line would pile up.
                @autoreleasepool {
                    double time; SCReportKind kind;
                    if (!parseDumpLine(line, &time, &kind, payload)) continue;
                    if (firstTime < 0) firstTime = time;
                    double wait = (time - firstTime) - (SCUptime() - startHost);
                    if (wait > 0) waitNotingSilence(wait);
                    SCCoreHandleNotification(kind, payload.bytes, payload.length, SCUptime());
                    if (!gAnnounced && (kind == SCReportStateA || kind == SCReportStateB)) {
                        gAnnounced = YES;
                        gLastSilenceNote = SCUptime();
                        SCCoreSetLinkReady(YES);
                    }
                    noteSilenceIfDue();
                }
            }
            if (firstTime < 0) { SCLog(@"synthetic: no usable lines in the replay file"); return; }
            // A recording that spans no time (a single usable line, or every line with the
            // same time stamp) would otherwise loop without a pause and feed the core the
            // same reports as fast as a CPU core can. One pass takes at least one report
            // period, so such a file repeats at the controller's own rate.
            double took = SCUptime() - startHost;
            if (loop && took < 1.0 / kReportHz) waitNotingSilence(1.0 / kReportHz - took);
        } while (loop);
        gAnnounced = NO;    // no silence tick once the link is reported lost
        SCCoreSetLinkReady(NO);
    });
}

// A replayFile without a folder is looked up where the dump was written: the log folder,
// next to SCTweak.raw.log. (Taken as given it would be resolved against the process's
// working directory, which inside an app is nowhere useful.) Returns nil if there is no
// such file; the log says where it looked.
static NSString *resolveReplayPath(NSString *configured) {
    if (!configured.length) {
        SCLog(@"synthetic: source=replay but replayFile is not set, so there is nothing to replay. Set replayFile to the "
              @"dump's file name (for example SCTweak.raw.log); a name without a folder is looked up in the log folder %@",
              SCLogDirectory() ?: @"(none)");
        return nil;
    }
    NSString *path = configured, *how = @"an absolute path, used as it is";
    if ([configured hasPrefix:@"~"]) {
        path = configured.stringByExpandingTildeInPath;
        how = @"relative to the home folder";
    } else if (!configured.isAbsolutePath) {
        NSString *directory = SCLogDirectory();
        if (directory) {
            path = [directory stringByAppendingPathComponent:configured];
            how = @"not an absolute path, so it is looked up in the log folder";
        } else {
            how = @"not an absolute path and there is no log folder, so it is looked up in the working directory";
        }
    }
    BOOL isDirectory = NO;
    BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDirectory];
    if (exists && !isDirectory) {
        NSNumber *size = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil][NSFileSize];
        SCLog(@"synthetic: replayFile '%@' is %@: %@ - found, %@ bytes", configured, how, path, size ?: @"?");
        return path;
    }
    SCLog(@"synthetic: replayFile '%@' is %@: %@ - %@. Nothing is replayed; copy the dump there or correct replayFile.",
          configured, how, path, exists ? @"that is a folder, not a file" : @"NOT FOUND");
    return nil;
}

#pragma mark - Start

void SCSyntheticStart(void) {
    gQueue = dispatch_queue_create("dev.sctweak.synthetic", DISPATCH_QUEUE_SERIAL);

    if ([SCConfigString(@"source", @"ble").lowercaseString isEqualToString:@"replay"]) {
        NSString *path = resolveReplayPath(SCConfigString(@"replayFile", @""));
        if (path) startReplay(path);
        return;
    }

    gPattern = patternNamed(SCConfigString(@"synthPattern", @"demo"));
    gLayout = SCConfigInteger(@"synthLayout", 45) == 47 ? SCReportStateB : SCReportStateA;
    gBatteryPercent = SCConfigDouble(@"synthBattery", 76);
    gCharging = SCConfigBool(@"synthCharging", NO);
    // A real controller connects some time after the game has started; keep that order.
    double delay = SCConfigDouble(@"synthDelay", 1.0);
    SCLog(@"synthetic: generating pattern %ld as report 0x%02x at %.0f Hz after %.1f s (no Bluetooth involved)",
          (long)gPattern, (unsigned)gLayout, kReportHz, delay);

    gTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gQueue);
    dispatch_source_set_timer(gTimer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                              (uint64_t)(NSEC_PER_SEC / kReportHz), NSEC_PER_MSEC / 2);
    dispatch_source_set_event_handler(gTimer, ^{ emitReport(); });
    dispatch_resume(gTimer);

    // Only the stall pattern ever pauses, but the real link ticks all the time while ready,
    // so this one does too. It does nothing until the first report has announced the link.
    gSilenceTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gQueue);
    dispatch_source_set_timer(gSilenceTimer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSilenceTick * NSEC_PER_SEC)),
                              (uint64_t)(kSilenceTick * NSEC_PER_SEC), 5 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(gSilenceTimer, ^{ noteSilence(); });
    dispatch_resume(gSilenceTimer);
}
