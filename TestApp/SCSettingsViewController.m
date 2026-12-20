// SCSettingsViewController — see SCSettingsViewController.h.

#import "SCSettingsViewController.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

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
    NSData *made = [SCTweakSettings configuredDylibFromTemplate:template settings:settings.configurationText error:error];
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

#pragma mark - Picking one choice

@interface SCChoiceViewController : UITableViewController
- (instancetype)initWithSetting:(SCSetting *)setting value:(NSString *)value chosen:(void (^)(NSString *value))chosen;
@end

@implementation SCChoiceViewController {
    SCSetting *_setting;
    NSString *_value;
    void (^_chosen)(NSString *);
}

- (instancetype)initWithSetting:(SCSetting *)setting value:(NSString *)value chosen:(void (^)(NSString *))chosen {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _setting = setting; _value = value; _chosen = [chosen copy];
        self.title = setting.title;
    }
    return self;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)_setting.choices.count; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"choice"] ?:
        [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"choice"];
    NSString *choice = _setting.choices[(NSUInteger)indexPath.row];
    cell.textLabel.text = _setting.choiceTitles[(NSUInteger)indexPath.row];
    BOOL isDefault = [choice isEqualToString:_setting.defaultValue];
    cell.detailTextLabel.text = isDefault ? [choice stringByAppendingString:@"（默认）"] : choice;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.accessoryType = [choice isEqualToString:_value] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    _chosen(_setting.choices[(NSUInteger)indexPath.row]);
    [self.navigationController popViewControllerAnimated:YES];
}

@end

#pragma mark - The settings

typedef NS_ENUM(NSInteger, SCAction) { SCActionMakeDylib, SCActionExportConf, SCActionPreview, SCActionReset, SCActionCount };

@interface SCSettingsViewController () <UIDocumentPickerDelegate>
@end

@implementation SCSettingsViewController {
    SCTweakSettings *_settings;
    NSArray<SCSettingSection *> *_sections;
    NSURL *_exported;
}

- (instancetype)init {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        self.title = @"按键映射与插件生成";
        _sections = [SCTweakSettings sections];
        _settings = [SCTweakSettings new];
        [_settings loadFromUserDefaults:[NSUserDefaults standardUserDefaults]];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                           target:self action:@selector(done)];
    self.tableView.accessibilityIdentifier = @"settings";
}

- (void)done { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)changed {
    [_settings saveToUserDefaults:[NSUserDefaults standardUserDefaults]];
    [self.tableView reloadData];
}

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return (NSInteger)_sections.count + 1; }

- (BOOL)isActionSection:(NSInteger)section { return section == (NSInteger)_sections.count; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return [self isActionSection:section] ? SCActionCount : (NSInteger)_sections[(NSUInteger)section].settings.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return [self isActionSection:section] ? @"生成" : _sections[(NSUInteger)section].title;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if ([self isActionSection:section]) {
        return @"生成的 SCTweak.dylib 带着上面的设置。保存到\"文件\"里 LiveContainer > Tweaks > 你的插件文件夹，替换原来的 "
               @"SCTweak.dylib，再从 LiveContainer 启动游戏即可生效（文件故意不带签名，LiveContainer 会在启动前自动签名）。"
               @"同一文件夹里如果有 SCTweak.conf，它的设置优先。";
    }
    return _sections[(NSUInteger)section].footer;
}

- (SCSetting *)settingAt:(NSIndexPath *)indexPath {
    return _sections[(NSUInteger)indexPath.section].settings[(NSUInteger)indexPath.row];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if ([self isActionSection:indexPath.section]) return [self actionCell:(SCAction)indexPath.row];

    SCSetting *setting = [self settingAt:indexPath];
    NSString *value = [_settings settingValueForKey:setting.key];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.textLabel.text = setting.title;
    cell.textLabel.numberOfLines = 0;
    cell.accessibilityIdentifier = setting.key;
    BOOL changed = ![value isEqualToString:setting.defaultValue];

    switch (setting.kind) {
        case SCSettingChoice:
            cell.detailTextLabel.text = [setting titleForValue:value];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            break;
        case SCSettingSwitch: {
            UISwitch *toggle = [UISwitch new];
            toggle.on = value.boolValue;
            toggle.tag = indexPath.section * 1000 + indexPath.row;
            [toggle addTarget:self action:@selector(toggled:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            break;
        }
        case SCSettingNumber: {
            UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 180, 30)];
            slider.minimumValue = (float)setting.minimum;
            slider.maximumValue = (float)setting.maximum;
            slider.value = value.floatValue;
            slider.tag = indexPath.section * 1000 + indexPath.row;
            [slider addTarget:self action:@selector(slid:) forControlEvents:UIControlEventValueChanged];
            [slider addTarget:self action:@selector(slideEnded:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
            cell.accessoryView = slider;
            cell.detailTextLabel.text = value;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            break;
        }
    }
    // Changed settings stand out, so it is clear at a glance what the dylib will carry.
    cell.detailTextLabel.textColor = changed ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor];
    if (setting.detail) {
        cell.textLabel.text = [NSString stringWithFormat:@"%@\n%@", setting.title, setting.detail];
        NSMutableAttributedString *title = [[NSMutableAttributedString alloc] initWithString:cell.textLabel.text];
        [title addAttribute:NSForegroundColorAttributeName value:[UIColor secondaryLabelColor]
                      range:NSMakeRange(setting.title.length + 1, setting.detail.length)];
        [title addAttribute:NSFontAttributeName value:[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote]
                      range:NSMakeRange(setting.title.length + 1, setting.detail.length)];
        cell.textLabel.attributedText = title;
    }
    return cell;
}

- (UITableViewCell *)actionCell:(SCAction)action {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.textLabel.textColor = [UIColor systemBlueColor];
    switch (action) {
        case SCActionMakeDylib:  cell.textLabel.text = @"生成 SCTweak.dylib…"; cell.accessibilityIdentifier = @"makeDylib"; break;
        case SCActionExportConf: cell.textLabel.text = @"只导出 SCTweak.conf…"; break;
        case SCActionPreview:    cell.textLabel.text = @"查看将写入的设置"; break;
        case SCActionReset:      cell.textLabel.text = @"全部恢复默认"; cell.textLabel.textColor = [UIColor systemRedColor]; break;
        case SCActionCount:      break;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    UIView *source = [tableView cellForRowAtIndexPath:indexPath];
    if ([self isActionSection:indexPath.section]) {
        switch ((SCAction)indexPath.row) {
            case SCActionMakeDylib:  [self makeDylibFrom:source]; break;
            case SCActionExportConf: [self exportConfFrom:source]; break;
            case SCActionPreview:    [self preview]; break;
            case SCActionReset:      [self confirmResetFrom:source]; break;
            case SCActionCount:      break;
        }
        return;
    }
    SCSetting *setting = [self settingAt:indexPath];
    if (setting.kind != SCSettingChoice) return;
    __weak typeof(self) weakSelf = self;
    SCChoiceViewController *picker = [[SCChoiceViewController alloc] initWithSetting:setting value:[_settings settingValueForKey:setting.key]
                                                                              chosen:^(NSString *value) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf->_settings setSettingValue:value forKey:setting.key];
        [strongSelf changed];
    }];
    [self.navigationController pushViewController:picker animated:YES];
}

- (SCSetting *)settingForTag:(NSInteger)tag {
    return _sections[(NSUInteger)(tag / 1000)].settings[(NSUInteger)(tag % 1000)];
}

- (void)toggled:(UISwitch *)toggle {
    [_settings setSettingValue:toggle.on ? @"1" : @"0" forKey:[self settingForTag:toggle.tag].key];
    [self changed];
}

- (void)slid:(UISlider *)slider {
    SCSetting *setting = [self settingForTag:slider.tag];
    [_settings setSettingValue:[NSString stringWithFormat:@"%g", slider.value] forKey:setting.key];
    // Saved at once as well: a drag can end without a touch-up (VoiceOver adjusting it).
    [_settings saveToUserDefaults:[NSUserDefaults standardUserDefaults]];
    // Only the number while dragging; reloading the row would end the drag.
    UITableViewCell *cell = (UITableViewCell *)slider.superview;
    while (cell && ![cell isKindOfClass:[UITableViewCell class]]) cell = (UITableViewCell *)cell.superview;
    cell.detailTextLabel.text = [_settings settingValueForKey:setting.key];
}

- (void)slideEnded:(UISlider *)slider {
    slider.value = [_settings settingValueForKey:[self settingForTag:slider.tag].key].floatValue;   // snap to the step
    [self changed];
}

#pragma mark Actions

- (void)alert:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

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
    [sheet addAction:[UIAlertAction actionWithTitle:@"保存到\"文件\"…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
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

- (void)makeDylibFrom:(UIView *)source {
    NSString *error = nil;
    NSURL *file = SCWriteConfiguredTweak(_settings, [self freshExportDirectory], &error);
    if (!file) { [self alert:@"无法生成" message:error]; return; }
    [self offerFile:file from:source];
}

- (void)exportConfFrom:(UIView *)source {
    NSURL *file = [[self freshExportDirectory] URLByAppendingPathComponent:@"SCTweak.conf"];
    [[NSFileManager defaultManager] createDirectoryAtURL:file.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    NSError *error = nil;
    if (![_settings.configurationText writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        [self alert:@"无法导出" message:error.localizedDescription];
        return;
    }
    [self offerFile:file from:source];
}

- (void)preview {
    NSString *text = _settings.configurationText;
    BOOL nothing = ![text containsString:@"="];
    [self alert:@"将写入的设置"
        message:nothing ? @"全部是默认设置，生成的 dylib 和原版的行为相同。" : text];
}

- (void)confirmResetFrom:(UIView *)source {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"全部恢复默认？" message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"恢复默认" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [self->_settings resetToDefaults];
        [self changed];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = source;
    sheet.popoverPresentationController.sourceRect = source.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    BOOL dylib = [_exported.pathExtension isEqualToString:@"dylib"];
    [self alert:@"已保存"
        message:dylib ? @"如果保存在 LiveContainer 的插件文件夹里，请确认选的是\"替换\"而不是\"保留两者\"：同一文件夹里有两个插件会互相冲突。"
                        @"然后重新从 LiveContainer 启动游戏即可。"
                        @"如果保存在别处，到 LiveContainer > Tweaks > 你的文件夹 > \"+\" 导入它（先删掉旧的那个）。"
                      : @"把 SCTweak.conf 放在插件文件夹里 SCTweak.dylib 的旁边，重新启动游戏即可生效。"];
}

@end
