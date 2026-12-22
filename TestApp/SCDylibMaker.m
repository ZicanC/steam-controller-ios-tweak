// SCDylibMaker — see SCDylibMaker.h.

#import "SCDylibMaker.h"

#import <mach-o/loader.h>

#import "SCLanguage.h"

#include "SCEmbeddedSettings.h"

static const NSUInteger kMagicLength = sizeof(SC_EMBEDDED_MAGIC) - 1;

// Where the settings block starts, or NSNotFound; `count` is how many blocks there are.
static NSUInteger findBlock(NSData *dylib, NSUInteger *count) {
    NSData *magic = [NSData dataWithBytes:SC_EMBEDDED_MAGIC length:kMagicLength];
    NSUInteger first = NSNotFound, found = 0;
    NSRange search = NSMakeRange(0, dylib.length);
    while (search.length >= magic.length) {
        NSRange hit = [dylib rangeOfData:magic options:0 range:search];
        if (hit.location == NSNotFound) break;
        if (first == NSNotFound) first = hit.location;
        found++;
        NSUInteger next = hit.location + 1;
        search = NSMakeRange(next, dylib.length - next);
    }
    if (count) *count = found;
    return first;
}

// Removes the code signature from a thin 64-bit Mach-O in place: the LC_CODE_SIGNATURE
// command, the signature bytes at the end of __LINKEDIT, and their share of __LINKEDIT.
//
// Why: writing the settings changes one page, and the signature the template carries
// (ours, or the one LiveContainer or a sideloading tool gave it) then has one wrong page
// hash. LiveContainer decides whether to sign a tweak by asking the kernel whether its
// signature is valid, a check that does not hash pages, so it would leave such a copy as it
// is, and iOS would kill the game the moment the tweak reads that page. Without any
// signature the check fails, and LiveContainer signs the copy before the game starts.
// Returns NO (and leaves `data` alone) when the layout is not what this expects.
static BOOL stripCodeSignature(NSMutableData *data, NSString **error) {
    if (data.length < sizeof(struct mach_header_64)) { if (error) *error = SCText(@"文件太小，不是插件。", @"The file is too small to be the tweak."); return NO; }
    uint8_t *base = data.mutableBytes;
    struct mach_header_64 *header = (struct mach_header_64 *)base;
    if (header->magic != MH_MAGIC_64) {
        if (error) *error = SCText(@"插件不是单一架构的 64 位文件，无法处理签名。", @"The tweak is not a 64-bit file for one architecture, so its signature cannot be removed.");
        return NO;
    }
    uint64_t commandsEnd = sizeof(*header) + (uint64_t)header->sizeofcmds;
    if (commandsEnd > data.length) { if (error) *error = SCText(@"插件的文件头已损坏。", @"The header of the tweak is damaged."); return NO; }

    struct linkedit_data_command *signature = NULL;
    struct segment_command_64 *linkedit = NULL;
    uint8_t *cursor = base + sizeof(*header);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        struct load_command *command = (struct load_command *)cursor;
        if (cursor + sizeof(*command) > base + commandsEnd || command->cmdsize < sizeof(*command) ||
            cursor + command->cmdsize > base + commandsEnd) {
            if (error) *error = SCText(@"插件的加载命令已损坏。", @"The load commands of the tweak are damaged.");
            return NO;
        }
        if (command->cmd == LC_CODE_SIGNATURE && command->cmdsize >= sizeof(*signature)) {
            signature = (struct linkedit_data_command *)command;
        } else if (command->cmd == LC_SEGMENT_64 && command->cmdsize >= sizeof(*linkedit) &&
                   strncmp(((struct segment_command_64 *)command)->segname, SEG_LINKEDIT, 16) == 0) {
            linkedit = (struct segment_command_64 *)command;
        }
        cursor += command->cmdsize;
    }
    if (!signature) return YES;                         // nothing to remove
    uint64_t start = signature->dataoff, end = start + signature->datasize;
    if (!linkedit || end > data.length || start < linkedit->fileoff || end > linkedit->fileoff + linkedit->filesize ||
        end != linkedit->fileoff + linkedit->filesize) {
        // The signature is not the last thing in the file, as codesign always places it.
        if (error) *error = SCText(@"插件的签名不在预期的位置，无法去掉。", @"The signature of the tweak is not where it should be and cannot be removed.");
        return NO;
    }

    // The command goes, and the ones after it move up.
    uint32_t removed = signature->cmdsize;
    uint8_t *after = (uint8_t *)signature + removed;
    memmove(signature, after, (size_t)(base + commandsEnd - after));
    memset(base + commandsEnd - removed, 0, removed);
    header->ncmds -= 1;
    header->sizeofcmds -= removed;
    // __LINKEDIT ends where the signature began. (The command moved if it came after the
    // signature command, so find it again.)
    cursor = base + sizeof(*header);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        struct load_command *command = (struct load_command *)cursor;
        if (command->cmd == LC_SEGMENT_64 && strncmp(((struct segment_command_64 *)command)->segname, SEG_LINKEDIT, 16) == 0) {
            struct segment_command_64 *segment = (struct segment_command_64 *)command;
            segment->filesize = start - segment->fileoff;
            const uint64_t page = 0x4000;
            segment->vmsize = (segment->filesize + page - 1) / page * page;
        }
        cursor += command->cmdsize;
    }
    data.length = (NSUInteger)start;
    return YES;
}

@implementation SCDylibMaker

+ (NSUInteger)capacity { return SC_EMBEDDED_CAPACITY - kMagicLength - 1; }

+ (NSData *)configuredDylibFromTemplate:(NSData *)templateDylib settings:(NSString *)text error:(NSString **)error {
    NSUInteger count = 0;
    NSUInteger start = findBlock(templateDylib, &count);
    if (count != 1) {
        if (error) *error = count == 0 ? SCText(@"这个文件里没有设置区（不是本插件，或者版本太旧）。", @"This file has no place for settings (it is not this tweak, or too old).")
                                       : SCText(@"这个文件里有不止一个设置区，无法确定写在哪里。", @"This file has more than one place for settings, and it is not clear which one to write to.");
        return nil;
    }
    if (start + SC_EMBEDDED_CAPACITY > templateDylib.length) {
        if (error) *error = SCText(@"设置区不完整（文件被截断了？）。", @"The place for settings is not complete (has the file been cut short?).");
        return nil;
    }
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (memchr(bytes.bytes, 0, bytes.length)) {
        if (error) *error = SCText(@"设置里有不可见的零字符。", @"The settings contain an invisible null character.");
        return nil;
    }
    if (bytes.length > [self capacity]) {
        if (error) *error = [NSString stringWithFormat:SCText(@"设置太长：%lu 字节，最多 %lu 字节。", @"The settings are too long: %lu bytes of %lu."),
                                                       (unsigned long)bytes.length, (unsigned long)[self capacity]];
        return nil;
    }
    NSMutableData *copy = [templateDylib mutableCopy];
    uint8_t *block = (uint8_t *)copy.mutableBytes + start;
    // The template may itself be a configured copy: clear the old text first.
    memset(block + kMagicLength, 0, SC_EMBEDDED_CAPACITY - kMagicLength);
    memcpy(block + kMagicLength, bytes.bytes, bytes.length);
    if (!stripCodeSignature(copy, error)) return nil;
    return copy;
}

+ (NSString *)settingsInDylib:(NSData *)dylib {
    NSUInteger count = 0;
    NSUInteger start = findBlock(dylib, &count);
    if (count != 1 || start + SC_EMBEDDED_CAPACITY > dylib.length) return nil;
    const char *text = (const char *)dylib.bytes + start + kMagicLength;
    size_t length = strnlen(text, SC_EMBEDDED_CAPACITY - kMagicLength);
    return [[NSString alloc] initWithBytes:text length:length encoding:NSUTF8StringEncoding] ?: @"";
}

@end
