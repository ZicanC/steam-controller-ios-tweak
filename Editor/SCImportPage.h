// SCImportPage — a controller layout from Steam, before it is used: what was taken over, what
// is done in another way here, and what was left out.

#import "SCEditor.h"

NS_ASSUME_NONNULL_BEGIN

@interface SCImportPage : SCEditorPage
// Whether the text is such a layout: a .vdf file of Steam's.
+ (BOOL)knows:(NSString *)text;
// nil if it is too damaged to say anything about, or not all there.
- (nullable instancetype)initWithEditor:(SCEditor *)editor text:(NSString *)text;
@end

NS_ASSUME_NONNULL_END
