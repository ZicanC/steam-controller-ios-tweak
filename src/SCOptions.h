// SCOptions — the limits of the numbers outside the layout, least and most.
//
// The tweak and the editor both take them from here. A number the tweak accepts from a file
// has to be one the editor shows and keeps: it writes these settings anew when one of them
// is changed.

#ifndef SC_OPTIONS_H
#define SC_OPTIONS_H

#define SC_STICK_DEAD_ZONE_LIMITS       0.0, 0.9        // stickDeadZone: of the way
#define SC_RUMBLE_STRENGTH_LIMITS       0.0, 2.0        // rumbleStrength
#define SC_PAD_HAPTIC_STRENGTH_LIMITS   0.1, 3.0        // padHapticStrength
#define SC_PAD_TICK_DISTANCE_LIMITS     0.02, 1.0       // padTickDistance: of the pad's half-width
#define SC_GYRO_FULL_SCALE_LIMITS       1.0, 10000.0    // gyroStickFullScale: degrees/second

#endif
