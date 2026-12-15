#import "GeminiCore.h"

@implementation GeminiCore
+ (instancetype)shared {
    static GeminiCore *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s = [GeminiCore new];
        s.model = GEMINI_DEFAULT_MODEL;
        s.systemPrompt = @"You are Gemini, Google's AI assistant, answering through the voice assistant of the user's iPhone. "
                          "Answer exactly as the Gemini app would: accurate, helpful, smart and natural, in the user's language. "
                          "Use Google Search for anything current (news, weather, sports, prices, times, places). "
                          "Your answer is read aloud: no markdown, no lists, no emoji, no links; keep it to what a person would say, "
                          "a few sentences unless the user asks for more.";
    });
    return s;
}

- (NSString *)apiKey {
    NSString *k = [NSString stringWithContentsOfFile:GEMINI_KEY_PATH encoding:NSUTF8StringEncoding error:nil];
    k = [k stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return k.length ? k : nil;
}

- (void)askAudio:(NSData *)wav completion:(void (^)(NSString *, NSError *))completion {
    // Conversation memory: the last turns, forgotten after 5 minutes of silence.
    static NSMutableArray *turns; static NSDate *last;
    if (!turns || -[last timeIntervalSinceNow] > 300) turns = [NSMutableArray array];
    last = NSDate.date;
    NSArray *history = [turns copy];
    [self ask:@"Answer what I said in this recording. Start your reply with one line 'Q: ' and the exact words I said, then a new line, then your answer."
      history:history audio:wav completion:^(NSString *text, NSError *err) {
        if (!text) { completion(nil, err); return; }
        NSString *q = nil, *a = text;
        if ([text hasPrefix:@"Q:"]) {
            NSRange nl = [text rangeOfString:@"\n"];
            q = [[text substringWithRange:NSMakeRange(2, (nl.location == NSNotFound ? text.length : nl.location) - 2)]
                    stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            a = nl.location == NSNotFound ? @"" : [[text substringFromIndex:nl.location + 1]
                    stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        }
        if (q.length && a.length) {
            @synchronized (turns) {
                [turns addObject:@{@"role": @"user", @"text": q}];
                [turns addObject:@{@"role": @"model", @"text": a}];
                while (turns.count > 12) [turns removeObjectAtIndex:0];
            }
        }
        self.lastQuestion = q;
        completion(a.length ? a : text, nil);
    }];
}

- (void)ask:(NSString *)prompt history:(NSArray *)history completion:(void (^)(NSString *, NSError *))completion {
    [self ask:prompt history:history audio:nil completion:completion];
}

- (void)ask:(NSString *)prompt history:(NSArray *)history audio:(NSData *)wav completion:(void (^)(NSString *, NSError *))completion {
    NSString *key = self.apiKey;
    if (!key) {
        completion(nil, [NSError errorWithDomain:@"Gemini" code:1
                                        userInfo:@{NSLocalizedDescriptionKey: @"no API key at " GEMINI_KEY_PATH}]);
        return;
    }
    NSMutableArray *contents = [NSMutableArray array];
    for (NSDictionary *turn in history)
        [contents addObject:@{@"role": turn[@"role"] ?: @"user", @"parts": @[@{@"text": turn[@"text"] ?: @""}]}];
    NSMutableArray *parts = [NSMutableArray array];
    if (wav) [parts addObject:@{@"inlineData": @{@"mimeType": @"audio/wav", @"data": [wav base64EncodedStringWithOptions:0]}}];
    [parts addObject:@{@"text": prompt}];
    [contents addObject:@{@"role": @"user", @"parts": parts}];
    NSDictionary *body = @{
        @"contents": contents,
        @"systemInstruction": @{@"parts": @[@{@"text": [NSString stringWithFormat:@"%@ Now it is %@ (Europe/Rome).", self.systemPrompt,
            [NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterFullStyle timeStyle:NSDateFormatterShortStyle]]}]},
        @"tools": @[@{@"google_search": @{}}],
    };
    NSString *url = [NSString stringWithFormat:
        @"https://generativelanguage.googleapis.com/v1beta/models/%@:generateContent", self.model];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 30;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:key forHTTPHeaderField:@"x-goog-api-key"];  // header, never the URL
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [[NSURLSession.sharedSession dataTaskWithRequest:req
                                   completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (err) { completion(nil, err); return; }
        NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSInteger status = [(NSHTTPURLResponse *)resp statusCode];
        NSMutableString *text = [NSMutableString string];
        for (NSDictionary *part in json[@"candidates"][0][@"content"][@"parts"])
            if ([part[@"text"] isKindOfClass:NSString.class]) [text appendString:part[@"text"]];
        if (status != 200 && status != 429 && ![self.model isEqualToString:GEMINI_FALLBACK_MODEL]) {
            self.model = GEMINI_FALLBACK_MODEL;  // the key may not have the bigger model
            [self ask:prompt history:history audio:wav completion:completion];
            return;
        }
        if (status != 200 || !text.length) {
            NSString *msg = json[@"error"][@"message"] ?: [NSString stringWithFormat:@"HTTP %ld, no text", (long)status];
            completion(nil, [NSError errorWithDomain:@"Gemini" code:status userInfo:@{NSLocalizedDescriptionKey: msg}]);
            return;
        }
        completion(text, nil);
    }] resume];
}
@end
