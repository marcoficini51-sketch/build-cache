// Loaded by ikernel as /var/jb/usr/lib/TweakInject.dylib. In Voice Memos, 8 s after launch, tries the recording
// path step by step and writes every result to /var/mobile/s23u/miccheck.txt (diagnosis of "records nothing").
#import <AVFAudio/AVFAudio.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <AudioToolbox/AudioToolbox.h>

static NSMutableString *gOut;
static void say(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    [gOut appendString:[[NSString alloc] initWithFormat:fmt arguments:ap]]; [gOut appendString:@"\n"];
    va_end(ap);
    [gOut writeToFile:@"/var/mobile/s23u/miccheck.txt" atomically:NO encoding:NSUTF8StringEncoding error:nil];
}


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

__attribute__((constructor)) static void init(void) {
    // Unattended test: when /var/mobile/s23u/autotest exists, SpringBoard itself runs the check 40 s after it starts
    // (it is granted the microphone in TCC), writing miccheck.txt like Voice Memos does.
    if ([NSProcessInfo.processInfo.processName isEqualToString:@"SpringBoard"]) {
        if (![NSFileManager.defaultManager fileExistsAtPath:@"/var/mobile/s23u/autotest"]) return;
        gOut = [NSMutableString stringWithFormat:@"# SpringBoard pid %d\n", getpid()];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{ check(); });
        return;
    }
    if (![NSProcessInfo.processInfo.processName isEqualToString:@"VoiceMemos"]) return;
    gOut = [NSMutableString stringWithFormat:@"# VoiceMemos pid %d\n", getpid()];
    Method m = class_getInstanceMethod(NSError.class, @selector(initWithDomain:code:userInfo:));
    gOrigErr = (void *)method_setImplementation(m, (IMP)spyErr);
    if (![NSFileManager.defaultManager fileExistsAtPath:@"/var/mobile/s23u/miccheck-auto"]) return;  // spy only
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ check(); });
}
