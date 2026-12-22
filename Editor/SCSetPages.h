// SCSetPages — the pages about action sets and layers: which there are, what belongs to one,
// and picking the buttons that change between them.

#import "SCEditor.h"

NS_ASSUME_NONNULL_BEGIN

// All sets with their layers. A tap chooses the one to edit and goes back to the first page.
@interface SCSetsPage : SCEditorPage
- (instancetype)initWithEditor:(SCEditor *)editor;
@end

// One of them: its name, the buttons that turn it on, what it presses by itself.
@interface SCSetPage : SCEditorPage
- (instancetype)initWithEditor:(SCEditor *)editor place:(SCPlace)place;
@end

@interface SCLayerPage : SCEditorPage
- (instancetype)initWithEditor:(SCEditor *)editor place:(SCPlace)place;
@end

// Picks among what can be held down on the controller (SCHoldInput).
@interface SCControlsPage : SCEditorPage
// One of those that are `allowed`; SCInputCount: none is chosen yet. What comes after that,
// be it only that the page goes away, is up to `chosen`.
- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title selected:(SCInput)selected
                       allowed:(BOOL (^)(SCInput input))allowed chosen:(void (^)(SCControlsPage *page, SCInput input))chosen;
// Any number of them: SCHoldMask.
- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title mask:(int)mask changed:(void (^)(int mask))changed;
@end

// Picks a set to change to, or a layer to turn on or off. What comes after that is up to `picked`.
@interface SCSwitchesPage : SCEditorPage
- (instancetype)initWithEditor:(SCEditor *)editor chosen:(BOOL (^)(SCTarget target))chosen picked:(void (^)(SCSwitchesPage *page, SCTarget target))picked;
@end

extern NSString *const SCSetSymbol, *const SCLayerSymbol;

// "2 个动作集，1 个动作层", or nil while there is only the one set.
NSString *_Nullable SCSetsText(const SCProfile *profile);
// "L4、R4": the controls that turn a layer on while they are held, or nil.
NSString *_Nullable SCLayerHolders(SCTweakSettings *settings, SCPlace place);
// When the layer is on, and what it leaves as it is, in two sentences.
NSString *SCLayerSummary(SCTweakSettings *settings, SCPlace place);

NS_ASSUME_NONNULL_END
