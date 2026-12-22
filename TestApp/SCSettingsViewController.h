// SCSettingsViewController — the editor for the tweak's settings (Editor/) at full size, and
// a copy of the tweak that carries them, to save into a LiveContainer tweak folder.

#import <UIKit/UIKit.h>

@class SCTweakSettings;

NS_ASSUME_NONNULL_BEGIN

// The tweak as built, bundled with the app; nil when the bundle has none.
NSURL *_Nullable SCBundledTweakTemplateURL(void);

// Writes a configured copy of the bundled tweak to `directory`/SCTweak.dylib. Returns its
// URL, or nil with `error` set.
NSURL *_Nullable SCWriteConfiguredTweak(SCTweakSettings *settings, NSURL *directory, NSString *_Nullable *_Nullable error);

@interface SCSettingsViewController : UINavigationController
- (instancetype)init;
@end

NS_ASSUME_NONNULL_END
