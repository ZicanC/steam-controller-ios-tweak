// SCSettingsViewController — see SCSettingsViewController.h.

#import "SCSettingsViewController.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>

#import "SCDylibMaker.h"
#import "SCEditor.h"
#import "SCLanguage.h"
#import "SCTweakSettings.h"

static NSString *const kTemplateName = @"SCTweak";
static NSString *const kTemplateExtension = @"template";
static const char kTaken;       // the key of what is to be done with a file that was asked for

NSURL *SCBundledTweakTemplateURL(void) {
    return [[NSBundle mainBundle] URLForResource:kTemplateName withExtension:kTemplateExtension];
}

NSURL *SCWriteConfiguredTweak(SCTweakSettings *settings, NSURL *directory, NSString **error) {
    NSURL *templateURL = SCBundledTweakTemplateURL();
    NSData *template = templateURL ? [NSData dataWithContentsOfURL:templateURL] : nil;
    if (!template) {
        if (error) *error = SCText(@"这个测试 App 里没有附带插件（构建时缺少 SCTweak.template）。", @"This test app was built without the tweak in it (SCTweak.template is missing).");
        return nil;
    }
    NSData *made = [SCDylibMaker configuredDylibFromTemplate:template settings:settings.configurationText error:error];
    if (!made) return nil;
    NSError *fileError = nil;
    [[NSFileManager defaultManager] createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSURL *out = [directory URLByAppendingPathComponent:@"SCTweak.dylib"];
    if (![made writeToURL:out options:NSDataWritingAtomic error:&fileError]) {
        if (error) *error = [NSString stringWithFormat:SCText(@"写文件失败：%@", @"The file could not be written: %@"), fileError.localizedDescription];
        return nil;
    }
    return out;
}

@interface SCSettingsViewController () <SCEditorHost, UINavigationControllerDelegate, UIDocumentPickerDelegate>
@end

@implementation SCSettingsViewController {
    SCTweakSettings *_settings;
    SCEditor *_editor;
    SCFormController *_home;
    UIButton *_make;
    NSURL *_exported;
}

- (instancetype)init {
    if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
    _settings = [SCTweakSettings new];
    [_settings loadFromUserDefaults:[NSUserDefaults standardUserDefaults]];
    _editor = [[SCEditor alloc] initWithSettings:_settings inGame:NO host:self];
    _home = [_editor homePage];
    _home.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(done)];

    // What the whole screen is for stays in reach at the bottom of the first page.
    UIButtonConfiguration *look = [UIButtonConfiguration filledButtonConfiguration];
    look.image = [UIImage systemImageNamed:@"square.and.arrow.down"];
    look.imagePadding = 6;
    _make = [UIButton buttonWithConfiguration:look primaryAction:nil];
    _make.accessibilityIdentifier = @"makeDylib";
    [_make addTarget:self action:@selector(makeDylib) forControlEvents:UIControlEventTouchUpInside];
    [self nameButton];
    UIBarButtonItem *(^space)(void) = ^{ return [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil]; };
    _home.toolbarItems = @[space(), [[UIBarButtonItem alloc] initWithCustomView:_make], space()];

    self.viewControllers = @[_home];
    self.delegate = self;
    self.toolbarHidden = NO;
    return self;
}

- (void)nameButton {
    UIButtonConfiguration *look = _make.configuration;
    look.title = SCText(@"生成 SCTweak.dylib…", @"Make SCTweak.dylib…");
    _make.configuration = look;
}

- (void)done { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)navigationController:(UINavigationController *)navigation willShowViewController:(UIViewController *)page animated:(BOOL)animated {
    [self setToolbarHidden:page != _home animated:animated];
}

#pragma mark What the editor asks of its host

- (void)editorChangedSettings:(BOOL)finished {
    [_settings saveToUserDefaults:[NSUserDefaults standardUserDefaults]];
    if (finished) [self nameButton];        // in another language now, perhaps
}

- (NSArray<SCFormSection *> *)editorBottomSections:(SCFormController *)page {
    __weak SCSettingsViewController *weakSelf = self;
    SCRow *conf = [SCRow button:SCText(@"只导出 SCTweak.conf…", @"Export Only SCTweak.conf…") action:^(UIView *source) { [weakSelf exportConfFrom:source]; }];
    SCRow *preview = [SCRow button:SCText(@"查看将写入的设置", @"Show the Settings to Be Written") action:^(UIView *source) { [weakSelf preview]; }];
    SCRow *reset = [SCRow button:SCText(@"全部恢复默认", @"Reset Everything to Default") action:^(UIView *source) {
        [weakSelf.home confirm:SCText(@"全部恢复默认？", @"Reset Everything to Default?") message:nil action:SCText(@"恢复默认", @"Reset") destructive:YES then:^{
            SCSettingsViewController *screen = weakSelf;
            if (!screen) return;
            // All but the language: the page stays as readable as it was.
            NSString *language = [screen->_settings valueOfOption:@"language"];
            [screen->_settings resetToDefaults];
            [screen->_settings setOption:@"language" value:language];
            [screen->_editor changed];
            [screen->_home reload];
        }];
    }];
    reset.destructive = YES;
    preview.identifier = @"preview";
    reset.identifier = @"reset";
    NSString *footer = SCText(@"生成的 SCTweak.dylib 带着上面的设置。保存到“文件”里 LiveContainer > Tweaks > 你的插件文件夹，替换原来的 "
                              @"SCTweak.dylib，再从 LiveContainer 启动游戏即可生效（文件故意不带签名，LiveContainer 会在启动前自动签名）。"
                              @"同一文件夹里如果有 SCTweak.conf，它的设置优先；在游戏的悬浮菜单里改过的又优先于它。",
                              @"The SCTweak.dylib made here carries the settings above. In Files, save it to LiveContainer > Tweaks > your tweak's folder in place of "
                              @"the old SCTweak.dylib, then start the game from LiveContainer again. (The file has no signature on purpose: LiveContainer signs it before the game starts.) "
                              @"The settings of an SCTweak.conf in the same folder win over these, and what was changed in the floating menu of a game wins over both.");
    return @[[SCFormSection header:SCText(@"生成", @"Make") footer:footer rows:@[conf, preview, reset]]];
}

- (void)editorAskForFile:(void (^)(NSString *, NSString *))taken {
    // Any file: the system does not know what a .vdf or a .conf is.
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData] asCopy:YES];
    picker.delegate = self;
    // That tells it from the one for saving. Kept with the picker, because the first one takes a
    // while to come up: whoever taps again meanwhile makes another one, which is never shown.
    objc_setAssociatedObject(picker, &kTaken, taken, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [self presentViewController:picker animated:YES completion:nil];
}

- (SCFormController *)home { return _home; }

#pragma mark Actions

- (NSURL *)freshExportDirectory {
    NSURL *directory = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:@"SCTweakExport" isDirectory:YES];
    [[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
    return directory;
}

- (void)offerFile:(NSURL *)file from:(UIView *)source {
    _exported = file;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:file.lastPathComponent
                                                                   message:SCText(@"保存到 LiveContainer 的插件文件夹，或分享到别处。", @"Save it to the tweak's folder in LiveContainer, or share it.")
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:SCText(@"保存到“文件”…", @"Save to Files…") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForExportingURLs:@[file] asCopy:YES];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:SCText(@"分享…", @"Share…") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
        share.popoverPresentationController.sourceView = source;
        share.popoverPresentationController.sourceRect = source.bounds;
        [self presentViewController:share animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:SCText(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = source;
    sheet.popoverPresentationController.sourceRect = source.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)makeDylib {
    NSString *error = nil;
    NSURL *file = SCWriteConfiguredTweak(_settings, [self freshExportDirectory], &error);
    if (!file) { [_home alert:SCText(@"无法生成", @"It Could Not Be Made") message:error]; return; }
    [self offerFile:file from:_make];
}

- (void)exportConfFrom:(UIView *)source {
    NSURL *file = [[self freshExportDirectory] URLByAppendingPathComponent:@"SCTweak.conf"];
    [[NSFileManager defaultManager] createDirectoryAtURL:file.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    NSError *error = nil;
    if (![_settings.configurationText writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        [_home alert:SCText(@"无法导出", @"It Could Not Be Exported") message:error.localizedDescription];
        return;
    }
    [self offerFile:file from:source];
}

- (void)preview {
    NSString *text = _settings.configurationText;
    BOOL nothing = [_settings isEqualToSettings:[SCTweakSettings new]];
    [_home alert:SCText(@"将写入的设置", @"Settings to Be Written")
         message:nothing ? SCText(@"全部是默认设置，生成的 dylib 和原版的行为相同。", @"Everything is at its default. The dylib will do the same as the original.") : text];
}

// The dialog may still be on the screen when it tells what was chosen. An alert that is
// presented before it has gone is never seen.
- (void)when:(UIViewController *)dialog isGone:(void (^)(void))then {
    if (self.presentedViewController != dialog) { then(); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 20), dispatch_get_main_queue(), ^{ [self when:dialog isGone:then]; });
}

// What is written in the file, or nil and why there is nothing.
static NSString *textIn(NSURL *file, NSString **problem) {
    NSNumber *size = nil;
    NSError *error = nil;
    [file getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    if (size.longLongValue > 4 << 20) { *problem = SCText(@"内容太多了，不会是手柄设置。", @"It is too large to be controller settings."); return nil; }
    NSData *data = file ? [NSData dataWithContentsOfURL:file options:0 error:&error] : nil;
    if (!data) { *problem = error.localizedDescription; return nil; }
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text) [NSString stringEncodingForData:data encodingOptions:nil convertedString:&text usedLossyConversion:NULL];
    if (!text) *problem = SCText(@"它不是文字文件。", @"It is not a text file.");
    return [text hasPrefix:@"\uFEFF"] ? [text substringFromIndex:1] : text;
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    void (^taken)(NSString *, NSString *) = objc_getAssociatedObject(controller, &kTaken);
    if (taken) {
        NSString *problem = nil, *text = textIn(urls.firstObject, &problem);    // the copy may not stay
        [self when:controller isGone:^{ taken(text, problem); }];
        return;
    }
    BOOL dylib = [_exported.pathExtension isEqualToString:@"dylib"];
    NSString *next = dylib ? SCText(@"如果保存在 LiveContainer 的插件文件夹里，请确认选的是“替换”而不是“保留两者”：同一文件夹里有两个插件会互相冲突。"
                                    @"然后重新从 LiveContainer 启动游戏即可。"
                                    @"如果保存在别处，到 LiveContainer > Tweaks > 你的文件夹 > “+” 导入它（先删掉旧的那个）。",
                                    @"If you saved it to the tweak's folder in LiveContainer, make sure that you chose “Replace” and not “Keep Both”: two of them in one folder get in each other's way. "
                                    @"Then start the game from LiveContainer again. "
                                    @"If you saved it somewhere else, import it with LiveContainer > Tweaks > your folder > “+” (delete the old one first).")
                           : SCText(@"把 SCTweak.conf 放在插件文件夹里 SCTweak.dylib 的旁边，重新启动游戏即可生效。",
                                    @"Put SCTweak.conf next to SCTweak.dylib in the tweak's folder and start the game again.");
    [self when:controller isGone:^{ [self->_home alert:SCText(@"已保存", @"Saved") message:next]; }];
}

@end
