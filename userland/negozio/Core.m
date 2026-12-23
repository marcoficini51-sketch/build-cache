#import "Core.h"
#import <CommonCrypto/CommonDigest.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

// libarchive ships with iOS and macOS, its headers do not ship with the SDK.
struct archive; struct archive_entry;
extern struct archive *archive_read_new(void);
extern int archive_read_support_format_zip(struct archive *);
extern int archive_read_open_filename(struct archive *, const char *, size_t);
extern int archive_read_next_header(struct archive *, struct archive_entry **);
extern int archive_read_data_into_fd(struct archive *, int);
extern const char *archive_error_string(struct archive *);
extern int archive_read_free(struct archive *);
extern const char *archive_entry_pathname(struct archive_entry *);
extern mode_t archive_entry_filetype(struct archive_entry *);
enum { ARCHIVE_EOF = 1, ARCHIVE_WARN = -20 };

NSString *const kInbox = @"/private/var/mobile/Media/iDroidInbox";

static NSString *str(id v) { return [v isKindOfClass:NSString.class] ? v : @""; }
static NSArray *arr(id v) { return [v isKindOfClass:NSArray.class] ? v : @[]; }
static BOOL https(NSString *s) { return [[NSURL URLWithString:s].scheme.lowercaseString isEqual:@"https"]; }

NSArray<NSDictionary *> *parseSource(NSData *json, NSString **sourceName) {
  id root = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
  if (![root isKindOfClass:NSDictionary.class] || ![root[@"apps"] isKindOfClass:NSArray.class]) return nil;
  if (sourceName) *sourceName = str(root[@"name"]);
  NSMutableArray *out = [NSMutableArray array];
  for (NSDictionary *a in root[@"apps"]) {
    if (![a isKindOfClass:NSDictionary.class]) continue;
    NSDictionary *v = arr(a[@"versions"]).firstObject;
    if (![v isKindOfClass:NSDictionary.class]) v = a;
    NSString *url = str(v[@"downloadURL"]), *ident = str(a[@"bundleIdentifier"]), *name = str(a[@"name"]);
    // Patreon links are for paying supporters only and give a web page here.
    if (!ident.length || !name.length || !https(url) || [[NSURL URLWithString:url].host hasSuffix:@"patreon.com"]) continue;
    NSMutableArray *shots = [NSMutableArray array];
    id s = a[@"screenshots"] ?: a[@"screenshotURLs"];
    if ([s isKindOfClass:NSDictionary.class]) s = s[@"iphone"];
    for (id one in arr(s)) {
      NSString *u = [one isKindOfClass:NSDictionary.class] ? str(one[@"imageURL"]) : str(one);
      if (https(u)) [shots addObject:u];
    }
    id size = v[@"size"];
    [out addObject:@{@"id": ident, @"name": name, @"dev": str(a[@"developerName"]), @"subtitle": str(a[@"subtitle"]),
                     @"desc": str(a[@"localizedDescription"]), @"icon": str(a[@"iconURL"]), @"version": str(v[@"version"]),
                     @"url": url, @"size": [size isKindOfClass:NSNumber.class] ? size : @0,
                     @"sha256": str(v[@"sha256"]).lowercaseString, @"shots": shots}];
  }
  return out;
}

BOOL wantedMember(NSString *name) {
  NSArray *parts = [name componentsSeparatedByString:@"/"];
  if (parts.count < 2 || ![parts[0] isEqual:@"Payload"]) return NO;
  for (NSString *p in parts)
    if ([p isEqual:@".."] || [p isEqual:@"."] || [p hasPrefix:@"._"]) return NO;
  return YES;
}

NSString *unpackIPA(NSString *ipa, NSString *dir) {
  struct archive *a = archive_read_new();
  archive_read_support_format_zip(a);
  NSString *why = nil;
  NSFileManager *fm = NSFileManager.defaultManager;
  BOOL any = NO;
  if (archive_read_open_filename(a, ipa.fileSystemRepresentation, 1 << 16) != 0) why = @"Il file non è un IPA valido.";
  while (!why) {
    @autoreleasepool {
      struct archive_entry *e;
      int r = archive_read_next_header(a, &e);
      if (r == ARCHIVE_EOF) break;
      if (r < ARCHIVE_WARN) { why = [NSString stringWithFormat:@"IPA danneggiato: %s", archive_error_string(a) ?: "?"]; break; }
      const char *c = archive_entry_pathname(e);
      NSString *name = c ? [NSString stringWithUTF8String:c] : nil;
      if (!name || !wantedMember(name)) continue;
      mode_t type = archive_entry_filetype(e);
      NSString *path = [dir stringByAppendingPathComponent:name];
      if (type == S_IFDIR) {
        if (![fm createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil]) why = @"Non riesco a creare le cartelle.";
      } else if (type == S_IFREG) {
        [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0755);
        if (fd < 0) { why = [NSString stringWithFormat:@"Non riesco a scrivere %@: %s", name, strerror(errno)]; break; }
        r = archive_read_data_into_fd(a, fd);
        if (close(fd) != 0 || r < ARCHIVE_WARN) why = @"Estrazione interrotta: spazio finito o IPA danneggiato.";
        any = YES;
      } else {
        why = @"L'IPA contiene collegamenti, non lo installo.";  // a link could lead writes outside dir
      }
    }
  }
  archive_read_free(a);
  return why ?: any ? why : @"Nel file non c'è nessuna app.";
}

NSString *queueIPA(NSString *ipa, NSString *inbox) {
  NSFileManager *fm = NSFileManager.defaultManager;
  if (![fm fileExistsAtPath:inbox]) return @"L'installatore di OneiOS non è attivo su questo iOS.";
  NSString *entry = [inbox stringByAppendingPathComponent:[@"negozio-" stringByAppendingString:NSUUID.UUID.UUIDString]];
  NSString *part = [entry stringByAppendingString:@".part"];
  NSString *why = [fm createDirectoryAtPath:part withIntermediateDirectories:NO attributes:nil error:nil]
      ? unpackIPA(ipa, part) : @"Non posso scrivere nella cartella dell'installatore.";
  if (!why && rename(part.fileSystemRepresentation, entry.fileSystemRepresentation) != 0) why = @"Non riesco a consegnare l'app.";
  if (why) { [fm removeItemAtPath:part error:nil]; return why; }
  // With no reader (installer not running) the app waits in the inbox for the next start.
  int fd = open([inbox stringByAppendingPathComponent:@".wake"].fileSystemRepresentation, O_WRONLY | O_NONBLOCK | O_CLOEXEC);
  if (fd >= 0) { (void)!write(fd, "x", 1); close(fd); }
  return nil;
}

NSString *sha256Of(NSString *file) {
  NSInputStream *in = [NSInputStream inputStreamWithFileAtPath:file];
  [in open];
  CC_SHA256_CTX c; CC_SHA256_Init(&c);
  uint8_t buf[1 << 16]; NSInteger n;
  while ((n = [in read:buf maxLength:sizeof buf]) > 0) CC_SHA256_Update(&c, buf, (CC_LONG)n);
  [in close];
  uint8_t d[CC_SHA256_DIGEST_LENGTH]; CC_SHA256_Final(d, &c);
  NSMutableString *s = [NSMutableString string];
  for (size_t i = 0; i < sizeof d; ++i) [s appendFormat:@"%02x", d[i]];
  return n < 0 ? @"" : s;
}
