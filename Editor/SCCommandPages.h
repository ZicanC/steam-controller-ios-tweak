// SCCommandPages — the pages about what an input does: the picture of a controller to pick a
// button from, the settings of one command, and what the commands do over time.

#import "SCEditor.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SCTargetsMode) {
    SCTargetsReplace,       // the command presses what is picked, and nothing else
    SCTargetsAdd,           // ... and what is picked as well
};

// Picks a button for the command at `index` of `input`; an index past the last one makes a
// new command.
@interface SCTargetsPage : UIViewController
- (instancetype)initWithEditor:(SCEditor *)editor input:(SCInput)input index:(NSInteger)index mode:(SCTargetsMode)mode;
@end

@interface SCCommandPage : SCEditorPage
- (instancetype)initWithEditor:(SCEditor *)editor input:(SCInput)input index:(NSInteger)index;
@end

@interface SCTimingPage : SCEditorPage
- (instancetype)initWithEditor:(SCEditor *)editor input:(SCInput)input;
@end

// The row of a command in a list of inputs, or of an input without one (`index` 0 of none):
// a tap picks a button, the gear opens the command's menu.
SCRow *SCCommandRow(SCEditorPage *page, SCInput input, NSInteger index);
// All rows of an input.
NSArray<SCRow *> *SCInputRows(SCEditorPage *page, SCInput input);

NS_ASSUME_NONNULL_END
