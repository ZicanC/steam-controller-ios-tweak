// SCSurfaceView — see SCSurfaceView.h.

#import "SCSurfaceView.h"

#import "SCLanguage.h"

static const double kFull = 32767.0;

static BOOL isPad(SCSource s) { return s == SCSourceLeftPad || s == SCSourceRightPad; }
static BOOL isTrigger(SCSource s) { return s == SCSourceLeftTrigger || s == SCSourceRightTrigger; }

@implementation SCSurfaceView {
    SCSource _source;
    BOOL (^_controls)(SCRawState *);
    SCBehavior _behavior;
    int32_t _values[SCSettingCount];
    double _stickDeadZone;
    CADisplayLink *_link;
    BOOL _hasDot, _touching;
    double _x, _y;          // -1..1, +y up; a trigger: _x is 0..1
}

- (instancetype)initWithSource:(SCSource)source controls:(BOOL (^)(SCRawState *))controls {
    if ((self = [super initWithFrame:CGRectMake(0, 0, 200, 200)])) {
        _source = source;
        _controls = [controls copy];
        self.backgroundColor = [UIColor clearColor];
        self.contentMode = UIViewContentModeRedraw;
        self.isAccessibilityElement = YES;
        self.accessibilityLabel = isTrigger(source) ? SCText(@"扳机行程示意图", @"Picture of the trigger's range") : SCText(@"范围示意图", @"Picture of the ranges");
    }
    return self;
}

+ (CGFloat)heightForSource:(SCSource)source layout:(const SCLayout *)layout {
    if (source == SCSourceDpad || source == SCSourceButtons || source == SCSourceGyro) return 0;
    switch (layout->behavior[source]) {
        case SCBehaviorTrigger: return 56;
        case SCBehaviorAsJoystick: return layout->values[source][SCSetEdgeSpin] > 0 ? 180 : 0;
        case SCBehaviorJoystick: case SCBehaviorDirectionalPad: case SCBehaviorButtonPad:
        case SCBehaviorWheel: case SCBehaviorFlickStick: case SCBehaviorSwipe: return 180;
        default: return 0;
    }
}

- (void)showLayout:(const SCLayout *)layout stickDeadZone:(double)stickDeadZone {
    _behavior = (SCBehavior)layout->behavior[_source];
    memcpy(_values, layout->values[_source], sizeof(_values));
    _stickDeadZone = stickDeadZone;
    [self setNeedsDisplay];
}

#pragma mark - The moving part

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [_link invalidate];
    _link = nil;
    // The link keeps its target alive, and is given up when the view leaves its window.
    if (!self.window || !_controls) return;
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(look)];
    _link.preferredFramesPerSecond = 30;
    [_link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

- (void)look {
    SCRawState state;
    BOOL has = _controls && _controls(&state), touching = YES;
    double x = 0, y = 0;
    if (has) {
        switch (_source) {
            case SCSourceLeftStick:    x = state.lx / kFull; y = state.ly / kFull; break;
            case SCSourceRightStick:   x = state.rx / kFull; y = state.ry / kFull; break;
            case SCSourceLeftPad:      x = state.lpadX / kFull; y = state.lpadY / kFull; touching = (state.buttons & SC_BTN_LPAD_TOUCH) != 0; break;
            case SCSourceRightPad:     x = state.rpadX / kFull; y = state.rpadY / kFull; touching = (state.buttons & SC_BTN_RPAD_TOUCH) != 0; break;
            case SCSourceLeftTrigger:  x = state.trigL / kFull; break;
            case SCSourceRightTrigger: x = state.trigR / kFull; break;
            default: has = NO; break;
        }
    }
    if (has == _hasDot && touching == _touching && x == _x && y == _y) return;
    _hasDot = has;
    _touching = touching;
    _x = x;
    _y = y;
    [self setNeedsDisplay];
}

#pragma mark - Drawing

static UIBezierPath *circle(CGPoint center, CGFloat radius) {
    return [UIBezierPath bezierPathWithOvalInRect:CGRectMake(center.x - radius, center.y - radius, 2 * radius, 2 * radius)];
}

static void dashed(UIBezierPath *path, UIColor *color) {
    CGFloat pattern[] = { 4, 4 };
    [path setLineDash:pattern count:2 phase:0];
    path.lineWidth = 1.5;
    [color setStroke];
    [path stroke];
}

- (void)drawRect:(CGRect)rect {
    if (isTrigger(_source)) { [self drawTrigger]; return; }
    CGFloat half = MIN(self.bounds.size.width, self.bounds.size.height) / 2 - 4;
    CGPoint center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    CGRect square = CGRectMake(center.x - half, center.y - half, 2 * half, 2 * half);
    UIBezierPath *edge = isPad(_source) ? [UIBezierPath bezierPathWithRoundedRect:square cornerRadius:half * 0.22] : circle(center, half);
    [[UIColor tertiarySystemFillColor] setFill];
    [edge fill];

    CGContextRef context = UIGraphicsGetCurrentContext();
    CGContextSaveGState(context);
    [edge addClip];
    UIColor *active = [self.tintColor colorWithAlphaComponent:0.28], *dead = [[UIColor systemRedColor] colorWithAlphaComponent:0.35];
    if (_behavior == SCBehaviorDirectionalPad) [self drawDirectionsAt:center half:half active:active];
    if (_behavior == SCBehaviorButtonPad) {
        static const int place[4][2] = { { 0, -1 }, { 0, 1 }, { -1, 0 }, { 1, 0 } };
        [active setFill];
        for (int i = 0; i < 4; i++) {
            CGFloat distance = (CGFloat)(_values[SCSetButtonDistance] / kFull) * half;
            [circle(CGPointMake(center.x + place[i][0] * distance, center.y + place[i][1] * distance), (CGFloat)(_values[SCSetButtonRadius] / kFull) * half) fill];
        }
    }
    if (_behavior == SCBehaviorJoystick) [self drawDeadZoneAt:center half:half active:active dead:dead];
    if (_behavior == SCBehaviorWheel) [self drawNotchesAt:center half:half active:active];
    if (_behavior == SCBehaviorFlickStick) [self drawFlickAt:center half:half active:active];
    if (_behavior == SCBehaviorSwipe) [self drawSwipesAt:center half:half];
    BOOL edgeSpin = _behavior == SCBehaviorAsJoystick && _values[SCSetEdgeSpin] > 0;
    if (edgeSpin || _behavior == SCBehaviorDirectionalPad || _behavior == SCBehaviorJoystick) {
        dashed(circle(center, (CGFloat)(_values[edgeSpin ? SCSetEdgeRadius : SCSetRingRadius] / kFull) * half), [UIColor systemOrangeColor]);
    }
    CGContextRestoreGState(context);

    [[UIColor separatorColor] setStroke];
    edge.lineWidth = 1;
    [edge stroke];
    if (_hasDot) {
        [(_touching ? [UIColor labelColor] : [UIColor tertiaryLabelColor]) setFill];
        double limit = isPad(_source) ? 1.0 : MAX(1.0, hypot(_x, _y));
        [circle(CGPointMake(center.x + (CGFloat)(_x / limit) * half, center.y - (CGFloat)(_y / limit) * half), 6) fill];
    }
}

// A wedge per direction. Where two overlap, both are pressed, and it is darker by itself.
- (void)drawDirectionsAt:(CGPoint)center half:(CGFloat)half active:(UIColor *)active {
    double reach = _values[SCSetOverlap] * M_PI / 32768.0;      // half the angle of a direction
    if (_values[SCSetDpadLayout] == SCDpadNoOverlap) reach = M_PI_4;
    if (_values[SCSetDpadLayout] == SCDpadAnalog) reach = 67.5 * M_PI / 180;
    if (_values[SCSetDpadLayout] == SCDpadCrossGate) reach = 55 * M_PI / 180;
    [active setFill];
    for (int d = 0; d < 4; d++) {
        double middle = d * M_PI_2;
        UIBezierPath *wedge = [UIBezierPath bezierPath];
        [wedge moveToPoint:center];
        [wedge addArcWithCenter:center radius:half * 1.5 startAngle:(CGFloat)(middle - reach) endAngle:(CGFloat)(middle + reach) clockwise:YES];
        [wedge closePath];
        [wedge fill];
    }
    [[UIColor secondarySystemGroupedBackgroundColor] setFill];
    [circle(center, (CGFloat)(_values[SCSetDeadZone] / kFull) * half) fill];
}

static CGPoint around(CGPoint center, double degrees, CGFloat distance) {      // clockwise from the top
    return CGPointMake(center.x + (CGFloat)sin(degrees * M_PI / 180) * distance, center.y - (CGFloat)cos(degrees * M_PI / 180) * distance);
}

// A line for every notch, as far apart as the thumb has to go for it. Where the first one is
// depends on where the thumb lands; only the distance is meant.
- (void)drawNotchesAt:(CGPoint)center half:(CGFloat)half active:(UIColor *)active {
    int motion = isPad(_source) ? _values[SCSetWheelMotion] : SCWheelCircular;
    double step = MAX(_values[SCSetWheelStep], 1);
    UIBezierPath *lines = [UIBezierPath bezierPath];
    [active setFill];
    UIRectFillUsingBlendMode(CGRectMake(center.x - half, center.y - half, 2 * half, 2 * half), kCGBlendModeNormal);
    if (motion == SCWheelCircular) {
        for (double at = 0; at < 360 - step / 2; at += step) {
            [lines moveToPoint:center];
            [lines addLineToPoint:around(center, at, half * 1.5)];
        }
    } else {
        CGFloat distance = (CGFloat)(step / SC_WHEEL_TRAVEL) * half;
        for (CGFloat at = 0; at < half; at += distance) {
            for (int side = at > 0 ? -1 : 1; side <= 1; side += 2) {
                CGFloat x = motion == SCWheelHorizontal ? side * at : half, y = motion == SCWheelHorizontal ? half : side * at;
                [lines moveToPoint:CGPointMake(center.x + (motion == SCWheelHorizontal ? x : -x), center.y + (motion == SCWheelHorizontal ? -y : y))];
                [lines addLineToPoint:CGPointMake(center.x + x, center.y + y)];
            }
        }
    }
    lines.lineWidth = 1.5;
    [self.tintColor setStroke];
    [lines stroke];
    if (motion != SCWheelCircular) return;
    [[UIColor secondarySystemGroupedBackgroundColor] setFill];
    [circle(center, (CGFloat)(_values[SCSetDeadZone] / kFull) * half) fill];
}

// Past the ring the view turns; the lines are the directions it can turn to.
- (void)drawFlickAt:(CGPoint)center half:(CGFloat)half active:(UIColor *)active {
    CGFloat radius = (CGFloat)(_values[SCSetFlickRadius] / kFull) * half;
    UIBezierPath *outside = [UIBezierPath bezierPathWithRect:CGRectMake(center.x - half, center.y - half, 2 * half, 2 * half)];
    [outside appendPath:circle(center, radius)];
    outside.usesEvenOddFillRule = YES;
    [active setFill];
    [outside fill];
    int directions = 0;
    switch (_values[SCSetFlickSnap]) {
        case SCFlickSnapEighths:  directions = 8; break;
        case SCFlickSnapSixths:   directions = 6; break;
        case SCFlickSnapQuarters: directions = 4; break;
        case SCFlickSnapHalves:   directions = 2; break;
        case SCFlickForwardOnly:  directions = 1; break;
        default: break;
    }
    UIBezierPath *lines = [UIBezierPath bezierPath];
    for (int i = 0; i < directions; i++) {
        [lines moveToPoint:around(center, i * 360.0 / directions, radius)];
        [lines addLineToPoint:around(center, i * 360.0 / directions, half * 1.5)];
    }
    lines.lineWidth = 2.5;
    [self.tintColor setStroke];
    [lines stroke];
}

// How far a swipe is. It can begin anywhere; here it does in the middle.
- (void)drawSwipesAt:(CGPoint)center half:(CGFloat)half {
    CGFloat distance = (CGFloat)(_values[SCSetSwipeDistance] / kFull) * half, head = MIN(distance * 0.5, 9);
    UIBezierPath *arrows = [UIBezierPath bezierPath];
    for (int way = 0; way < 4; way++) {
        CGPoint tip = around(center, way * 90, distance);
        [arrows moveToPoint:center];
        [arrows addLineToPoint:tip];
        [arrows moveToPoint:around(tip, way * 90 + 145, head)];
        [arrows addLineToPoint:tip];
        [arrows addLineToPoint:around(tip, way * 90 - 145, head)];
    }
    arrows.lineWidth = 2.5;
    arrows.lineCapStyle = kCGLineCapRound;
    arrows.lineJoinStyle = kCGLineJoinRound;
    [self.tintColor setStroke];
    [arrows stroke];
}

- (void)drawDeadZoneAt:(CGPoint)center half:(CGFloat)half active:(UIColor *)active dead:(UIColor *)dead {
    if (isPad(_source) && _values[SCSetFloating]) {
        // The stick is wherever the thumb lands; here, in the middle of where it may.
        [active setFill];
        [circle(center, (CGFloat)(_values[SCSetFloatingRange] / kFull) * half) fill];
        dashed(circle(center, (CGFloat)(_values[SCSetFloatingArea] / kFull) * half), [UIColor secondaryLabelColor]);
        return;
    }
    double inner = 0, outer = 1;
    int shape = SCDeadZoneCircle;
    if (_values[SCSetDeadZoneSource] == SCDeadZoneController) inner = _stickDeadZone;
    if (_values[SCSetDeadZoneSource] == SCDeadZoneCustom) {
        inner = _values[SCSetInnerDeadZone] / 100.0;
        outer = _values[SCSetOuterDeadZone] / 100.0;
        shape = _values[SCSetDeadZoneShape];
    }
    CGFloat in = (CGFloat)inner * half, out = (CGFloat)outer * half;
    [active setFill];
    [dead setStroke];
    if (shape == SCDeadZoneCircle) {
        [circle(center, out) fill];
        [dead setFill];
        [circle(center, in) fill];
        return;
    }
    // Each axis on its own: a band across the whole width in which it reads nothing.
    [[UIBezierPath bezierPathWithRect:CGRectMake(center.x - out, center.y - out, 2 * out, 2 * out)] fill];
    [dead setFill];
    [[UIBezierPath bezierPathWithRect:CGRectMake(center.x - in, center.y - half, 2 * in, 2 * half)] fill];
    [[UIBezierPath bezierPathWithRect:CGRectMake(center.x - half, center.y - in, 2 * half, 2 * in)] fill];
}

- (void)drawTrigger {
    CGRect bar = CGRectMake(1, self.bounds.size.height / 2 - 9, self.bounds.size.width - 2, 18);
    CGFloat (^at)(double) = ^(double raw) { return (CGFloat)(CGRectGetMinX(bar) + raw / kFull * bar.size.width); };
    UIBezierPath *edge = [UIBezierPath bezierPathWithRoundedRect:bar cornerRadius:9];
    [[UIColor tertiarySystemFillColor] setFill];
    [edge fill];
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGContextSaveGState(context);
    [edge addClip];
    if (_values[SCSetTriggerOutput] != SCTriggerOutputOff) {
        CGFloat from = at(_values[SCSetRangeStart]), to = MAX(at(_values[SCSetRangeEnd]), from);
        [[self.tintColor colorWithAlphaComponent:0.28] setFill];
        UIRectFillUsingBlendMode(CGRectMake(from, bar.origin.y, to - from, bar.size.height), kCGBlendModeNormal);
    }
    if (_hasDot) {
        [[UIColor labelColor] setFill];
        UIRectFillUsingBlendMode(CGRectMake(bar.origin.x, bar.origin.y + 6, at(MAX(_x, 0) * kFull) - bar.origin.x, 6), kCGBlendModeNormal);
    }
    CGContextRestoreGState(context);
    // Where the soft pull is.
    [[UIColor systemOrangeColor] setFill];
    UIRectFill(CGRectMake(at(_values[SCSetTriggerThreshold]) - 1, bar.origin.y - 6, 2, bar.size.height + 12));
}

@end
