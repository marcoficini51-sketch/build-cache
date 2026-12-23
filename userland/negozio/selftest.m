// macOS: selftest GOOD.ipa LINK.ipa SOURCE.json...
#import "Core.h"
#include <assert.h>
int main(int argc, char **argv) {
  @autoreleasepool {
    assert(wantedMember(@"Payload/A.app/Info.plist"));
    for (NSString *bad in @[@"/Payload/a", @"Payload/../../x", @"Payload/A.app/../../../x", @"Other/x", @"Payload", @"Payload/._A.app"])
      assert(!wantedMember(bad));
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *inbox = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    assert(queueIPA(@(argv[1]), inbox));  // no installer
    [fm createDirectoryAtPath:inbox withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *why = queueIPA(@(argv[1]), inbox);
    if (why) { NSLog(@"%@", why); return 1; }
    NSArray *got = [fm contentsOfDirectoryAtPath:inbox error:nil];
    assert(got.count == 1 && ![got[0] hasSuffix:@".part"]);
    NSString *app = [[inbox stringByAppendingPathComponent:got[0]] stringByAppendingPathComponent:@"Payload/A.app/A"];
    assert([[NSString stringWithContentsOfFile:app encoding:NSUTF8StringEncoding error:nil] isEqual:@"hello"]);
    assert(queueIPA(@(argv[2]), inbox) && [fm contentsOfDirectoryAtPath:inbox error:nil].count == 1);  // refused, cleaned up
    assert([sha256Of(app) isEqual:@"2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"]);
    assert(!parseSource([@"[]" dataUsingEncoding:4], NULL));
    for (int i = 3; i < argc; ++i) {
      NSString *name = nil;
      NSArray *apps = parseSource([NSData dataWithContentsOfFile:@(argv[i])], &name);
      NSLog(@"%s: %@, %lu app", argv[i], name, (unsigned long)apps.count);
      assert(apps.count);
    }
    NSLog(@"selftest ok");
  }
}
