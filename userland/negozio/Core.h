#import <Foundation/Foundation.h>
extern NSString *const kInbox;
// The apps of an AltStore-format source: {id, name, dev, subtitle, desc, icon, version, url, size, sha256, shots}.
NSArray<NSDictionary *> *parseSource(NSData *json, NSString **sourceName);
// Whether an archive member may be written below the unpack directory: Payload/..., no "..", no macOS leftovers.
BOOL wantedMember(NSString *name);
// Unpacks the IPA's Payload into dir. nil, or what went wrong.
NSString *unpackIPA(NSString *ipa, NSString *dir);
// Hands an IPA to idroid-installd through its inbox. nil, or what went wrong.
NSString *queueIPA(NSString *ipa, NSString *inbox);
NSString *sha256Of(NSString *file);
