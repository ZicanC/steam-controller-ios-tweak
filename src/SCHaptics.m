// SCHaptics — see SCHaptics.h.
//
// The pieces a game meets, all stand-ins for CoreHaptics objects that would otherwise
// drive the iPad's own (absent) actuator:
//   SCDeviceHaptics   the fake controller's `haptics`, a GCDeviceHaptics subclass
//   SCHapticEngine    what createEngineWithLocality: returns, in place of a CHHapticEngine
//   SCHapticPlayer    what the engine's createPlayerWithPattern: returns
// A pattern is read through -[CHHapticPattern exportDictionaryAndReturnError:] (its AHAP
// form), so every way of making one (events, curves, a dictionary, a file) is covered.
// A 100 Hz timer on a private queue samples every playing pattern (SCHapticSample), mixes
// them into the two motors and hands the result to the Bluetooth link, which repeats it to
// the controller as long as it is non-zero.

#import "SCHaptics.h"

#import <CoreHaptics/CoreHaptics.h>
#import <GameController/GameController.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdatomic.h>

#import "SCBLE.h"
#import "SCConfig.h"
#import "SCLog.h"
#import "SCMath.h"
#include "SCOptions.h"

static const double kTickSeconds = 0.01;

// Any thread: the floating menu changes them while the game runs.
static _Atomic(bool) gEnabled = true;
static _Atomic(double) gStrength = 1.0;

static dispatch_queue_t gQueue;          // all player state lives here
static dispatch_source_t gTimer;         // gQueue
static NSMutableSet *gPlaying;           // gQueue: SCHapticPlayer objects that are playing or scheduled
static _Atomic uint32_t gLastLeftMilli, gLastRightMilli;     // for tests and the status line
static _Atomic uint64_t gPatternsPlayed, gEnginesMade;
static double gSentLeft = -1, gSentRight = -1;               // gQueue
static int gChangesLogged;                                    // gQueue

@class SCHapticEngine;

#pragma mark - Reading a pattern

static double number(id value, double fallback) {
    return [value isKindOfClass:[NSNumber class]] || [value isKindOfClass:[NSString class]] ? [value doubleValue] : fallback;
}

// A step of a control parameter at `time`: the value before it holds until just before.
static void addStep(NSMutableData *points, double time, double value, double fallback) {
    int count = (int)(points.length / sizeof(SCHapticPoint));
    SCHapticPoint *p = points.mutableBytes;
    double before = fallback;
    for (int i = 0; i < count; i++) if (p[i].time <= time) before = p[i].value;
    SCHapticPoint pair[2] = { { time - 1e-6, before }, { time, value } };
    [points appendBytes:pair length:sizeof(pair)];
}

static NSComparisonResult comparePoints(const SCHapticPoint *a, const SCHapticPoint *b) {
    return a->time < b->time ? NSOrderedAscending : (a->time > b->time ? NSOrderedDescending : NSOrderedSame);
}

static void sortPoints(NSMutableData *points) {
    qsort_b(points.mutableBytes, points.length / sizeof(SCHapticPoint), sizeof(SCHapticPoint), ^int(const void *a, const void *b) {
        return (int)comparePoints(a, b);
    });
}

// The AHAP dictionary of a pattern, reduced to events and the two control curves.
static void readPatternDictionary(NSDictionary *dictionary, NSMutableData *events, NSMutableData *intensity, NSMutableData *sharpness) {
    NSArray *entries = [dictionary[@"Pattern"] isKindOfClass:[NSArray class]] ? dictionary[@"Pattern"] : @[];
    for (NSDictionary *entry in entries) {
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *event = entry[@"Event"], *parameter = entry[@"Parameter"], *curve = entry[@"ParameterCurve"];
        if ([event isKindOfClass:[NSDictionary class]]) {
            NSString *type = event[@"EventType"];
            BOOL transient = [type isEqual:@"HapticTransient"], continuous = [type isEqual:@"HapticContinuous"];
            if (!transient && !continuous) continue;                     // audio events are not for motors
            SCHapticEvent e = { number(event[@"Time"], 0), transient ? SC_HAPTIC_TRANSIENT_SECONDS : number(event[@"EventDuration"], 0),
                                1.0, 0.5 };                               // CoreHaptics' defaults
            for (NSDictionary *p in [event[@"EventParameters"] isKindOfClass:[NSArray class]] ? event[@"EventParameters"] : @[]) {
                if (![p isKindOfClass:[NSDictionary class]]) continue;
                if ([p[@"ParameterID"] isEqual:@"HapticIntensity"]) e.intensity = number(p[@"ParameterValue"], 1.0);
                if ([p[@"ParameterID"] isEqual:@"HapticSharpness"]) e.sharpness = number(p[@"ParameterValue"], 0.5);
            }
            if (e.duration > 0) [events appendBytes:&e length:sizeof(e)];
        } else if ([parameter isKindOfClass:[NSDictionary class]]) {
            NSString *pid = parameter[@"ParameterID"];
            if ([pid isEqual:@"HapticIntensityControl"]) addStep(intensity, number(parameter[@"Time"], 0), number(parameter[@"ParameterValue"], 1), 1.0);
            if ([pid isEqual:@"HapticSharpnessControl"]) addStep(sharpness, number(parameter[@"Time"], 0), number(parameter[@"ParameterValue"], 0), 0.0);
        } else if ([curve isKindOfClass:[NSDictionary class]]) {
            NSString *pid = curve[@"ParameterID"];
            NSMutableData *target = [pid isEqual:@"HapticIntensityControl"] ? intensity : [pid isEqual:@"HapticSharpnessControl"] ? sharpness : nil;
            double start = number(curve[@"Time"], 0);
            for (NSDictionary *point in [curve[@"ParameterCurveControlPoints"] isKindOfClass:[NSArray class]] ? curve[@"ParameterCurveControlPoints"] : @[]) {
                if (![point isKindOfClass:[NSDictionary class]]) continue;
                SCHapticPoint p = { start + number(point[@"Time"], 0), number(point[@"ParameterValue"], 0) };
                [target appendBytes:&p length:sizeof(p)];
            }
        }
    }
    sortPoints(intensity);
    sortPoints(sharpness);
}

#pragma mark - Player

@interface SCHapticPlayer : NSObject <CHHapticAdvancedPatternPlayer>
- (instancetype)initWithDictionary:(NSDictionary *)dictionary engine:(SCHapticEngine *)engine;
- (BOOL)sampleAt:(double)now left:(double *)left right:(double *)right;     // NO when finished
- (void)finishCompleting:(BOOL)complete;
@property (nonatomic, readonly) BOOL finished;
@property (nonatomic, readonly, weak) SCHapticEngine *engine;
@end

@interface SCHapticEngine : NSObject
- (instancetype)initWithLocality:(NSString *)locality;
@property (nonatomic, readonly) NSString *locality;
- (void)playerFinished:(nullable SCHapticPlayer *)player;
// The CHHapticEngine surface. The properties are kept but have no effect.
@property (readonly) NSTimeInterval currentTime;
@property (readwrite, atomic, copy) CHHapticEngineStoppedHandler stoppedHandler;
@property (readwrite, atomic, copy) CHHapticEngineResetHandler resetHandler;
@property (readwrite, nonatomic) BOOL playsHapticsOnly, playsAudioOnly, isMutedForAudio, isMutedForHaptics;
@property (nonatomic, getter=isAutoShutdownEnabled) BOOL autoShutdownEnabled;
@end

static void ensureTimer(void);

@implementation SCHapticPlayer {
    NSData *_events, *_intensity, *_sharpness;
    double _duration;
    // gQueue:
    double _startHost;          // host time of pattern time 0 (playing)
    double _pausedAt;           // pattern time while paused, or -1
    double _stopAtHost;         // a scheduled stop, or 0
    double _intensityControl, _sharpnessControl;     // from sendParameters
    BOOL _scheduled;
}
@synthesize engine = _engine;
@synthesize isMuted = _isMuted, loopEnabled = _loopEnabled, loopEnd = _loopEnd, playbackRate = _playbackRate,
            completionHandler = _completionHandler;

- (instancetype)initWithDictionary:(NSDictionary *)dictionary engine:(SCHapticEngine *)engine {
    if ((self = [super init])) {
        _engine = engine;
        NSMutableData *events = [NSMutableData data], *intensity = [NSMutableData data], *sharpness = [NSMutableData data];
        readPatternDictionary(dictionary, events, intensity, sharpness);
        _events = events; _intensity = intensity; _sharpness = sharpness;
        _duration = SCHapticPatternDuration(events.bytes, (int)(events.length / sizeof(SCHapticEvent)));
        _pausedAt = -1;
        _intensityControl = 1.0;
        _playbackRate = 1.0f;
    }
    return self;
}

- (BOOL)finished { return !_scheduled; }

// Times in CoreHaptics are on the engine's clock (SCUptime here); 0 means now.
static double whenFrom(NSTimeInterval time) {
    double now = SCUptime();
    return time > now ? time : now;
}

- (BOOL)startAtTime:(NSTimeInterval)time error:(NSError **)outError {
    double at = whenFrom(time);
    dispatch_sync(gQueue, ^{
        self->_startHost = at;
        self->_pausedAt = -1;
        self->_stopAtHost = 0;
        self->_scheduled = YES;
        [gPlaying addObject:self];
        atomic_fetch_add(&gPatternsPlayed, 1);
        ensureTimer();
    });
    return YES;
}

- (BOOL)stopAtTime:(NSTimeInterval)time error:(NSError **)outError {
    double at = whenFrom(time);
    dispatch_sync(gQueue, ^{ self->_stopAtHost = at; ensureTimer(); });
    return YES;
}

- (BOOL)cancelAndReturnError:(NSError **)outError {
    dispatch_sync(gQueue, ^{ [self finishCompleting:NO]; });
    return YES;
}

- (BOOL)pauseAtTime:(NSTimeInterval)time error:(NSError **)outError {
    dispatch_sync(gQueue, ^{
        if (self->_scheduled && self->_pausedAt < 0) self->_pausedAt = [self patternTimeAt:whenFrom(time)];
    });
    return YES;
}

- (BOOL)resumeAtTime:(NSTimeInterval)time error:(NSError **)outError {
    double at = whenFrom(time);
    dispatch_sync(gQueue, ^{
        if (self->_pausedAt >= 0) {
            self->_startHost = at - self->_pausedAt / fmax(self->_playbackRate, 0.01);
            self->_pausedAt = -1;
            ensureTimer();
        }
    });
    return YES;
}

- (BOOL)seekToOffset:(NSTimeInterval)offsetTime error:(NSError **)outError {
    dispatch_sync(gQueue, ^{
        if (self->_pausedAt >= 0) self->_pausedAt = offsetTime;
        else self->_startHost = SCUptime() - offsetTime / fmax(self->_playbackRate, 0.01);
    });
    return YES;
}

- (BOOL)sendParameters:(NSArray<CHHapticDynamicParameter *> *)parameters atTime:(NSTimeInterval)time error:(NSError **)outError {
    double delay = whenFrom(time) - SCUptime();
    void (^apply)(void) = ^{
        for (CHHapticDynamicParameter *p in parameters) {
            if (![p isKindOfClass:[CHHapticDynamicParameter class]]) continue;
            if ([p.parameterID isEqual:CHHapticDynamicParameterIDHapticIntensityControl]) self->_intensityControl = p.value;
            if ([p.parameterID isEqual:CHHapticDynamicParameterIDHapticSharpnessControl]) self->_sharpnessControl = p.value;
        }
    };
    if (delay > 0.001) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), gQueue, apply);
    else dispatch_sync(gQueue, apply);
    return YES;
}

- (BOOL)scheduleParameterCurve:(CHHapticParameterCurve *)parameterCurve atTime:(NSTimeInterval)time error:(NSError **)outError {
    // Rarely used for controller rumble; taken as a sequence of sendParameters.
    double base = whenFrom(time);
    for (CHHapticParameterCurveControlPoint *point in parameterCurve.controlPoints) {
        CHHapticDynamicParameter *p = [[CHHapticDynamicParameter alloc] initWithParameterID:parameterCurve.parameterID
                                                                                      value:point.value relativeTime:0];
        [self sendParameters:@[p] atTime:base + parameterCurve.relativeTime + point.relativeTime error:nil];
    }
    return YES;
}

- (double)patternTimeAt:(double)now {
    if (_pausedAt >= 0) return _pausedAt;
    return (now - _startHost) * fmax(_playbackRate, 0.01);
}

// gQueue.
- (void)finishCompleting:(BOOL)complete {
    if (!_scheduled) return;
    _scheduled = NO;
    [gPlaying removeObject:self];
    CHHapticAdvancedPatternPlayerCompletionHandler handler = _completionHandler;
    if (handler) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ handler(nil); });
    [_engine playerFinished:self];
}

// gQueue. The two motor levels this player asks for now.
- (BOOL)sampleAt:(double)now left:(double *)left right:(double *)right {
    *left = *right = 0;
    if (!_scheduled) return NO;
    if (_stopAtHost > 0 && now >= _stopAtHost) { [self finishCompleting:YES]; return NO; }
    if (now < _startHost && _pausedAt < 0) return YES;                     // not started yet
    double t = [self patternTimeAt:now];
    double end = _loopEnabled ? (_loopEnd > 0 ? _loopEnd : _duration) : _duration;
    if (_loopEnabled && end > 0) t = fmod(t, end);
    else if (t >= _duration && _pausedAt < 0) { [self finishCompleting:YES]; return NO; }
    if (_pausedAt >= 0 || _isMuted) return YES;
    double intensity, sharpness;
    SCHapticSample(_events.bytes, (int)(_events.length / sizeof(SCHapticEvent)),
                   _intensity.bytes, (int)(_intensity.length / sizeof(SCHapticPoint)),
                   _sharpness.bytes, (int)(_sharpness.length / sizeof(SCHapticPoint)), t, &intensity, &sharpness);
    intensity *= fmin(fmax(_intensityControl, 0.0), 1.0);
    sharpness = fmin(fmax(sharpness + _sharpnessControl, 0.0), 1.0);
    SCHapticMotors(intensity, sharpness, left, right);
    NSString *locality = _engine.locality;
    if ([locality isEqual:GCHapticsLocalityLeftHandle]) *right = 0;
    else if ([locality isEqual:GCHapticsLocalityRightHandle]) *left = 0;
    return YES;
}

@end

#pragma mark - Engine

@implementation SCHapticEngine {
    NSString *_locality;
    NSMutableArray *_finishedHandlers;     // gQueue
}
@synthesize locality = _locality;

- (instancetype)initWithLocality:(NSString *)locality {
    if ((self = [super init])) {
        _locality = [locality copy] ?: GCHapticsLocalityDefault;
        _finishedHandlers = [NSMutableArray array];
        _autoShutdownEnabled = NO;
        atomic_fetch_add(&gEnginesMade, 1);
    }
    return self;
}

- (NSTimeInterval)currentTime { return SCUptime(); }

- (BOOL)startAndReturnError:(NSError **)outError { return YES; }
- (void)startWithCompletionHandler:(CHHapticCompletionHandler)completionHandler {
    if (completionHandler) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ completionHandler(nil); });
}
- (void)stopWithCompletionHandler:(CHHapticCompletionHandler)completionHandler {
    dispatch_sync(gQueue, ^{
        for (SCHapticPlayer *player in [gPlaying allObjects]) {
            if (player.engine == self) [player finishCompleting:NO];
        }
    });
    if (completionHandler) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ completionHandler(nil); });
}

- (void)notifyWhenPlayersFinished:(CHHapticEngineFinishedHandler)finishedHandler {
    if (!finishedHandler) return;
    dispatch_async(gQueue, ^{
        [self->_finishedHandlers addObject:[finishedHandler copy]];
        [self playerFinished:nil];
    });
}

// gQueue.
- (void)playerFinished:(SCHapticPlayer *)player {
    for (SCHapticPlayer *other in gPlaying) if (other.engine == self) return;
    NSArray *handlers = [_finishedHandlers copy];
    [_finishedHandlers removeAllObjects];
    for (CHHapticEngineFinishedHandler handler in handlers) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ (void)handler(nil); });
    }
}

- (id<CHHapticPatternPlayer>)createPlayerWithPattern:(CHHapticPattern *)pattern error:(NSError **)outError {
    return [self createAdvancedPlayerWithPattern:pattern error:outError];
}

- (id<CHHapticAdvancedPatternPlayer>)createAdvancedPlayerWithPattern:(CHHapticPattern *)pattern error:(NSError **)outError {
    NSDictionary *dictionary = [pattern respondsToSelector:@selector(exportDictionaryAndReturnError:)]
        ? [pattern exportDictionaryAndReturnError:nil] : nil;
    if (!dictionary) {
        SCLogOnce(@"haptics.export", @"haptics: a pattern could not be read (exportDictionary failed); it plays as nothing");
        dictionary = @{};
    }
    return [[SCHapticPlayer alloc] initWithDictionary:dictionary engine:self];
}

- (BOOL)playPatternFromDictionary:(NSDictionary *)dictionary {
    SCHapticPlayer *player = [[SCHapticPlayer alloc] initWithDictionary:dictionary engine:self];
    return [player startAtTime:0 error:nil];
}

- (BOOL)playPatternFromURL:(NSURL *)fileURL error:(NSError **)outError {
    NSData *data = [NSData dataWithContentsOfURL:fileURL];
    return data ? [self playPatternFromData:data error:outError] : NO;
}

- (BOOL)playPatternFromData:(NSData *)data error:(NSError **)outError {
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [json isKindOfClass:[NSDictionary class]] && [self playPatternFromDictionary:json];
}

- (CHHapticAudioResourceID)registerAudioResource:(NSURL *)resourceURL options:(NSDictionary *)options error:(NSError **)outError {
    return 0;       // no audio on a controller
}
- (BOOL)unregisterAudioResource:(CHHapticAudioResourceID)resourceID error:(NSError **)outError { return YES; }

// Anything else a CHHapticEngine answers is answered with nothing rather than a crash.
- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
    return [super methodSignatureForSelector:selector] ?: [CHHapticEngine instanceMethodSignatureForSelector:selector];
}
- (void)forwardInvocation:(NSInvocation *)invocation {
    SCLogOnce([@"haptics.unknown." stringByAppendingString:NSStringFromSelector(invocation.selector)],
              @"haptics: the game called -[CHHapticEngine %@], which this stand-in does not do; ignored", NSStringFromSelector(invocation.selector));
    NSUInteger length = invocation.methodSignature.methodReturnLength;
    if (length) {
        void *zero = calloc(1, length);
        [invocation setReturnValue:zero];
        free(zero);
    }
}
- (BOOL)isKindOfClass:(Class)cls { return cls == [CHHapticEngine class] || [super isKindOfClass:cls]; }

@end

#pragma mark - Device haptics

@interface SCDeviceHaptics : GCDeviceHaptics
@end

@implementation SCDeviceHaptics
- (NSSet<GCHapticsLocality> *)supportedLocalities {
    return [NSSet setWithObjects:GCHapticsLocalityDefault, GCHapticsLocalityAll, GCHapticsLocalityHandles,
                                 GCHapticsLocalityLeftHandle, GCHapticsLocalityRightHandle, nil];
}
- (CHHapticEngine *)createEngineWithLocality:(GCHapticsLocality)locality {
    if (![[self supportedLocalities] containsObject:locality]) {
        SCLogOnce([@"haptics.locality." stringByAppendingString:locality ?: @"nil"],
                  @"haptics: the game asked for an engine for '%@', which a Steam Controller does not have; none given", locality);
        return nil;
    }
    SCLogOnce([@"haptics.engine." stringByAppendingString:locality], @"haptics: the game made a rumble engine for '%@'", locality);
    // Not a CHHapticEngine, but answers everything a game asks of one (and says it is one).
    return (CHHapticEngine *)[[SCHapticEngine alloc] initWithLocality:locality];
}
@end

#pragma mark - Mixing

static void sendLevels(double left, double right) {
    double strength = atomic_load(&gEnabled) ? atomic_load(&gStrength) : 0.0;
    left = fmin(fmax(left * strength, 0.0), 1.0);
    right = fmin(fmax(right * strength, 0.0), 1.0);
    if (fabs(left - gSentLeft) < 0.005 && fabs(right - gSentRight) < 0.005) return;
    gSentLeft = left; gSentRight = right;
    atomic_store(&gLastLeftMilli, (uint32_t)lround(left * 1000));
    atomic_store(&gLastRightMilli, (uint32_t)lround(right * 1000));
    if (gChangesLogged < 20) {
        gChangesLogged++;
        SCLog(@"haptics: rumble left %.2f right %.2f", left, right);
    } else {
        SCLogEvery(@"haptics.levels", 5.0, @"haptics: rumble left %.2f right %.2f", left, right);
    }
    SCBLESetRumble((uint16_t)lround(left * 65535), (uint16_t)lround(right * 65535));
}

static void tick(void) {
    double now = SCUptime(), left = 0, right = 0;
    for (SCHapticPlayer *player in [gPlaying allObjects]) {
        double l, r;
        if ([player sampleAt:now left:&l right:&r]) { left = fmax(left, l); right = fmax(right, r); }
    }
    sendLevels(left, right);
    if (gPlaying.count == 0 && gTimer) {
        dispatch_source_cancel(gTimer);
        gTimer = nil;
    }
}

// gQueue.
static void ensureTimer(void) {
    if (gTimer) return;
    gTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gQueue);
    dispatch_source_set_timer(gTimer, DISPATCH_TIME_NOW, (uint64_t)(kTickSeconds * NSEC_PER_SEC), NSEC_PER_MSEC);
    dispatch_source_set_event_handler(gTimer, ^{ tick(); });
    dispatch_resume(gTimer);
}

#pragma mark - C interface

void SCHapticsReloadSettings(void) {
    static const double limits[] = { SC_RUMBLE_STRENGTH_LIMITS };
    double strength = SCConfigDouble(@"rumbleStrength", 1.0);
    if (!(strength >= limits[0] && strength <= limits[1])) {
        SCLogOnce(@"haptics.strength", @"haptics: config rumbleStrength = %g is outside %g..%g; using 1", strength, limits[0], limits[1]);
        strength = 1.0;
    }
    atomic_store(&gStrength, strength);
    atomic_store(&gEnabled, SCConfigBool(@"rumble", YES));
}

void SCHapticsInit(void) {
    SCHapticsReloadSettings();
    gQueue = dispatch_queue_create("dev.sctweak.haptics", DISPATCH_QUEUE_SERIAL);
    gPlaying = [NSMutableSet set];
    SCLog(@"haptics: game rumble %@", atomic_load(&gEnabled) ? [NSString stringWithFormat:@"on, strength %.2f", atomic_load(&gStrength)] : @"off (rumble = 0)");
}

id SCHapticsDeviceHaptics(void) {
    if (!atomic_load(&gEnabled) || !gQueue) return nil;
    static id haptics;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // GCDeviceHaptics has no public initialiser; NSObject's is all it needs here.
        haptics = ((id (*)(id, SEL))objc_msgSend)([SCDeviceHaptics alloc], @selector(init));
        SCLog(@"haptics: the game asked the controller for its haptics");
    });
    return haptics;
}

void SCHapticsStopAll(void) {
    if (!gQueue) return;
    dispatch_async(gQueue, ^{
        for (SCHapticPlayer *player in [gPlaying allObjects]) [player finishCompleting:NO];
        sendLevels(0, 0);
    });
}

NSString *SCHapticsStatusLine(void) {
    return [NSString stringWithFormat:@"haptics %@ engines=%llu patterns=%llu level=%.2f/%.2f", atomic_load(&gEnabled) ? @"on" : @"off",
            (unsigned long long)atomic_load(&gEnginesMade), (unsigned long long)atomic_load(&gPatternsPlayed),
            atomic_load(&gLastLeftMilli) / 1000.0, atomic_load(&gLastRightMilli) / 1000.0];
}

void SCHapticsLastLevels(double *left, double *right) {
    *left = atomic_load(&gLastLeftMilli) / 1000.0;
    *right = atomic_load(&gLastRightMilli) / 1000.0;
}
