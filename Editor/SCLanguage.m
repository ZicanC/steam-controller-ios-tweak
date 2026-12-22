// SCLanguage — see SCLanguage.h.

#import "SCLanguage.h"

static SCLanguage systemLanguage(void) {
    static SCLanguage language;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *first = [NSLocale preferredLanguages].firstObject.lowercaseString;
        // "zh-Hans-CN", "zh-Hant-TW", and Cantonese, which is written much the same.
        language = [first hasPrefix:@"zh"] || [first hasPrefix:@"yue"] ? SCLanguageChinese : SCLanguageEnglish;
    });
    return language;
}

static BOOL gChosen;
static SCLanguage gLanguage;

SCLanguage SCLanguageNow(void) { return gChosen ? gLanguage : systemLanguage(); }

void SCLanguageChoose(NSString *choice) {
    NSString *lower = choice.lowercaseString;
    gChosen = [lower isEqualToString:@"zh"] || [lower isEqualToString:@"en"];
    if (gChosen) gLanguage = [lower isEqualToString:@"en"] ? SCLanguageEnglish : SCLanguageChinese;
}
