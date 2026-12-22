// SCHaptics — game rumble for the fake controller.
//
// On iOS a game rumbles a controller through its `haptics` (GCDeviceHaptics): it asks for a
// CoreHaptics engine and plays CHHapticPatterns on it, or holds a continuous event and
// changes its intensity (what SDL does). The fake controller has no haptics of its own, so
// this module gives it some: an engine that plays the patterns into the controller's two
// rumble motors over Bluetooth (SCBLESetRumble).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Reads the settings (rumble, rumbleStrength). Call once from the constructor.
void SCHapticsInit(void);

// Reads them again: they may change while the game runs. A game that was told at its start
// that the controller cannot rumble will usually not ask again, though. Any thread.
void SCHapticsReloadSettings(void);

// What -[GCController haptics] returns for the fake controller: a GCDeviceHaptics whose
// engines drive the real controller's motors. nil when rumble is switched off.
id _Nullable SCHapticsDeviceHaptics(void);

// The link to the controller went down: stop everything.
void SCHapticsStopAll(void);

// One-line summary for the periodic status line. Any thread.
NSString *SCHapticsStatusLine(void);

// For tests: the motor levels (0..1) last sent.
void SCHapticsLastLevels(double *left, double *right);

NS_ASSUME_NONNULL_END
