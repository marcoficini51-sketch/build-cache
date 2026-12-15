// Loaded by ikernel as /var/jb/usr/lib/TweakInject.dylib. In Voice Memos, 8 s after launch, tries the recording
// path step by step and writes every result to /var/mobile/s23u/miccheck.txt (diagnosis of "records nothing").
#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <AudioToolbox/AudioToolbox.h>

static NSMutableString *gOut;
static NSString *gPath = @"/var/mobile/s23u/miccheck.txt";
static BOOL gAllLogs;  // cameracaptured: every os_log line that talks about audio
static void say(NSString *fmt, ...) {
    if (!gOut) return;
    va_list ap; va_start(ap, fmt);
    @synchronized (gOut) {
    [gOut appendString:[[NSString alloc] initWithFormat:fmt arguments:ap]]; [gOut appendString:@"\n"];
    va_end(ap);
    [gOut writeToFile:gPath atomically:NO encoding:NSUTF8StringEncoding error:nil];
    }
}

// Voice Memos' own os_log lines ("%s -- Recording failed - error: %@"), decoded from os_log's argument buffer:
// header 2 bytes, then items of {descriptor, size, data}; descriptor >> 4: 0 scalar, 2 C string, 4 object.
#include <os/log.h>
extern void _os_log_impl(void *dso, os_log_t log, os_log_type_t type, const char *format, uint8_t *buf, uint32_t size);
static void my_os_log_impl(void *dso, os_log_t log, os_log_type_t type, const char *format, uint8_t *buf, uint32_t size) {
    static __thread BOOL inside;
    if (gOut && !inside && format && (gAllLogs ? (strcasestr(format, "audio") || strcasestr(format, "mic") || strcasestr(format, "source")) : strstr(format, " -- ") != NULL)) {
        inside = YES;
        NSMutableString *a = [NSMutableString string];
        uint32_t i = 2;
        for (int n = 0; buf && size > 1 && n < buf[1] && i + 2 <= size; n++) {
            uint8_t d = buf[i], sz = buf[i + 1]; i += 2;
            if (i + sz > size) break;
            uint64_t v = 0; memcpy(&v, buf + i, sz < 8 ? sz : 8);
            int kind = d >> 4;
            if (kind == 4 && sz == 8 && v) [a appendFormat:@" | %@", (__bridge id)(void *)v];
            else if (kind == 2 && sz == 8 && v) [a appendFormat:@" | %s", (const char *)v];
            else [a appendFormat:@" | 0x%llx", v];
            i += sz;
        }
        say(@"LOG %d %s%@", type, format, a);
        inside = NO;
    }
    _os_log_impl(dso, log, type, format, buf, size);
}
__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *r, *o; } kInterpose[] = {
    {(const void *)my_os_log_impl, (const void *)_os_log_impl}};


// Error spy: every NSError Voice Memos makes, with its domain, code, text and the frames that made it.
static id (*gOrigErr)(id, SEL, NSErrorDomain, NSInteger, NSDictionary *);
static id spyErr(id self, SEL sel, NSErrorDomain d, NSInteger c, NSDictionary *u) {
    static __thread BOOL inside;
    if (!inside && gOut) {
        inside = YES;
        NSArray *st = NSThread.callStackSymbols;
        NSRange r = NSMakeRange(1, MIN((NSUInteger)6, st.count > 1 ? st.count - 1 : 0));
        say(@"ERROR %@ %ld %@\n   %@", d, (long)c, u, [[st subarrayWithRange:r] componentsJoinedByString:@"\n   "]);
        inside = NO;
    }
    return gOrigErr(self, sel, d, c, u);
}

// Record-path spy: the entry points a recording goes through, with who called them.
static NSString *stack(void) {
    NSArray *st = NSThread.callStackSymbols;
    NSRange r = NSMakeRange(2, MIN((NSUInteger)8, st.count > 2 ? st.count - 2 : 0));
    return [[st subarrayWithRange:r] componentsJoinedByString:@"\n   "];
}
#define HOOK(cls, sel, imp, orig) do { Method mm = class_getInstanceMethod(cls, sel); \
    if (mm) orig = (void *)method_setImplementation(mm, (IMP)imp); else say(@"no %@", NSStringFromSelector(sel)); } while (0)
static BOOL (*oActOpt)(id, SEL, BOOL, NSUInteger, NSError **);
static BOOL hActOpt(id s, SEL c, BOOL a, NSUInteger o, NSError **e) {
    BOOL r = oActOpt(s, c, a, o, e); say(@"SESSION setActive:%d opt %lu -> %d %@\n   %@", a, (unsigned long)o, r, e ? *e : nil, stack()); return r; }
static BOOL (*oCat)(id, SEL, NSString *, NSString *, NSUInteger, NSError **);
static BOOL hCat(id s, SEL c, NSString *cat, NSString *mode, NSUInteger o, NSError **e) {
    BOOL r = oCat(s, c, cat, mode, o, e); say(@"SESSION setCategory %@ mode %@ opt %lu -> %d %@", cat, mode, (unsigned long)o, r, e ? *e : nil); return r; }
static BOOL (*oEng)(id, SEL, NSError **);
static BOOL hEng(id s, SEL c, NSError **e) {
    BOOL r = oEng(s, c, e); say(@"ENGINE start -> %d %@ input %@\n   %@", r, e ? *e : nil, [[s inputNode] inputFormatForBus:0], stack()); return r; }
static void (*oCapStart)(id, SEL);
static void hCapStart(id s, SEL c) { say(@"CAPTURE startRunning inputs %@\n   %@", [s inputs], stack()); oCapStart(s, c); say(@"CAPTURE running %d", [s isRunning]); }
static void (*oCapStop)(id, SEL);
static void hCapStop(id s, SEL c) { say(@"CAPTURE stopRunning\n   %@", stack()); oCapStop(s, c); }
static id (*oExc)(id, SEL, NSString *, NSString *, NSDictionary *);
static id hExc(id s, SEL c, NSString *n, NSString *r, NSDictionary *u) { say(@"EXCEPTION %@: %@\n   %@", n, r, stack()); return oExc(s, c, n, r, u); }
static void (*oEngStop)(id, SEL);
static void hEngStop(id s, SEL c) { say(@"ENGINE stop\n   %@", stack()); oEngStop(s, c); }
static void installSpy(void) {
    HOOK(AVAudioSession.class, @selector(setActive:withOptions:error:), hActOpt, oActOpt);
    HOOK(AVAudioSession.class, @selector(setCategory:mode:options:error:), hCat, oCat);
    HOOK(AVAudioEngine.class, @selector(startAndReturnError:), hEng, oEng);
    HOOK(AVAudioEngine.class, @selector(stop), hEngStop, oEngStop);
    Class cap = NSClassFromString(@"AVCaptureSession");
    if (cap) { HOOK(cap, @selector(startRunning), hCapStart, oCapStart); HOOK(cap, @selector(stopRunning), hCapStop, oCapStop); }
    HOOK(NSException.class, @selector(initWithName:reason:userInfo:), hExc, oExc);
    say(@"spy installed");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{
        say(@"AUDIO default %@", [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeAudio]);
        AVCaptureDeviceDiscoverySession *ds = [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeMicrophone]
            mediaType:AVMediaTypeAudio position:AVCaptureDevicePositionUnspecified];
        say(@"AUDIO discovered %@", ds.devices);
        say(@"VIDEO default %@", [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo]);
        for (NSString *cn in @[@"AVCaptureFigAudioDevice", @"AVCaptureDevice"]) {
            Class k = NSClassFromString(cn); unsigned n = 0;
            Method *ms = class_copyMethodList(object_getClass(k), &n);
            NSMutableArray *names = [NSMutableArray array];
            for (unsigned i = 0; i < n; i++) { NSString *x = NSStringFromSelector(method_getName(ms[i])); if ([x.lowercaseString containsString:@"audio"] || [cn hasPrefix:@"AVCaptureFig"]) [names addObject:x]; }
            free(ms);
            say(@"CLASS %@ %@", cn, names);
        }
    });
}

static void check(void) {
    AVAudioSession *s = AVAudioSession.sharedInstance;
    NSError *e = nil;
    say(@"recordPermission %ld (granted=%ld)", (long)s.recordPermission, (long)AVAudioSessionRecordPermissionGranted);
    say(@"inputAvailable %d", s.isInputAvailable);
    say(@"availableInputs %@", s.availableInputs);
    BOOL ok = [s setCategory:AVAudioSessionCategoryPlayAndRecord error:&e];
    say(@"setCategory PlayAndRecord %d %@", ok, e); e = nil;
    ok = [s setActive:YES error:&e];
    say(@"setActive %d %@", ok, e); e = nil;
    say(@"route %@", s.currentRoute);
    say(@"inputAvailable %d rate %.0f inCh %ld", s.isInputAvailable, s.sampleRate, (long)s.inputNumberOfChannels);
    for (AVAudioSessionPortDescription *p in s.availableInputs)
        for (AVAudioSessionDataSourceDescription *d in p.dataSources)
            say(@"source %@ id %@ patterns %@", d.dataSourceName, d.dataSourceID, d.supportedPolarPatterns);
    // The same recorder in three modes: Default (iOS's mic DSP), Measurement (no DSP), VoiceChat.
    NSArray *modes = @[AVAudioSessionModeDefault, AVAudioSessionModeMeasurement, AVAudioSessionModeVoiceChat];
    for (NSString *m in modes) {
        NSError *me = nil;
        say(@"mode %@: set %d %@", m, [s setCategory:AVAudioSessionCategoryPlayAndRecord mode:m options:0 error:&me], me);
        NSString *path = [NSString stringWithFormat:@"/var/mobile/s23u/miccheck-%@.caf", m];
        AVAudioRecorder *r = [[AVAudioRecorder alloc] initWithURL:[NSURL fileURLWithPath:path] settings:@{AVFormatIDKey: @(kAudioFormatLinearPCM), AVSampleRateKey: @48000, AVNumberOfChannelsKey: @1} error:&me];
        r.meteringEnabled = YES;
        [r record];
        float peak = -200;
        for (int k = 0; k < 20; k++) { usleep(100000); [r updateMeters]; peak = MAX(peak, [r peakPowerForChannel:0]); }
        say(@"mode %@: recording %d time %.2f peak %.1f dB route %@", m, r.isRecording, r.currentTime, peak, s.currentRoute.inputs.firstObject.selectedDataSource.dataSourceName);
        [r stop];
    }
    say(@"done");
}


// cameracaptured: what sources each client asks for, and what the source table holds
static id (*oCopy3)(id, SEL, int, id, BOOL);
static id hCopy3(id self, SEL sel, int type, id tok, BOOL bc) {
    id r = oCopy3(self, sel, type, tok, bc);
    say(@"copySourcesWithType %d -> %lu: %@", type, (unsigned long)[(NSArray *)r count], r);
    static BOOL dumped;
    if (type == 2 && !dumped) {
        dumped = YES;
        unsigned n = 0; Ivar *iv = class_copyIvarList(object_getClass(self), &n);
        for (unsigned i = 0; i < n; i++) {
            const char *t = ivar_getTypeEncoding(iv[i]);
            NSString *v = @"";
            if (t && t[0] == '@') { id o = object_getIvar(self, iv[i]); v = o ? [NSString stringWithFormat:@"%@ %@", [o class], [o respondsToSelector:@selector(count)] ? @([o count]) : @""] : @"nil"; }
            else if (t && t[0] == '^') { v = [NSString stringWithFormat:@"%p", *(void **)((char *)(__bridge void *)self + ivar_getOffset(iv[i]))]; }
            else if (t && (t[0] == 'B' || t[0] == 'c')) { v = [NSString stringWithFormat:@"%d", *((char *)(__bridge void *)self + ivar_getOffset(iv[i]))]; }
            say(@"  ivar %s %s = %@", ivar_getName(iv[i]), t, v);
        }
        free(iv);
    }
    return r;
}
static id (*oCopy1)(id, SEL, int);
static id hCopy1(id self, SEL sel, int type) {
    id r = oCopy1(self, sel, type);
    say(@"copySourcesWithType(1) %d -> %lu", type, (unsigned long)[(NSArray *)r count]);
    return r;
}
static void camHooks(void) {
    Class m = NSClassFromString(@"FigCaptureSourceManager");
    Method a = class_getInstanceMethod(m, NSSelectorFromString(@"copySourcesWithType:clientAuditToken:clientIsBincompat:"));
    Method b = class_getInstanceMethod(m, NSSelectorFromString(@"copySourcesWithType:"));
    if (a) oCopy3 = (void *)method_setImplementation(a, (IMP)hCopy3);
    if (b) oCopy1 = (void *)method_setImplementation(b, (IMP)hCopy1);
    say(@"cam hooks %d %d", a != NULL, b != NULL);
}
static void camBackings(void) {
    id p = [NSClassFromString(@"FigCaptureSourceBackingsProvider") performSelector:NSSelectorFromString(@"sharedCaptureSourceBackingsProvider")];
    for (id b in [p performSelector:NSSelectorFromString(@"sourceBackings")])
        say(@"backing %@", b);
}
__attribute__((constructor)) static void init(void) {
    // Unattended test: when /var/mobile/s23u/autotest exists, SpringBoard itself runs the check 40 s after it starts
    // (it is granted the microphone in TCC), writing miccheck.txt like Voice Memos does.
    if ([NSProcessInfo.processInfo.processName isEqualToString:@"SpringBoard"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{
            // asks cameracaptured for the capture mic, so its probe logs why there is none
            Class fa = NSClassFromString(@"AVCaptureFigAudioDevice");
            NSMutableString *ms = [NSMutableString stringWithString:@"AVCaptureFigAudioDevice:"];
            for (int meta = 0; meta < 2; meta++) {
                unsigned k = 0; Method *mm = class_copyMethodList(meta ? object_getClass((id)fa) : fa, &k);
                for (unsigned j = 0; j < k; j++) [ms appendFormat:@" %c%s %s", meta ? '+' : '-', sel_getName(method_getName(mm[j])), method_getTypeEncoding(mm[j])];
                free(mm);
            }
            SEL ns = NSSelectorFromString(@"_newFigCaptureSources");
            if ([fa respondsToSelector:ns]) {
                CFArrayRef src = ((CFArrayRef (*)(id, SEL))objc_msgSend)((id)fa, ns);
                [ms appendFormat:@"\n_newFigCaptureSources -> %ld", src ? (long)CFArrayGetCount(src) : -1L];
            }
            [[ms stringByAppendingString:@"\n"] writeToFile:@"/var/mobile/s23u/figaudio.txt" atomically:YES encoding:NSUTF8StringEncoding error:nil];
            AVCaptureDevice *d = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeAudio];
            NSString *t = [NSString stringWithFormat:@"%@ SpringBoard capture mic: %@\n", NSDate.date, d];
            NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:@"/var/mobile/s23u/gemini.txt"];
            [h seekToEndOfFile]; [h writeData:[t dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
        });
        if (![NSFileManager.defaultManager fileExistsAtPath:@"/var/mobile/s23u/autotest"]) return;
        gOut = [NSMutableString stringWithFormat:@"# SpringBoard pid %d\n", getpid()];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{ check(); });
        return;
    }
    if ([NSProcessInfo.processInfo.processName isEqualToString:@"cameracaptured"]) {
        gPath = @"/var/mobile/s23u/camcap.txt"; gAllLogs = YES;
        gOut = [NSMutableString stringWithFormat:@"# cameracaptured pid %d uid %d\n", getpid(), getuid()];
        Method m = class_getInstanceMethod(NSError.class, @selector(initWithDomain:code:userInfo:));
        gOrigErr = (void *)method_setImplementation(m, (IMP)spyErr);
        say(@"start");
        camHooks();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{
            unsigned n = 0; Class *all = objc_copyClassList(&n);
            for (unsigned i = 0; i < n; i++) {
                const char *cn = class_getName(all[i]);
                const char *img = class_getImageName(all[i]);
                if (!img || !strstr(img, "CMCapture") || !(strcasestr(cn, "audio") || strcasestr(cn, "mic") || strcasestr(cn, "SourceManager") || strcasestr(cn, "CaptureSource"))) continue;
                NSMutableString *m = [NSMutableString stringWithFormat:@"CLASS %s :", cn];
                for (int meta = 0; meta < 2; meta++) {
                    unsigned k = 0; Method *ms = class_copyMethodList(meta ? object_getClass((id)all[i]) : all[i], &k);
                    for (unsigned j = 0; j < k; j++) [m appendFormat:@" %c%s", meta ? '+' : '-', sel_getName(method_getName(ms[j]))];
                    free(ms);
                }
                say(@"%@", m);
            }
            free(all);
            say(@"classes done");
            camBackings();
        });
        return;
    }
    if ([NSProcessInfo.processInfo.processName isEqualToString:@"assistantd"]) {
        gPath = @"/var/mobile/s23u/assistantd.txt";
        gOut = [NSMutableString stringWithFormat:@"# assistantd pid %d uid %d\n", getpid(), getuid()];
        Method m = class_getInstanceMethod(NSError.class, @selector(initWithDomain:code:userInfo:));
        gOrigErr = (void *)method_setImplementation(m, (IMP)spyErr);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{
            unsigned n = 0; Class *all = objc_copyClassList(&n);
            for (unsigned i = 0; i < n; i++) {
                const char *cn = class_getName(all[i]);
                if (!(strstr(cn, "Connection") || strstr(cn, "Request") || strstr(cn, "Peer") || strstr(cn, "Server") || strstr(cn, "Ace") || strstr(cn, "Session"))) continue;
                const char *img = class_getImageName(all[i]);
                if (!img || !(strstr(img, "Assistant") || strstr(img, "Siri") || strstr(img, "assistantd"))) continue;
                NSMutableString *m2 = [NSMutableString stringWithFormat:@"CLASS %s [%s] :", cn, strrchr(img, '/') ? strrchr(img, '/') + 1 : img];
                for (int meta = 0; meta < 2; meta++) {
                    unsigned k = 0; Method *ms = class_copyMethodList(meta ? object_getClass((id)all[i]) : all[i], &k);
                    for (unsigned j = 0; j < k; j++) [m2 appendFormat:@" %c%s", meta ? '+' : '-', sel_getName(method_getName(ms[j]))];
                    free(ms);
                }
                say(@"%@", m2);
            }
            free(all);
            say(@"classes done");
        });
        return;
    }
    if (![NSProcessInfo.processInfo.processName isEqualToString:@"VoiceMemos"]) return;
    gOut = [NSMutableString stringWithFormat:@"# VoiceMemos pid %d\n", getpid()];
    Method m = class_getInstanceMethod(NSError.class, @selector(initWithDomain:code:userInfo:));
    gOrigErr = (void *)method_setImplementation(m, (IMP)spyErr);
    installSpy();
    if (![NSFileManager.defaultManager fileExistsAtPath:@"/var/mobile/s23u/miccheck-auto"]) return;  // spy only
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ check(); });
}
