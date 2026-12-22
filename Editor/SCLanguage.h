// SCLanguage — the language of everything on the screen: Chinese or English.
//
// Every text stands in the code in both languages, SCText(@"中文", @"English"). A dylib has no
// place for files with texts, and this way the compiler checks the formats of both. What is
// written into the log is always English.
//
// Foundation only, so the macOS tests can use it too. For the main thread.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SCLanguage) {
    SCLanguageChinese,
    SCLanguageEnglish,
    SCLanguageCount,
};

// The one in use. Until one is chosen, the system's: Chinese on a Chinese iPad, else English.
SCLanguage SCLanguageNow(void);

// `choice` is what the setting `language` says: "zh", "en", or "auto" for the system's.
void SCLanguageChoose(NSString *_Nullable choice);

// One text, or one array of texts in brackets of its own: SCText((@[...]), (@[...])).
#define SCText(chinese, english) (SCLanguageNow() == SCLanguageEnglish ? (english) : (chinese))

NS_ASSUME_NONNULL_END
