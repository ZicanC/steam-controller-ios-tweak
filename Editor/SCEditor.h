// SCEditor — edits the tweak's settings on the screen, after the model of Steam Input's
// layout editor. The test app shows it full size to make a dylib from; the floating menu
// shows it over a running game, where every change takes effect at once.

#import <UIKit/UIKit.h>

#import "SCEditorNames.h"
#import "SCForm.h"
#import "SCTweakSettings.h"
#include "SCProtocol.h"

NS_ASSUME_NONNULL_BEGIN

@protocol SCEditorHost <NSObject>
// The settings were changed; `finished` is NO while a slider is still moving.
- (void)editorChangedSettings:(BOOL)finished;
@optional
// Sections of the host's own on the first page, above and below the editor's.
- (NSArray<SCFormSection *> *)editorTopSections:(SCFormController *)page;
- (NSArray<SCFormSection *> *)editorBottomSections:(SCFormController *)page;
// The controller's state before the layout is applied. NO when there is none.
- (BOOL)editorCopyControls:(SCRawState *)state;
// The system keyboard is about to come up, and is done with.
- (void)editorWillType;
- (void)editorDidType;
@end

@interface SCEditor : NSObject

// `inGame`: changes take effect in the running game, and what the tweak reads only at a
// game's start is marked.
- (instancetype)initWithSettings:(SCTweakSettings *)settings inGame:(BOOL)inGame host:(id<SCEditorHost>)host;

@property (nonatomic, readonly) SCTweakSettings *settings;
@property (nonatomic, readonly) BOOL inGame;
@property (nonatomic, readonly, weak) id<SCEditorHost> host;

// The first page. It belongs in a navigation controller.
- (SCFormController *)homePage;

// To be called after every change to `settings`.
- (void)changed;
- (void)changing:(BOOL)finished;
// Changes the commands of an input.
- (void)changeCommandsOf:(SCInput)input with:(void (^)(SCCommandList *list))change;

// The state of the controls for pictures that move with them, or nil.
- (BOOL (^_Nullable)(SCRawState *state))controls;

@end

// A page of the editor.
@interface SCEditorPage : SCFormController
- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title;
@property (nonatomic, readonly) SCEditor *editor;
@end

// Picks one of several; it closes itself once one is chosen.
@interface SCChoicePage : SCEditorPage
- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title choices:(NSArray<NSString *> *)choices
                       details:(nullable NSArray<NSString *> *)details selected:(NSInteger)selected chosen:(void (^)(NSInteger index))chosen;
@end

NS_ASSUME_NONNULL_END
