// SCEditor — edits the tweak's settings on the screen, after the model of Steam Input's
// layout editor. The test app shows it full size to make a dylib from; the floating menu
// shows it over a running game, where every change takes effect at once.

#import <UIKit/UIKit.h>

#import "SCEditorNames.h"
#import "SCForm.h"
#import "SCTweakSettings.h"
#include "SCProtocol.h"

NS_ASSUME_NONNULL_BEGIN

// Something that can be edited: an action set, counted from 0, and one of its layers, or -1
// for the set itself.
typedef struct { int set, layer; } SCPlace;

@protocol SCEditorHost <NSObject>
// The settings were changed; `finished` is NO while a slider is still moving.
- (void)editorChangedSettings:(BOOL)finished;
@optional
// Sections of the host's own on the first page, above and below the editor's.
- (NSArray<SCFormSection *> *)editorTopSections:(SCFormController *)page;
- (NSArray<SCFormSection *> *)editorBottomSections:(SCFormController *)page;
// The controller's state before the layout is applied. NO when there is none.
- (BOOL)editorCopyControls:(SCRawState *)state;
// The action set that is in use in the game, and which of its layers are on (bit 0: the first).
- (int)editorCurrentSet:(uint8_t *)layers;
// Has a flick stick turn the camera by so many degrees. NO while the source is none in the
// game, or there is no controller.
- (BOOL)editorTurnCamera:(SCSource)source degrees:(double)degrees;
// Has the player choose a file. `taken` gets the text in it, or why it cannot be read; it is
// not called when none is chosen.
- (void)editorAskForFile:(void (^)(NSString *_Nullable text, NSString *_Nullable problem))taken;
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

// The first page, for the bottom of a navigation controller.
- (SCFormController *)homePage;

// What the player is editing: the first page is about it. The pages that go into the details
// of another set or layer leave it as it is.
@property (nonatomic, readonly) SCPlace place;
- (void)choose:(SCPlace)place;
// Chooses it, and goes back from `page` to the first page.
- (void)edit:(SCPlace)place from:(UIViewController *)page;
// Does away with a set or a layer.
- (void)remove:(SCPlace)place;
// "驾驶 › 瞄准", or nil while there is only one set to edit.
- (nullable NSString *)titleOfPlace:(SCPlace)place;

// To be called after every change to `settings`.
- (void)changed;
- (void)changing:(BOOL)finished;
// Changes the commands of an input.
- (void)changeCommandsOf:(SCInput)input with:(void (^)(SCCommandList *list))change;

// With the names of the sets and layers there are: SCLayoutTitles.h.
- (NSString *)titleOfCommand:(const SCCommand *)command;
- (nullable NSString *)notesOfCommand:(const SCCommand *)command on:(SCInput)input;

// The state of the controls for pictures that move with them, or nil.
- (BOOL (^_Nullable)(SCRawState *state))controls;

@end

// A page of the editor.
@interface SCEditorPage : SCFormController
- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title;
@property (nonatomic, readonly) SCEditor *editor;
// What it is about: where the settings were when it was made, or what whoever makes it says.
// It takes the settings back there each time it appears or loads.
@property (nonatomic) SCPlace place;
// Whether the place stands below the title. A page whose title says it already does without.
@property (nonatomic, readonly) BOOL namesPlace;
@end

// What a set or a layer of a profile is called, "驾驶 › 瞄准", or nil for the only set there is.
NSString *_Nullable SCPlaceTitle(const SCProfile *profile, SCPlace place);
// The place below the title of a page.
void SCShowPlace(UIViewController *page, NSString *_Nullable place);

// Picks one of several; it closes itself once one is chosen.
@interface SCChoicePage : SCEditorPage
- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title choices:(NSArray<NSString *> *)choices
                       details:(nullable NSArray<NSString *> *)details selected:(NSInteger)selected chosen:(void (^)(NSInteger index))chosen;
@property (nonatomic) BOOL staysOpen;       // `chosen` opens another page on top of it
// Further sections below the choices.
@property (nonatomic, copy, nullable) NSArray<SCFormSection *> * (^more)(SCChoicePage *page);
@end

// What some sources do: their behavior and the commands of their inputs.
@interface SCSourcesPage : SCEditorPage
- (instancetype)initWithEditor:(SCEditor *)editor title:(NSString *)title sources:(NSArray<NSNumber *> *)sources;
@end

// "1 处改动", or nil for none.
NSString *_Nullable SCChangesText(NSInteger changes);

NS_ASSUME_NONNULL_END
