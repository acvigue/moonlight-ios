//
//  RemoteWakeManager.m
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import "RemoteWakeManager.h"

static NSString* const kDefaultsKey = @"remoteWakeConfigs";
static const NSTimeInterval kRequestTimeout = 10;

@implementation RemoteWakeConfig

- (instancetype) init {
    self = [super init];
    if (self) {
        _url = @"";
        _method = @"";
        _headers = @"";
        _body = @"";
    }
    return self;
}

- (nullable NSURL*) parsedUrl {
    NSURLComponents* components = [NSURLComponents componentsWithString:self.url];
    NSString* scheme = [components.scheme lowercaseString];
    if (components.host.length == 0 || !([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])) {
        return nil;
    }
    return components.URL;
}

- (NSString*) effectiveMethod {
    return self.method.length > 0 ? [self.method uppercaseString] : @"POST";
}

// Returns nil if the headers are malformed
- (nullable NSArray<NSArray<NSString*>*>*) parsedHeaders {
    NSMutableCharacterSet* invalidNameChars = [NSMutableCharacterSet characterSetWithCharactersInString:
                                               @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&'*+-.^_`~"];
    [invalidNameChars invert];
    
    NSMutableArray* parsed = [[NSMutableArray alloc] init];
    NSCharacterSet* separators = [NSCharacterSet characterSetWithCharactersInString:@"\r\n|"];
    for (NSString* line in [self.headers componentsSeparatedByCharactersInSet:separators]) {
        NSString* trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (trimmed.length == 0) {
            continue;
        }
        
        NSRange colon = [trimmed rangeOfString:@":"];
        if (colon.location == NSNotFound || colon.location == 0) {
            return nil;
        }
        
        NSString* name = [trimmed substringToIndex:colon.location];
        NSString* value = [[trimmed substringFromIndex:NSMaxRange(colon)] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([name rangeOfCharacterFromSet:invalidNameChars].location != NSNotFound ||
            [value rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) {
            return nil;
        }
        [parsed addObject:@[name, value]];
    }
    return parsed;
}

- (nullable NSString*) validate {
    if ([self parsedUrl] == nil) {
        return @"The URL must be a valid http:// or https:// URL.";
    }
    if (![@[@"POST", @"GET", @"PUT"] containsObject:[self effectiveMethod]]) {
        return @"The method must be POST, GET, or PUT.";
    }
    if ([self parsedHeaders] == nil) {
        return @"Headers must be entered as \"Name: value\". Separate multiple headers with |";
    }
    return nil;
}

- (nullable NSURLRequest*) createRequest {
    if ([self validate] != nil) {
        return nil;
    }
    
    NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:[self parsedUrl]
                                                          cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                      timeoutInterval:kRequestTimeout];
    request.HTTPMethod = [self effectiveMethod];
    for (NSArray<NSString*>* header in [self parsedHeaders]) {
        [request setValue:header[1] forHTTPHeaderField:header[0]];
    }
    if (![request.HTTPMethod isEqualToString:@"GET"]) {
        request.HTTPBody = [self.body dataUsingEncoding:NSUTF8StringEncoding];
        if ([request valueForHTTPHeaderField:@"Content-Type"] == nil) {
            [request setValue:self.body.length > 0 ? @"application/json" : @"application/octet-stream"
           forHTTPHeaderField:@"Content-Type"];
        }
    }
    return request;
}

@end

@interface RemoteWakeManager () <NSURLSessionTaskDelegate>
@end

@implementation RemoteWakeManager

// These are stored outside of Core Data because they're purely client-side
// settings that never come from the host.
+ (nullable RemoteWakeConfig*) configForHost:(TemporaryHost*)host {
    if (host.uuid.length == 0) {
        return nil;
    }
    
    NSDictionary* stored = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kDefaultsKey][host.uuid];
    if (![stored isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    
    RemoteWakeConfig* config = [[RemoteWakeConfig alloc] init];
    config.url = stored[@"url"] ?: @"";
    config.method = stored[@"method"] ?: @"";
    config.headers = stored[@"headers"] ?: @"";
    config.body = stored[@"body"] ?: @"";
    return config.url.length > 0 ? config : nil;
}

+ (void) setConfig:(nullable RemoteWakeConfig*)config forHost:(TemporaryHost*)host {
    if (host.uuid.length == 0) {
        return;
    }
    
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary* configs = [([defaults dictionaryForKey:kDefaultsKey] ?: @{}) mutableCopy];
    if (config.url.length > 0) {
        configs[host.uuid] = @{
            @"url": config.url,
            @"method": config.method,
            @"headers": config.headers,
            @"body": config.body,
        };
    }
    else {
        [configs removeObjectForKey:host.uuid];
    }
    [defaults setObject:configs forKey:kDefaultsKey];
}

+ (void) wakeHost:(TemporaryHost*)host completion:(void (^)(NSString* _Nullable error))completion {
    NSString* hostName = host.name;
    NSURLRequest* request = [[self configForHost:host] createRequest];
    if (request == nil) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(@"The remote wake request is not configured correctly.");
        });
        return;
    }
    
    NSURLSessionConfiguration* sessionConfig = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    sessionConfig.timeoutIntervalForResource = kRequestTimeout;
    NSURLSession* session = [NSURLSession sessionWithConfiguration:sessionConfig
                                                          delegate:[[RemoteWakeManager alloc] init]
                                                     delegateQueue:nil];
    
    // NB: Never log the URL, headers, or body here. Webhook URLs are
    // often secrets, and users share their logs publicly.
    [[session dataTaskWithRequest:request completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
        NSString* message = nil;
        if (error != nil) {
            Log(LOG_E, @"Remote wake request for %@ failed: %@ %ld", hostName, error.domain, (long)error.code);
            message = error.localizedDescription;
        }
        else {
            NSInteger status = ((NSHTTPURLResponse*)response).statusCode;
            Log(LOG_I, @"Remote wake request for %@ returned HTTP status %ld", hostName, (long)status);
            if (status < 200 || status > 299) {
                message = [NSString stringWithFormat:@"The server returned HTTP status %ld.", (long)status];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(message);
        });
    }] resume];
    [session finishTasksAndInvalidate];
}

// Don't follow redirects. They would turn a POST into a GET and could
// disclose the user's custom headers to a different server.
- (void) URLSession:(NSURLSession*)session
               task:(NSURLSessionTask*)task
willPerformHTTPRedirection:(NSHTTPURLResponse*)response
         newRequest:(NSURLRequest*)request
  completionHandler:(void (^)(NSURLRequest* _Nullable))completionHandler {
    completionHandler(nil);
}

@end
