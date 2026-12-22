// SCSurfaceView — a picture of a stick, a trackpad or a trigger with the zones its settings
// make: dead zone, directions, buttons, notches, outer ring. With the controller's own state
// at hand it also shows where the stick or the thumb is.

#import <UIKit/UIKit.h>

#import "SCEditorNames.h"
#include "SCLayout.h"
#include "SCProtocol.h"

NS_ASSUME_NONNULL_BEGIN

@interface SCSurfaceView : UIView

// `controls` gives the controller's state before the layout is applied, NO while there is none.
- (instancetype)initWithSource:(SCSource)source controls:(BOOL (^_Nullable)(SCRawState *state))controls;

// Whether there is anything to see for the source as it is set up in `layout`, and how tall
// the picture should be.
+ (CGFloat)heightForSource:(SCSource)source layout:(const SCLayout *)layout;

// Shows the zones of `layout` (copied). `stickDeadZone`: the one all sticks share, 0..0.9.
- (void)showLayout:(const SCLayout *)layout stickDeadZone:(double)stickDeadZone;

@end

NS_ASSUME_NONNULL_END
