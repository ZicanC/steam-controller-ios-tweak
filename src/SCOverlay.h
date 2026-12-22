// SCOverlay — the floating menu: a small button over the game that opens an editor for the
// layout of the controls. Changes take effect at once and are kept for this app
// (SCConfigSetInGame).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Shows the button, if the settings ask for one. Main thread, after the app has launched.
void SCOverlayStart(void);

// A control of the controller that opens and closes the menu was pressed. Any thread.
void SCOverlayRequested(void);

// The controls changed to another action set, counted from 0. Any thread.
void SCOverlaySetChanged(int set);

// One-line summary for the periodic status line. Any thread.
NSString *SCOverlayStatusLine(void);

NS_ASSUME_NONNULL_END
