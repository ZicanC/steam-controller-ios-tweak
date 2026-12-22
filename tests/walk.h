// walk — what the two simulator tests in EditorWalk.dylib share. See editor_walk.m.

#import <UIKit/UIKit.h>

// The tests run on a queue of their own and touch UIKit through this.
void onMain(dispatch_block_t block);
// Lets UIKit finish what it has begun.
void settle(void);

void problem(NSString *path, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
void passed(NSString *text);

// overlay_walk.m: the floating menu, in the test app with the tweak.
void walkOverlay(void);
