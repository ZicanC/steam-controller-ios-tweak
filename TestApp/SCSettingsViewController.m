// SCSettingsViewController — see SCSettingsViewController.h.

#import "SCSettingsViewController.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#import "SCDylibMaker.h"
#import "SCEditor.h"
#import "SCTweakSettings.h"

static NSString *const kTemplateName = @"SCTweak";
static NSString *const kTemplateExtension = @"template";

NSURL *SCBundledTweakTemplateURL(void) {
    return [[NSBundle mainBundle] URLForResource:kTemplateName withExtension:kTemplateExtension];
}

NSURL *SCWriteConfiguredTweak(SCTweakSettings *settings, NSURL *directory, NSString **error) {
    NSURL *templateURL = SCBundledTweakTemplateURL();
    NSData *template = templateURL ? [NSData dataWithContentsOfURL:templateURL] : nil;
    if (!template) {
        if (error) *error = @"这个测试 App 里没有附带插件（构建时缺少 SCTweak.template）。";
        return nil;
    }
    NSData *made = [SCDylibMaker configuredDylibFromTemplate:template settings:settings.configurationText error:error];
    if (!made) return nil;
    NSError *fileError = nil;
    [[NSFileManager defaultManager] createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSURL *out = [directory URLByAppendingPathComponent:@"SCTweak.dylib"];
    if (![made writeToURL:out options:NSDataWritingAtomic error:&fileError]) {
        if (error) *error = [NSString stringWithFormat:@"写文件失败：%@", fileError.localizedDescription];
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
    look.title = @"生成 SCTweak.dylib…";
    look.image = [UIImage systemImageNamed:@"square.and.arrow.down"];
    look.imagePadding = 6;
    _make = [UIButton buttonWithConfiguration:look primaryAction:nil];
    _make.accessibilityIdentifier = @"makeDylib";
    [_make addTarget:self action:@selector(makeDylib) forControlEvents:UIControlEventTouchUpInside];
    UIBarButtonItem *(^space)(void) = ^{ return [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil]; };
    _home.toolbarItems = @[space(), [[UIBarButtonItem alloc] initWithCustomView:_make], space()];

    self.viewControllers = @[_home];
    self.delegate = self;
    self.toolbarHidden = NO;
    return self;
}

- (void)done { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)navigationController:(UINavigationController *)navigation willShowViewController:(UIViewController *)page animated:(BOOL)animated {
    [self setToolbarHidden:page != _home animated:animated];
}

#pragma mark What the editor asks of its host

- (void)editorChangedSettings:(BOOL)finished { [_settings saveToUserDefaults:[NSUserDefaults standardUserDefaults]]; }

- (NSArray<SCFormSection *> *)editorBottomSections:(SCFormController *)page {
    __weak SCSettingsViewController *weakSelf = self;
    SCRow *conf = [SCRow button:@"只导出 SCTweak.conf…" action:^(UIView *source) { [weakSelf exportConfFrom:source]; }];
    SCRow *preview = [SCRow button:@"查看将写入的设置" action:^(UIView *source) { [weakSelf preview]; }];
    SCRow *reset = [SCRow button:@"全部恢复默认" action:^(UIView *source) {
        [weakSelf.home confirm:@"全部恢复默认？" message:nil action:@"恢复默认" destructive:YES then:^{
            SCSettingsViewController *screen = weakSelf;
            if (!screen) return;
            [screen->_settings resetToDefaults];
            [screen->_editor changed];
            [screen->_home reload];
        }];
    }];
    reset.destructive = YES;
    preview.identifier = @"preview";
    reset.identifier = @"reset";
    NSString *footer = @"生成的 SCTweak.dylib 带着上面的设置。保存到“文件”里 LiveContainer > Tweaks > 你的插件文件夹，替换原来的 "
                       @"SCTweak.dylib，再从 LiveContainer 启动游戏即可生效（文件故意不带签名，LiveContainer 会在启动前自动签名）。"
                       @"同一文件夹里如果有 SCTweak.conf，它的设置优先；在游戏的悬浮菜单里改过的又优先于它。";
    return @[[SCFormSection header:@"生成" footer:footer rows:@[conf, preview, reset]]];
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
                                                                   message:@"保存到 LiveContainer 的插件文件夹，或分享到别处。"
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"保存到“文件”…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForExportingURLs:@[file] asCopy:YES];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"分享…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
        share.popoverPresentationController.sourceView = source;
        share.popoverPresentationController.sourceRect = source.bounds;
        [self presentViewController:share animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = source;
    sheet.popoverPresentationController.sourceRect = source.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)makeDylib {
    NSString *error = nil;
    NSURL *file = SCWriteConfiguredTweak(_settings, [self freshExportDirectory], &error);
    if (!file) { [_home alert:@"无法生成" message:error]; return; }
    [self offerFile:file from:_make];
}

- (void)exportConfFrom:(UIView *)source {
    NSURL *file = [[self freshExportDirectory] URLByAppendingPathComponent:@"SCTweak.conf"];
    [[NSFileManager defaultManager] createDirectoryAtURL:file.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    NSError *error = nil;
    if (![_settings.configurationText writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        [_home alert:@"无法导出" message:error.localizedDescription];
        return;
    }
    [self offerFile:file from:source];
}

- (void)preview {
    NSString *text = _settings.configurationText;
    BOOL nothing = [_settings isEqualToSettings:[SCTweakSettings new]];
    [_home alert:@"将写入的设置" message:nothing ? @"全部是默认设置，生成的 dylib 和原版的行为相同。" : text];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    BOOL dylib = [_exported.pathExtension isEqualToString:@"dylib"];
    [_home alert:@"已保存"
         message:dylib ? @"如果保存在 LiveContainer 的插件文件夹里，请确认选的是“替换”而不是“保留两者”：同一文件夹里有两个插件会互相冲突。"
                         @"然后重新从 LiveContainer 启动游戏即可。"
                         @"如果保存在别处，到 LiveContainer > Tweaks > 你的文件夹 > “+” 导入它（先删掉旧的那个）。"
                       : @"把 SCTweak.conf 放在插件文件夹里 SCTweak.dylib 的旁边，重新启动游戏即可生效。"];
}

@end
