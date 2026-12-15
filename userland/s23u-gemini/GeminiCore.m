#import "GeminiCore.h"

@implementation GeminiCore
+ (instancetype)shared {
    static GeminiCore *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s = [GeminiCore new];
        s.model = GEMINI_DEFAULT_MODEL;
        s.systemPrompt = @"You are Siri on the user's iPhone. Answer briefly and conversationally, in the user's language; "
                          "your answer is spoken aloud, so no markdown.";
    });
    return s;
}

- (NSString *)apiKey {
    NSString *k = [NSString stringWithContentsOfFile:GEMINI_KEY_PATH encoding:NSUTF8StringEncoding error:nil];
    k = [k stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return k.length ? k : nil;
}

- (void)askAudio:(NSData *)wav completion:(void (^)(NSString *, NSError *))completion {
    [self ask:@"Answer what I said in this recording." history:nil audio:wav completion:completion];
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
        @"systemInstruction": @{@"parts": @[@{@"text": self.systemPrompt}]},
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
        if (status != 200 || !text.length) {
            NSString *msg = json[@"error"][@"message"] ?: [NSString stringWithFormat:@"HTTP %ld, no text", (long)status];
            completion(nil, [NSError errorWithDomain:@"Gemini" code:status userInfo:@{NSLocalizedDescriptionKey: msg}]);
            return;
        }
        completion(text, nil);
    }] resume];
}
@end
