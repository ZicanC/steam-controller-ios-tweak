// SCSynthetic — a stand-in for the Bluetooth link that needs no hardware. It produces the
// same raw 45-byte notifications the controller would and feeds them to SCCore, so the
// whole pipeline (parser, mapping, hooks) runs in the simulator.
//
// Selected with the config key `source`:
//   source = ble                 the real link (default)
//   source = synthetic           generated reports; pattern chosen by `synthPattern`
//   source = replay              replays `replayFile`, a raw dump written with `rawDump = 1`

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Starts producing reports on a private queue. Main thread, after launch.
void SCSyntheticStart(void);

NS_ASSUME_NONNULL_END
