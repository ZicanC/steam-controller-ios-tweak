// SCForm — a table page described by data: sections of rows with a value, a switch, a
// slider, a gear menu. The editor's pages only say what is on them.

#import <UIKit/UIKit.h>

#import "SCEditorNames.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^SCRowAction)(UIView *source);

@interface SCRow : NSObject

+ (instancetype)title:(NSString *)title value:(nullable NSString *)value action:(nullable SCRowAction)action;
// Leads to another page.
+ (instancetype)title:(NSString *)title value:(nullable NSString *)value opens:(UIViewController *_Nullable (^)(void))page from:(UIViewController *)from;
+ (instancetype)button:(NSString *)title action:(SCRowAction)action;
+ (instancetype)title:(NSString *)title on:(BOOL)on toggled:(void (^)(BOOL on))toggled;
// `slid` is called while the slider moves, and once more with `finished` when it is let go.
+ (instancetype)title:(NSString *)title number:(double)number from:(double)minimum to:(double)maximum step:(double)step
                 text:(NSString * (^)(double number))text slid:(void (^)(double number, BOOL finished))slid;
+ (instancetype)view:(UIView *)view height:(CGFloat)height;

@property (nonatomic, copy, nullable) NSString *title;
@property (nonatomic, copy, nullable) NSString *detail;         // smaller, under the title
@property (nonatomic, copy, nullable) NSString *value;          // at the right
@property (nonatomic, copy, nullable) NSString *symbol;         // SF Symbol at the left
@property (nonatomic, copy, nullable) NSString *identifier;     // for UI tests
@property (nonatomic, copy, nullable) SCRowAction action;
@property (nonatomic) BOOL leads;           // shows the arrow of a row that opens a page
@property (nonatomic) BOOL checked;
@property (nonatomic) BOOL dimmed;          // there, but with nothing to do or to show yet
@property (nonatomic) BOOL placeholder;     // `value` is only an invitation to choose one
@property (nonatomic) BOOL buttonLike, destructive;
@property (nonatomic) BOOL changed;         // the value differs from its default and stands out
@property (nonatomic, copy, nullable) void (^reset)(void);      // "back to the default", offered while `changed`
@property (nonatomic, copy, nullable) NSString *resetName;      // for VoiceOver, where it goes back to something else
@property (nonatomic) BOOL hasGear;         // dimmed without a `gearMenu` and `gearAction`
@property (nonatomic, nullable) UIMenu *gearMenu;
@property (nonatomic, copy, nullable) SCRowAction gearAction;

@property (nonatomic, copy, nullable) void (^toggled)(BOOL on);
@property (nonatomic) BOOL on;

@property (nonatomic, copy, nullable) void (^slid)(double number, BOOL finished);
@property (nonatomic, copy, nullable) NSString *(^text)(double number);
@property (nonatomic) double number, minimum, maximum, step;
// What can be typed in, or be reached with the buttons: `minimum` and `maximum` unless set.
@property (nonatomic) double typedMinimum, typedMaximum;

@property (nonatomic, nullable) UIView *view;
@property (nonatomic) CGFloat viewHeight;

@end

@interface SCFormSection : NSObject
+ (instancetype)header:(nullable NSString *)header footer:(nullable NSString *)footer rows:(NSArray<SCRow *> *)rows;
@property (nonatomic, copy, nullable) NSString *header, *footer;
@property (nonatomic, copy) NSArray<SCRow *> *rows;
@end

@interface SCFormController : UITableViewController

// What is on the page now. To be overridden.
- (NSArray<SCFormSection *> *)buildSections;
// Builds it again and shows it. Also done each time the page appears.
- (void)reload;

- (void)push:(UIViewController *)page;
- (void)alert:(NSString *)title message:(nullable NSString *)message;
- (void)confirm:(NSString *)title message:(nullable NSString *)message action:(NSString *)action destructive:(BOOL)destructive
           then:(void (^)(void))then;
// Asks for a line of text on the system keyboard. `done` is not called when it is cancelled.
- (void)ask:(NSString *)title message:(nullable NSString *)message text:(nullable NSString *)text numeric:(BOOL)numeric
       done:(void (^)(NSString *text))done;
// Around it. For a host whose window normally keeps out of the way of the keyboard.
- (void)willType;
- (void)didType;

@end

NS_ASSUME_NONNULL_END
