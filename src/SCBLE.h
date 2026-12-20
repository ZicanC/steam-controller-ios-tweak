// SCBLE — the Bluetooth LE link to the controller (CoreBluetooth central).
//
// Finds the controller (already connected at system level, remembered, or advertising),
// subscribes to its input characteristics, and keeps lizard mode off and the IMU on.
// Reports arrive on a private serial queue and are handed straight to SCCore.

#import <Foundation/Foundation.h>
#include "SCProtocol.h"

NS_ASSUME_NONNULL_BEGIN

// Creates the central manager and starts looking for the controller. Call on the main
// thread, after the app finished launching (never from the dylib constructor).
void SCBLEStart(void);

// Asks for the maintenance message (lizard off + IMU on) to be re-sent now. SCCore calls
// this when reports keep coming but the IMU timestamp has stopped. Rate-limited inside.
// Any thread.
void SCBLERequestMaintenance(void);

// Sets rumble strength (0 = off): `lowFrequency` is the left (heavy) motor, `highFrequency`
// the right one, as SDL maps them. The link re-sends it while non-zero. Any thread.
void SCBLESetRumble(uint16_t lowFrequency, uint16_t highFrequency);

// One trackpad haptic pulse (or `repeat` of them, `offMicros` apart). Dropped when the link
// is not ready or the controller has no pulse characteristic. Any thread.
void SCBLEPadPulse(SCPadSide pad, uint16_t onMicros, uint16_t offMicros, uint16_t repeat);

// One-line link summary for the periodic log line. Any thread.
NSString *SCBLEStatusLine(void);

NS_ASSUME_NONNULL_END
