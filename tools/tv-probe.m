// macOS command-line tool only. No SimulatorKit references in the app or test bundles.
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <IOSurface/IOSurfaceObjC.h>
#import <IOKit/hid/IOHIDUsageTables.h>
#import <dlfcn.h>
#import <libproc.h>
#import <turbojpeg.h>

// The interfaces below are private to the selected Xcode. Reject missing
// capabilities rather than falling back to keyboard events on the desktop.
@protocol Device
@property(readonly) NSUInteger state;
@property(readonly) NSString *runtimeIdentifier;
@property(readonly) NSString *deviceTypeIdentifier;
@property(readonly) id io;
@property(readonly) id accessibilityPlatformTranslationToken;
- (int)launchApplicationWithID:(NSString *)bundle options:(NSDictionary *)options error:(NSError **)error;
- (NSDictionary *)propertiesOfApplication:(NSString *)bundle error:(NSError **)error;
- (void)sendAccessibilityRequestAsync:(id)request completionQueue:(dispatch_queue_t)queue
                   completionHandler:(void (^)(id))completion;
@end

@interface NSObject (SimulatorAPI)
+ (id)sharedServiceContextForDeveloperDir:(NSString *)dir error:(NSError **)error;
- (id)defaultDeviceSetWithError:(NSError **)error;
- (NSDictionary *)devicesByUDID;
- (NSArray *)ioPorts;
- (id)descriptor;
- (NSString *)portIdentifier;
- (IOSurface *)framebufferSurface;
- (instancetype)initWithDevice:(id)device error:(NSError **)error;
- (void)sendWithMessage:(void *)message freeWhenDone:(BOOL)release completionQueue:(dispatch_queue_t)queue
             completion:(void (^)(NSError *))completion;
+ (id)sharedInstance;
+ (id)sharedmacOSInstance;
- (void)setBridgeTokenDelegate:(id)delegate;
- (void)setSupportsDelegateTokens:(BOOL)enabled;
- (void)setAccessibilityEnabled:(BOOL)enabled;
- (id)frontmostApplicationWithDisplayId:(unsigned)display bridgeDelegateToken:(id)token;
- (id)macPlatformElementFromTranslation:(id)translation;
- (int)pid;
- (id)accessibilityAttributeValue:(NSString *)attribute;
- (NSString *)accessibilityLabel;
- (CGRect)accessibilityFrame;
@end

typedef void *(*KeyboardMessage)(uint32_t, bool);
static double now(void) { return NSProcessInfo.processInfo.systemUptime; }
static void require(BOOL valid, NSString *reason) {
    if (!valid) @throw [NSException exceptionWithName:@"TVProbe" reason:reason userInfo:nil];
}

@interface TVProbe : NSObject
@property(strong) id<Device> device;
@property(strong) id translator, token, hid, display;
@property int pid;
@property KeyboardMessage key;
@property tjhandle encoder;
@end

@implementation TVProbe
- (void)dealloc {
    if (_encoder) tj3Destroy(_encoder);
}

- (id)accessibilityTranslationDelegateBridgeCallbackWithToken:(id)token {
    if (![token isEqual:_token]) return nil;
    return ^id(id request) {
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block id response;
        [self.device sendAccessibilityRequestAsync:request completionQueue:dispatch_get_global_queue(0, 0)
            completionHandler:^(id result) {
                response = result;
                dispatch_semaphore_signal(done);
            }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC))) return nil;
        return response;
    };
}

- (CGRect)accessibilityTranslationConvertPlatformFrameToSystem:(CGRect)frame withToken:(id)token {
    return frame;
}

- (id)accessibilityTranslationRootParentWithToken:(id)token { return nil; }

- (id)foregroundIfReady {
    id app = [_translator frontmostApplicationWithDisplayId:1 bridgeDelegateToken:_token];
    return [app pid] == _pid ? [_translator macPlatformElementFromTranslation:app] : nil;
}

- (id)foreground {
    id app = [self foregroundIfReady];
    require(app != nil, @"The prepared FocusHost is not in the foreground");
    return app;
}

- (NSURL *)launch:(NSUUID *)uuid fixture:(NSString *)fixture {
    NSArray *arguments = @{@"navigation":@[@"--navigation-handoff-fixture", @"--navigation-card-row"],
                           @"rails":@[@"--focus-navigation-fixture"],
                           @"detail":@[@"--detail-selection-fixture"]}[fixture];
    require(arguments != nil && uuid != nil, @"Expected a TV fixture and simulator UUID");
    NSString *dir = NSProcessInfo.processInfo.environment[@"DEVELOPER_DIR"];
    NSString *path = [dir stringByAppendingPathComponent:@"../SharedFrameworks/SimulatorKit.framework/SimulatorKit"];
    void *kit = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    require(kit != NULL, @"Cannot load SimulatorKit from the selected Xcode");
    _key = (KeyboardMessage)dlsym(kit, "IndigoHIDMessageForKeyboardArbitrary");
    NSError *error = nil;
    id context = [NSClassFromString(@"SimServiceContext") sharedServiceContextForDeveloperDir:dir error:&error];
    id set = [context defaultDeviceSetWithError:&error];
    _device = [set devicesByUDID][uuid];
    require(_device.state == 3 && [_device.runtimeIdentifier hasPrefix:@"com.apple.CoreSimulator.SimRuntime.tvOS-"]
            && [_device.deviceTypeIdentifier hasPrefix:@"com.apple.CoreSimulator.SimDeviceType.Apple-TV"],
            @"Expected an explicit booted Apple TV simulator");
    NSDictionary *info = [_device propertiesOfApplication:@"com.thatcube.Plozz.FocusHost" error:&error];
    NSURL *container = [NSURL URLWithString:[info[@"DataContainer"] description]];
    require(container.isFileURL, @"Missing FocusHost data container");
    NSString *token = NSUUID.UUID.UUIDString;
    NSDictionary *options = @{@"environment":@{@"PLOZZ_TV_PROBE_READY":token},
                              @"arguments":[arguments arrayByAddingObjectsFromArray:
        @[@"-AppleLanguages", @"(en)", @"-AppleLocale", @"en_US"]], @"terminate_running_process":@NO};
    int pid = [_device launchApplicationWithID:@"com.thatcube.Plozz.FocusHost" options:options error:&error];
    require(pid > 0, error.localizedDescription ?: @"Unable to launch FocusHost");
    char location[PROC_PIDPATHINFO_MAXSIZE];
    require(proc_pidpath(pid, location, sizeof(location)) > 0, @"Missing fixture process");
    NSString *exe = @(location);
    require([exe containsString:[NSString stringWithFormat:@"/Devices/%@/data/Containers/Bundle/Application/", uuid.UUIDString]]
            && [exe hasSuffix:@"/PlozzFocusHost.app/FocusHost"], @"Unexpected fixture executable");
    _pid = pid;
    return [[container URLByAppendingPathComponent:@"Library/Caches"] URLByAppendingPathComponent:token];
}

- (void)attach {
    NSError *error = nil;
    _token = _device.accessibilityPlatformTranslationToken;
    _translator = [NSClassFromString(@"AXPTranslator") sharedInstance];
    require(_token && _translator, @"Simulator accessibility unavailable");
    [_translator setBridgeTokenDelegate:self];
    [[NSClassFromString(@"AXPTranslator") sharedmacOSInstance] setBridgeTokenDelegate:self];
    [_translator setSupportsDelegateTokens:YES];
    [_translator setAccessibilityEnabled:YES];
    _hid = [[NSClassFromString(@"SimulatorKit.SimDeviceLegacyHIDClient") alloc] initWithDevice:_device error:&error];
    require(_key && [_hid respondsToSelector:@selector(sendWithMessage:freeWhenDone:completionQueue:completion:)],
            error.localizedDescription ?: @"Simulator HID unavailable");
    for (id port in [_device.io ioPorts]) {
        id descriptor = [port descriptor];
        if ([[descriptor portIdentifier] isEqual:@"com.apple.framebuffer.display"] &&
            [descriptor respondsToSelector:@selector(framebufferSurface)]) {
            _display = descriptor;
            break;
        }
    }
    require(_display != nil, @"Simulator display unavailable");
    _encoder = tj3Init(TJINIT_COMPRESS);
    require(_encoder && !tj3Set(_encoder, TJPARAM_QUALITY, 85) &&
            !tj3Set(_encoder, TJPARAM_SUBSAMP, TJSAMP_420), @"JPEG encoder unavailable");
}

- (NSDictionary *)focusIn:(id)app {
    id node = [app accessibilityAttributeValue:@"AXFocusedUIElement"];
    if (!node) return nil;
    NSString *identifier = [node accessibilityAttributeValue:@"AXIdentifier"] ?: @"";
    NSString *label = [node accessibilityLabel] ?: @"";
    CGRect frame = [node accessibilityFrame];
    return @{@"focus": identifier, @"label": label,
             @"frame": @[@(frame.origin.x), @(frame.origin.y), @(frame.size.width), @(frame.size.height)]};
}

- (NSDictionary *)focus { return [self focusIn:[self foreground]]; }

- (void)press:(uint32_t)usage {
    // Send both edges to this simulator even if the first completion times out.
    dispatch_group_t edges = dispatch_group_create();
    __block BOOL failed = NO;
    dispatch_queue_t queue = dispatch_queue_create("plozz.probe.keys", DISPATCH_QUEUE_SERIAL);
    for (int down = 1; down >= 0; down--) {
        void *message = _key(usage, down);
        require(message != NULL, @"Could not construct simulator HID event");
        dispatch_group_enter(edges);
        [_hid sendWithMessage:message freeWhenDone:YES completionQueue:queue completion:^(NSError *error) {
            failed |= error != nil;
            dispatch_group_leave(edges);
        }];
    }
    require(!dispatch_group_wait(edges, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) && !failed,
            @"HID delivery uncertain; do not retry");
}

- (NSDictionary *)capture:(BOOL)tile index:(int)index {
    id app = [self foreground];
    IOSurface *surface = [_display framebufferSurface];
    require(surface && surface.pixelFormat == 'BGRA' && surface.bytesPerElement == 4 &&
            surface.width > 0 && surface.width <= 8192 && surface.height > 0 && surface.height <= 8192 &&
            surface.bytesPerRow >= surface.width * 4 && surface.bytesPerRow <= INT_MAX,
            @"Expected a BGRA simulator framebuffer");
    CGRect bounds = CGRectMake(0, 0, surface.width, surface.height);
    CGRect rect = bounds;
    if (tile) {
        id focused = [app accessibilityAttributeValue:@"AXFocusedUIElement"];
        CGRect frame = [focused accessibilityFrame], viewport = [app accessibilityFrame];
        require(focused && !CGRectIsEmpty(frame) && !CGRectIsEmpty(viewport), @"No focused tile");
        rect = CGRectIntersection(bounds, CGRectIntegral(CGRectApplyAffineTransform(
            CGRectOffset(frame, -viewport.origin.x, -viewport.origin.y),
            CGAffineTransformMakeScale(surface.width / viewport.size.width, surface.height / viewport.size.height))));
        require(!CGRectIsEmpty(rect) && CGRectContainsRect(bounds, rect), @"Focused tile is offscreen");
    }
    unsigned char *bytes = NULL;
    size_t size = 0;
    size_t stride = surface.bytesPerRow;
    // Copy only the requested rectangle. Encoding a live scanout buffer in
    // place can mix two frames during a focus animation.
    size_t row = (size_t)rect.size.width * 4;
    NSMutableData *copy = [NSMutableData dataWithLength:row * (size_t)rect.size.height];
    require([surface lockWithOptions:kIOSurfaceLockReadOnly seed:NULL] == 0, @"Could not lock simulator frame");
    const unsigned char *pixels = surface.baseAddress;
    if (pixels) {
        unsigned char *dest = copy.mutableBytes;
        const unsigned char *src = pixels + (size_t)rect.origin.y * stride + (size_t)rect.origin.x * 4;
        for (size_t y = 0; y < (size_t)rect.size.height; y++) memcpy(dest + y * row, src + y * stride, row);
    }
    int unlock = [surface unlockWithOptions:kIOSurfaceLockReadOnly seed:NULL];
    require(pixels && !unlock, @"Simulator framebuffer unavailable");
    int rc = tj3Compress8(_encoder, copy.bytes, (int)rect.size.width, (int)row,
                          (int)rect.size.height, TJPF_BGRA, &bytes, &size);
    @try {
        require(!rc && bytes && size, @"Simulator JPEG capture failed");
        [self foreground];
        NSString *file = [NSString stringWithFormat:@"%d.jpg", index];
        NSError *error = nil;
        NSData *data = [NSData dataWithBytesNoCopy:bytes length:size freeWhenDone:NO];
        if (![data writeToFile:file options:NSDataWritingWithoutOverwriting error:&error]) {
            require(NO, error.localizedDescription);
        }
        return @{@"jpeg":[NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:file],
                 @"width":@(rect.size.width), @"height":@(rect.size.height)};
    } @finally {
        tj3Free(bytes);
    }
}

static BOOL matches(NSDictionary *focus, NSString *name) {
    return name.length && ([focus[@"focus"] isEqual:name] || [focus[@"label"] isEqual:name]);
}

- (NSDictionary *)command:(NSString *)line index:(int)index {
    if ([line isEqual:@"quit"]) return @{@"closed":@YES};
    if ([line isEqual:@"jpeg"] || [line isEqual:@"tile"]) return [self capture:[line isEqual:@"tile"] index:index];
    NSDictionary *before = [self focus];
    if ([line isEqual:@"focus"] || [line hasPrefix:@"focus "]) {
        if (line.length > 5) {
            NSString *name = [line substringFromIndex:6];
            double end = now() + 5;
            while (!matches(before, name) && now() < end) {
                usleep(8000);
                before = [self focus];
            }
            require(matches(before, name), [@"Focus did not reach " stringByAppendingString:name]);
        }
        return before ?: @{@"focus":NSNull.null};
    }
    NSDictionary *keys = @{@"left":@(kHIDUsage_KeyboardLeftArrow), @"right":@(kHIDUsage_KeyboardRightArrow),
                           @"up":@(kHIDUsage_KeyboardUpArrow), @"down":@(kHIDUsage_KeyboardDownArrow),
                           @"select":@(kHIDUsage_KeyboardReturnOrEnter), @"menu":@(kHIDUsage_KeyboardEscape)};
    NSRange split = [line rangeOfString:@" until "];
    NSString *key = split.length ? [line substringToIndex:split.location] : line;
    NSString *goal = split.length ? [line substringFromIndex:NSMaxRange(split)] : nil;
    require(keys[key] && (!goal || (goal.length && ![key isEqual:@"select"] && ![key isEqual:@"menu"])),
            @"Expected a direction [until NAME], select, menu, focus [NAME], jpeg, tile or quit");
    require(before != nil, @"No focused element; input not sent");
    NSDictionary *current = before;
    int count = 0;
    while (count < (goal ? 5 : 1) && !matches(current, goal)) {
        NSDictionary *previous = current;
        [self foreground];
        [self press:[keys[key] unsignedIntValue]];
        count++;
        double end = now() + 0.35;
        do {
            current = [self focus];
            if (current && (![previous[@"focus"] isEqual:current[@"focus"]] ||
                            ![previous[@"label"] isEqual:current[@"label"]])) break;
            usleep(4000);
        } while (now() < end);
        if (goal && (!current || ([previous[@"focus"] isEqual:current[@"focus"]] &&
                                  [previous[@"label"] isEqual:current[@"label"]]))) break;
    }
    require(!goal || matches(current, goal), [NSString stringWithFormat:@"Did not reach %@ in %d presses", goal, count]);
    NSMutableDictionary *delta = [current mutableCopy] ?: [@{@"focus":NSNull.null} mutableCopy];
    delta[@"previous"] = before ?: NSNull.null;
    delta[@"presses"] = @(count);
    return delta;
}
@end

static void respond(NSDictionary *reply) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:reply options:0 error:nil];
    require(json != nil, @"Invalid simulator response");
    fwrite(json.bytes, 1, json.length, stdout);
    putchar('\n');
}

int main(int argc, char **argv) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        @try {
            require(argc == 3, @"Expected simulator UUID and fixture name");
            TVProbe *probe = [TVProbe new];
            NSURL *marker = [probe launch:[[NSUUID alloc] initWithUUIDString:@(argv[1])] fixture:@(argv[2])];
            respond(@{@"pid":@(probe.pid)});
            double startDeadline = now() + 20;
            while (![NSFileManager.defaultManager fileExistsAtPath:marker.path]) {
                require(now() < startDeadline, @"Timed out waiting for the fixture's initial focus");
                usleep(10000);
            }
            NSString *process = [NSString stringWithContentsOfURL:marker encoding:NSUTF8StringEncoding error:nil];
            require([process isEqual:@(probe.pid).stringValue], @"Wrong fixture readiness signal");
            require([NSFileManager.defaultManager removeItemAtURL:marker error:nil], @"Cannot retire readiness signal");
            respond(@{@"prepared":@YES});
            for (int i = 0; i <= 500; i++) {
                @autoreleasepool {
                    char command[4098];
                    if (!fgets(command, sizeof(command), stdin)) return 1;
                    require(strchr(command, '\n') != NULL, @"Incomplete command");
                    command[strcspn(command, "\n")] = 0;
                    if (i == 0) {
                        require(!strcmp(command, "attach"), @"Expected initial attach");
                        [probe attach];
                        double deadline = now() + 20;
                        NSDictionary *focus = nil;
                        do {
                            focus = [probe focusIn:[probe foregroundIfReady]];
                            if (focus) break;
                            usleep(10000);
                        } while (now() < deadline);
                        require(focus != nil, @"No initial FocusHost focus");
                        respond(focus);
                        continue;
                    }
                    NSDictionary *reply = [probe command:@(command) index:i];
                    respond(reply);
                    if (reply[@"closed"]) return 0;
                }
            }
        } @catch (NSException *exception) {
            respond(@{@"error":exception.reason ?: @"Simulator error"});
        }
        return 1;
    }
}
