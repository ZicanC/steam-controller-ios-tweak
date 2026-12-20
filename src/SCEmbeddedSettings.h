// The block of settings a copy of the dylib can carry inside itself.
//
// The tweak reserves SC_EMBEDDED_CAPACITY bytes in its data segment, starting with
// SC_EMBEDDED_MAGIC and then empty. The test app makes a configured copy of the dylib by
// finding the magic in the file and writing settings text (SCTweak.conf format) after it,
// followed by a zero byte, and removes the copy's code signature. A signature left in place
// would still pass LiveContainer's check (which does not hash pages) and iOS would kill the
// game when the changed page is read; with no signature, LiveContainer signs the copy itself
// before the game starts.
//
// The magic appears in the dylib exactly once, in the reserved block: the tweak's code only
// ever uses its length, never the text.

#ifndef SC_EMBEDDED_SETTINGS_H
#define SC_EMBEDDED_SETTINGS_H

#define SC_EMBEDDED_MAGIC    "SCTWEAK-EMBEDDED-SETTINGS-1\n"
#define SC_EMBEDDED_CAPACITY 8192     // the whole block: magic, text and the closing zero byte

#endif
