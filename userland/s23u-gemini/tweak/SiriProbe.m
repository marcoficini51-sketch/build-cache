// Loaded by ikernel as /var/jb/usr/lib/TweakInject.dylib into SpringBoard and foreground apps.
// Probe build: lists the Siri-related Objective-C classes and their speech/request methods,
// so the Gemini hooks target the names this iOS build really has.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <mach-o/dyld.h>

static BOOL interesting(NSString *s) {
    static NSArray *pfx; if (!pfx) pfx = @[@"AF", @"SRUI", @"SiriUI", @"SiriPresentation", @"SiriShared", @"SUIC", @"SiriAI", @"SAUI", @"SASpeech", @"SiriActivation", @"SBAssistant", @"SBSiri", @"Siri"];
    for (NSString *p in pfx) if ([s hasPrefix:p]) return YES;
    return NO;
}

static void dump(void) {
    NSString *proc = NSProcessInfo.processInfo.processName;
    NSMutableString *out = [NSMutableString stringWithFormat:@"# %@ pid %d\n", proc, getpid()];
    unsigned n = 0; Class *cls = objc_copyClassList(&n);
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"(?i)speech|recogni|utterance|request|response|speak|command|transcri|query|dialog|answer|result|glow|intelligence|edgelight|aura" options:0 error:nil];
    for (unsigned i = 0; i < n; i++) {
        NSString *name = NSStringFromClass(cls[i]);
        if (!interesting(name)) continue;
        [out appendFormat:@"%@ : %@  [%s]\n", name, NSStringFromClass(class_getSuperclass(cls[i])), class_getImageName(cls[i]) ?: "?"];
        unsigned m = 0; Method *ms = class_copyMethodList(cls[i], &m);
        for (unsigned j = 0; j < m; j++) {
            NSString *sel = NSStringFromSelector(method_getName(ms[j]));
            if ([re firstMatchInString:sel options:0 range:NSMakeRange(0, sel.length)])
                [out appendFormat:@"  - %@  %s\n", sel, method_getTypeEncoding(ms[j])];
        }
        free(ms);
    }
    free(cls);
    NSString *path = [NSString stringWithFormat:@"/var/mobile/s23u/probe-%@.txt", proc];
    [out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

__attribute__((constructor)) static void init(void) {
    NSString *proc = NSProcessInfo.processInfo.processName;
    if (![proc isEqualToString:@"SpringBoard"] && ![proc hasPrefix:@"Siri"]) return;
    // Siri frameworks load lazily: dump once now-ish and again after Siri has been used.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ dump(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ dump(); });
}
