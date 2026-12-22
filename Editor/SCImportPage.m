// SCImportPage — see SCImportPage.h.

#import "SCImportPage.h"

#import "SCLanguage.h"
#import "SCLayoutTitles.h"
#import "SCSetPages.h"
#include "SCSteamLayout.h"

enum { kMostRows = 100 };       // of one kind; nobody reads more

@implementation SCImportPage {
    SCSteamLayout *_found;
}

+ (BOOL)knows:(NSString *)text { return text.length && SCSteamLayoutIsOne(text.UTF8String ?: ""); }

- (instancetype)initWithEditor:(SCEditor *)editor text:(NSString *)text {
    SCSteamLayout *found = SCSteamLayoutRead(text.UTF8String ?: "", SCLanguageNow() == SCLanguageEnglish ? "english" : "schinese", NULL, 0);
    if (!found) return nil;
    if (!(self = [super initWithEditor:editor title:SCText(@"Steam 布局", @"Steam Layout")])) { SCSteamLayoutFree(found); return nil; }
    _found = found;
    return self;
}

- (void)dealloc { SCSteamLayoutFree(_found); }

- (BOOL)namesPlace { return NO; }       // it goes in place of all of them

#pragma mark What is on it

static SCRow *noteRow(const SCSteamNote *note) {
    NSString *place = SCSteamNotePlace(note), *title = SCSteamNoteTitle(note);
    SCRow *row = [SCRow title:place ?: title value:SCSteamNoteText(note) action:nil];
    NSMutableArray<NSString *> *below = [NSMutableArray array];
    if (place) [below addObject:title];
    // What the author of the layout called it says more than the key.
    if (note->label[0]) [below addObject:[NSString stringWithFormat:@"“%@”", @(note->label) ?: @""]];
    row.detail = below.count ? [below componentsJoinedByString:@" · "] : nil;
    return row;
}

static SCFormSection *noteSection(NSString *header, NSArray<SCRow *> *rows) {
    if (rows.count > kMostRows) {
        SCRow *more = [SCRow title:[NSString stringWithFormat:SCText(@"还有 %lu 项", @"And %lu More"), (unsigned long)rows.count - kMostRows] value:nil action:nil];
        more.dimmed = YES;
        rows = [[rows subarrayWithRange:NSMakeRange(0, kMostRows)] arrayByAddingObject:more];
    }
    return [SCFormSection header:header footer:nil rows:rows];
}

- (SCFormSection *)summary {
    __weak SCImportPage *weakSelf = self;
    SCRow *name = [SCRow title:_found->title[0] ? @(_found->title) : SCText(@"没有名字的布局", @"Layout without a Name") value:nil action:nil];
    name.detail = SCSetsText(_found->profile) ?: SCText(@"1 个动作集", @"1 Set");
    name.symbol = @"gamecontroller";
    SCRow *taken = [SCRow title:SCText(@"搬过来的指令", @"Commands Taken Over") value:@(_found->commands).stringValue action:nil];
    taken.symbol = @"checkmark.circle";
    if (!_found->commands) taken.detail = SCText(@"这个布局里没有一个指令能用在 iPad 的游戏里", @"No command in this layout is of use in a game on an iPad");
    SCRow *lost = [SCRow title:SCText(@"没有搬过来的", @"Left Out") value:@(_found->lost).stringValue action:nil];
    lost.symbol = @"minus.circle";
    if (_found->lost) {
        lost.detail = SCText(@"iPad 上的游戏只收得到手柄的信号，收不到键盘、鼠标和 Steam 自己的功能。这些键保持默认的作用，在动作层里则和动作集一样",
                             @"Games on an iPad get the signals of a controller, but no keys, no mouse and no functions of Steam. These controls do what they do by default or, in a layer, what the action set says");
    }
    SCRow *use = [SCRow button:SCText(@"使用这个布局", @"Use This Layout") action:^(UIView *source) { [weakSelf use]; }];
    use.identifier = @"use";
    return [SCFormSection header:nil
                          footer:SCText(@"现在的按键映射会全部换成它，包括动作集和动作层。震动、悬浮菜单、语言这些设置不变。想留着现在的映射，先在上一页“复制全部设置”，粘贴到备忘录里存好。",
                                        @"It takes the place of the whole present layout, with its action sets and layers. Rumble, floating menu, language and the like stay as they are. To keep the present layout, choose “Copy All Settings” on the page before this one and paste them into a note.")
                            rows:@[name, taken, lost, use]];
}

- (NSArray<SCFormSection *> *)buildSections {
    NSMutableArray<SCFormSection *> *sections = [NSMutableArray arrayWithObject:[self summary]];
    NSMutableArray<SCRow *> *otherwise = [NSMutableArray array];
    // What was left out, by the set or the layer it is missing in.
    NSMutableArray<NSString *> *places = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableArray<SCRow *> *> *left = [NSMutableDictionary dictionary];
    for (int i = 0; i < _found->noteCount; i++) {
        const SCSteamNote *note = &_found->notes[i];
        if (!SCSteamNoteIsLoss(note->kind)) { [otherwise addObject:noteRow(note)]; continue; }
        NSString *place = note->set < 0 ? nil : SCPlaceTitle(_found->profile, (SCPlace){ note->set, note->layer });
        NSString *header = place ? [NSString stringWithFormat:SCText(@"没有搬过来的：%@", @"Left Out: %@"), place] : SCText(@"没有搬过来的", @"Left Out");
        if (!left[header]) { left[header] = [NSMutableArray array]; [places addObject:header]; }
        [left[header] addObject:noteRow(note)];
    }
    if (otherwise.count) [sections addObject:noteSection(SCText(@"换了做法的", @"Done in Another Way"), otherwise)];
    for (NSString *header in places) [sections addObject:noteSection(header, left[header])];
    return sections;
}

- (void)use {
    SCEditor *editor = self.editor;
    if (![editor.settings useProfile:_found->profile]) return;
    [editor edit:(SCPlace){ 0, -1 } from:self];
    [editor changed];
}

@end
