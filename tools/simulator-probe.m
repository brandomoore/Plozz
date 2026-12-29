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
- (id)objectAtPoint:(CGPoint)point displayId:(unsigned)display bridgeDelegateToken:(id)token;
- (id)macPlatformElementFromTranslation:(id)translation;
- (int)pid;
- (id)accessibilityAttributeValue:(NSString *)attribute;
- (NSDictionary *)accessibilityMultipleAttributes:(NSArray *)attributes;
- (NSString *)accessibilityLabel;
- (CGRect)accessibilityFrame;
- (CGPoint)accessibilityActivationPoint;
@end

typedef void *(*KeyboardMessage)(uint32_t, bool);
typedef void *(*TouchMessage)(CGPoint *, CGPoint *, uint32_t, NSUInteger, CGSize, uint32_t);
static double now(void) { return NSProcessInfo.processInfo.systemUptime; }
static void require(BOOL valid, NSString *reason) {
    if (!valid) @throw [NSException exceptionWithName:@"SimulatorProbe" reason:reason userInfo:nil];
}

@interface SimulatorProbe : NSObject
@property(strong) id<Device> device;
@property(strong) id translator, token, hid, display;
@property int pid;
@property KeyboardMessage key;
@property TouchMessage touch;
@property BOOL mobile;
@property(copy) NSString *mountedView;
@property(strong) NSURL *marker;
@property(strong) NSMutableDictionary<NSString *, NSValue *> *locations;
@property tjhandle encoder;
@end

@implementation SimulatorProbe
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
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC))) return nil;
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
    require(app != nil, @"The prepared fixture is not in the foreground");
    return app;
}

- (NSURL *)launch:(NSUUID *)uuid platform:(NSString *)platform fixture:(NSString *)fixture {
    NSString *family = @{@"tv":@"Apple-TV", @"iphone":@"iPhone", @"ipad":@"iPad", @"duo":@"iPhone-Duo"}[platform];
    _mobile = ![platform isEqual:@"tv"];
    NSDictionary *scenarios = _mobile
        ? @{@"settings":@[@"--settings-interaction-fixture"],
            @"home-settings":@[@"--settings-interaction-fixture", @"--libraries-in-more"],
            @"playback":@[@"--playback-settings-fixture"],
            @"appearance":@[@"--appearance-interaction-fixture"],
            @"cards":@[@"--appearance-interaction-fixture", @"--probe-cards-fixture"],
            @"navigation":@[@"--navigation-interaction-fixture", @"--navigation-scroll-fixture"],
            @"detail":@[@"--detail-selection-fixture"]}
        : @{@"navigation":@[@"--navigation-handoff-fixture", @"--navigation-card-row"],
            @"showcase":@[@"--production-home-fixture", @"--native-sidebar-home", @"--short-showcase-rows",
                          @"--hero-showcase-home", @"--distinct-home-artwork", @"--focus-style=system",
                          @"-PlozzHardwareTier", @"legacy"],
            @"playback":@[@"--read-ahead-settings-fixture", @"--playback-settings-workspace", @"--probe-playback-fixture"],
            @"appearance":@[@"--probe-appearance-fixture"], @"cards":@[@"--probe-cards-fixture"],
            @"rails":@[@"--focus-navigation-fixture"], @"detail":@[@"--detail-selection-fixture"]};
    NSMutableDictionary *environment = [NSMutableDictionary dictionary];
    NSArray *arguments = scenarios[fixture];
    if ([fixture hasPrefix:@"view."]) {
        environment[@"PLOZZ_FEATURE_SHOT"] = fixture;
        arguments = @[];
    }
    require(family && arguments && uuid, @"Expected a supported fixture and simulator UUID");
    NSString *bundle = _mobile ? @"com.thatcube.Plozz.PresentationHost" : @"com.thatcube.Plozz.FocusHost";
    NSString *suffix = _mobile ? @"/PlozziOSPresentationHost.app/PlozziOSPresentationHost" : @"/PlozzFocusHost.app/FocusHost";
    NSString *dir = NSProcessInfo.processInfo.environment[@"DEVELOPER_DIR"];
    NSString *path = [dir stringByAppendingPathComponent:@"../SharedFrameworks/SimulatorKit.framework/SimulatorKit"];
    void *kit = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    require(kit != NULL, @"Cannot load SimulatorKit from the selected Xcode");
    _key = (KeyboardMessage)dlsym(kit, "IndigoHIDMessageForKeyboardArbitrary");
    _touch = (TouchMessage)dlsym(kit, "IndigoHIDMessageForMouseNSEvent");
    NSError *error = nil;
    id context = [NSClassFromString(@"SimServiceContext") sharedServiceContextForDeveloperDir:dir error:&error];
    id set = [context defaultDeviceSetWithError:&error];
    _device = [set devicesByUDID][uuid];
    NSString *runtime = _mobile ? @"com.apple.CoreSimulator.SimRuntime.iOS-" : @"com.apple.CoreSimulator.SimRuntime.tvOS-";
    require(_device.state == 3 && [_device.runtimeIdentifier hasPrefix:runtime] &&
            [_device.deviceTypeIdentifier hasPrefix:[@"com.apple.CoreSimulator.SimDeviceType." stringByAppendingString:family]],
            @"Expected a booted simulator of the requested family");
    NSDictionary *info = [_device propertiesOfApplication:bundle error:&error];
    NSURL *container = [NSURL URLWithString:[info[@"DataContainer"] description]];
    require(container.isFileURL, @"Missing fixture data container");
    if ([platform isEqual:@"duo"]) {
        NSString *plist = [info[@"Path"] stringByAppendingPathComponent:@"Info.plist"];
        NSString *sdk = [NSDictionary dictionaryWithContentsOfURL:[NSURL fileURLWithPath:plist] error:&error][@"DTSDKName"];
        require([sdk hasPrefix:@"iphonesimulator"] && [sdk compare:@"iphonesimulator27.1" options:NSNumericSearch] != NSOrderedAscending,
                @"Duo requires an iOS 27.1 or newer simulator SDK");
    }
    NSString *token = NSUUID.UUID.UUIDString;
    environment[@"PLOZZ_PROBE_READY"] = token;
    NSDictionary *options = @{@"environment":environment,
                              @"arguments":[arguments arrayByAddingObjectsFromArray:
        @[@"-AppleLanguages", @"(en)", @"-AppleLocale", @"en_US"]], @"terminate_running_process":@NO};
    int pid = [_device launchApplicationWithID:bundle options:options error:&error];
    require(pid > 0, error.localizedDescription ?: @"Unable to launch fixture");
    char location[PROC_PIDPATHINFO_MAXSIZE];
    require(proc_pidpath(pid, location, sizeof(location)) > 0, @"Missing fixture process");
    NSString *exe = @(location);
    require([exe containsString:[NSString stringWithFormat:@"/Devices/%@/data/Containers/Bundle/Application/", uuid.UUIDString]]
            && [exe hasSuffix:suffix], @"Unexpected fixture executable");
    _pid = pid;
    _marker = [[container URLByAppendingPathComponent:@"Library/Caches"] URLByAppendingPathComponent:token];
    return _marker;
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
    require((_mobile ? _touch != NULL : _key != NULL) &&
            [_hid respondsToSelector:@selector(sendWithMessage:freeWhenDone:completionQueue:completion:)],
            error.localizedDescription ?: @"Simulator HID unavailable");
    _locations = [NSMutableDictionary dictionary];
    _encoder = tj3Init(TJINIT_COMPRESS);
    require(_encoder && !tj3Set(_encoder, TJPARAM_QUALITY, 85) &&
            !tj3Set(_encoder, TJPARAM_SUBSAMP, TJSAMP_420), @"JPEG encoder unavailable");
}

- (void)selectDisplay {
    // Duo exposes both panels simultaneously. Never use enumeration order
    // or assume the largest surface is the one containing this fixture.
    CGRect viewport = [[self foreground] accessibilityFrame];
    for (id port in [_device.io ioPorts]) {
        id descriptor = [port descriptor];
        if ([[descriptor portIdentifier] isEqual:@"com.apple.framebuffer.display"] &&
            [descriptor respondsToSelector:@selector(framebufferSurface)]) {
            IOSurface *surface = [descriptor framebufferSurface];
            if (!surface || CGRectIsEmpty(viewport)) continue;
            CGFloat scale = surface.width / viewport.size.width;
            if (scale < 1 || fabs(scale - surface.height / viewport.size.height) >= 0.001) continue;
            require(!_display, @"Ambiguous active simulator displays");
            _display = descriptor;
        }
    }
    require(_display != nil, @"No simulator framebuffer matches the app viewport; check orientation and SDK");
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

- (void)sendContact:(void *(^)(BOOL down))message {
    // Queue both edges even if the first completion times out.
    dispatch_group_t edges = dispatch_group_create();
    __block BOOL failed = NO;
    dispatch_queue_t queue = dispatch_queue_create("plozz.probe.input", DISPATCH_QUEUE_SERIAL);
    for (int i = 0; i < 2; i++) {
        // Give the digitizer distinct down/up timestamps (one 60 Hz contact).
        if (_mobile && i) usleep(16667);
        void *event = message(i == 0);
        require(event != NULL, @"Could not construct simulator HID event");
        dispatch_group_enter(edges);
        [_hid sendWithMessage:event freeWhenDone:YES completionQueue:queue completion:^(NSError *error) {
            failed |= error != nil;
            dispatch_group_leave(edges);
        }];
    }
    require(!dispatch_group_wait(edges, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) && !failed,
            @"HID delivery uncertain; do not retry");
}

- (NSDictionary *)capture:(id)tile app:(id)app index:(int)index {
    IOSurface *surface = [_display framebufferSurface];
    require(surface && surface.pixelFormat == 'BGRA' && surface.bytesPerElement == 4 &&
            surface.width > 0 && surface.width <= 8192 && surface.height > 0 && surface.height <= 8192 &&
            surface.bytesPerRow >= surface.width * 4 && surface.bytesPerRow <= INT_MAX,
            @"Expected a BGRA simulator framebuffer");
    CGRect bounds = CGRectMake(0, 0, surface.width, surface.height);
    CGRect viewport = [app accessibilityFrame];
    if (_mobile) [self validateViewport:viewport surface:surface];
    CGRect rect = bounds;
    if (tile) {
        CGRect frame = [tile accessibilityFrame];
        require(!CGRectIsEmpty(frame) && !CGRectIsEmpty(viewport), @"Missing tile frame");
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

- (void)validateViewport:(CGRect)viewport surface:(IOSurface *)surface {
    // Direct touches and crops are defined only for a full-screen native portrait surface.
    require(surface && !CGRectIsEmpty(viewport) && CGPointEqualToPoint(viewport.origin, CGPointZero) &&
            viewport.size.height > viewport.size.width &&
            fabs(surface.width / viewport.size.width - surface.height / viewport.size.height) < 0.001,
            @"Use --xctest for rotated or windowed mobile fixtures");
}

- (id)hit:(CGPoint)point {
    id remote = [_translator objectAtPoint:point displayId:1 bridgeDelegateToken:_token];
    if (!remote || [remote pid] != _pid) return nil;
    return [_translator macPlatformElementFromTranslation:remote];
}

static BOOL named(id node, NSString *name) {
    NSDictionary *attributes = [node accessibilityMultipleAttributes:@[@"AXIdentifier", @"AXDescription"]];
    return [attributes[@"AXIdentifier"] isEqual:name] || [attributes[@"AXDescription"] isEqual:name];
}

- (id)target:(NSString *)name app:(id)app {
    // Only cache a lookup hint. Resolve the current AX element every time;
    // a navigation or scroll may have replaced the control at that point.
    NSValue *hint = _locations[name];
    if (hint) {
        id hit = [self hit:hint.pointValue];
        if (named(hit, name)) return hit;
        [_locations removeObjectForKey:name];
    }
    NSMutableArray *queue = [NSMutableArray arrayWithObject:app];
    for (NSUInteger i = 0; i < queue.count; i++) {
        require(i < 512, @"Accessibility tree too large; use --xctest");
        id node = queue[i];
        if (i && named(node, name)) {
            CGPoint point = [node accessibilityActivationPoint];
            _locations[name] = [NSValue valueWithPoint:point];
            return node;
        }
        NSArray *children = [node accessibilityAttributeValue:@"AXChildren"];
        if (children.count) [queue addObjectsFromArray:children];
    }
    return nil;
}

- (void)waitForNavigation {
    NSURL *request = [_marker URLByAppendingPathExtension:@"wait"];
    NSURL *settled = [_marker URLByAppendingPathExtension:@"settled"];
    NSData *token = [NSUUID.UUID.UUIDString dataUsingEncoding:NSUTF8StringEncoding];
    NSFileHandle *file = [NSFileHandle fileHandleForWritingToURL:request error:nil];
    require([file writeData:token error:nil] && [file closeAndReturnError:nil], @"Cannot request navigation completion");
    double end = now() + 10;
    while (![[NSData dataWithContentsOfURL:settled] isEqual:token]) {
        require(now() < end, @"Navigation did not settle");
        usleep(4000);
    }
    require([NSFileManager.defaultManager removeItemAtURL:settled error:nil], @"Cannot retire navigation signal");
}

- (NSDictionary *)targetCommand:(NSString *)line index:(int)index {
    NSRange split = [line rangeOfString:@" "];
    require(split.length && NSMaxRange(split) < line.length, @"Expected read/wait/tap/toggle/tile NAME");
    NSString *action = [line substringToIndex:split.location], *name = [line substringFromIndex:NSMaxRange(split)];
    id node = nil, app = nil;
    BOOL wait = [action isEqual:@"wait"];
    // Let UIKit finish the push before walking AX. Querying every row of
    // both navigation stacks mid-transition competes with the main thread.
    if (wait && _mobile) [self waitForNavigation];
    double end = now() + 10;
    do {
        app = wait ? [self foregroundIfReady] : [self foreground];
        if (app) node = [self target:name app:app];
        if (node) break;
        usleep(16000);
    } while (now() < end);
    require(node != nil, [@"Missing: " stringByAppendingString:name]);
    if (wait) {
        if (_mobile) [self waitForNavigation];
        require([self target:name app:[self foreground]] != nil, @"Target disappeared during navigation");
        return @{@"found":name};
    }
    if ([action isEqual:@"tile"]) return [self capture:node app:app index:index];
    CGRect frame = [node accessibilityFrame];
    NSDictionary *attributes = [node accessibilityMultipleAttributes:
        @[@"AXIdentifier", @"AXDescription", @"AXRole", @"AXEnabled", @"AXValue", @"AXSelected"]];
    id value = attributes[@"AXValue"];
    BOOL enabled = [attributes[@"AXEnabled"] boolValue];
    if ([action isEqual:@"read"]) {
        return @{@"identifier":attributes[@"AXIdentifier"] ?: @"",
                 @"label":attributes[@"AXDescription"] ?: @"", @"title":[node accessibilityAttributeValue:@"AXTitle"] ?: @"",
                 @"enabled":@(enabled), @"selected":@([attributes[@"AXSelected"] boolValue]),
                 @"value":[value description] ?: @"",
                 @"frame":@[@(frame.origin.x), @(frame.origin.y), @(frame.size.width), @(frame.size.height)]};
    }
    BOOL toggle = [action isEqual:@"toggle"];
    require(toggle || [action isEqual:@"tap"], @"Expected read/wait/tap/toggle/tile NAME");
    if (toggle) {
        require([attributes[@"AXRole"] isEqual:@"AXCheckBox"] &&
                [@[@"0", @"1"] containsObject:[value description]], @"Expected a binary switch");
    }
    CGRect viewport = [app accessibilityFrame];
    [self validateViewport:viewport surface:[_display framebufferSurface]];
    CGPoint point = [node accessibilityActivationPoint];
    require(enabled && CGRectContainsPoint(frame, point) && CGRectContainsPoint(viewport, point),
            [@"Not hittable: " stringByAppendingString:name]);
    id hit = [self hit:point];
    NSString *role = [hit accessibilityAttributeValue:@"AXRole"];
    require(hit && (named(hit, name) || [role isEqual:@"AXGenericElement"] || [role isEqual:@"AXGroup"]),
            [@"Obscured target: " stringByAppendingString:name]);
    // SimulatorKit digitizer contacts use top-left normalized coordinates.
    CGPoint contact = CGPointMake(point.x / viewport.size.width, point.y / viewport.size.height);
    [self foreground];
    [self sendContact:^void *(BOOL down) {
        CGPoint normalized = contact;
        return self.touch(&normalized, NULL, 0x32, down ? 1 : 2, CGSizeMake(1, 1), 0);
    }];
    if (!toggle) return @{@"target":name};
    NSString *expected = [[value description] isEqual:@"1"] ? @"0" : @"1";
    end = now() + 3;
    do {
        id changed = [self hit:point];
        if (named(changed, name) && [[[changed accessibilityAttributeValue:@"AXValue"] description] isEqual:expected]) {
            return @{@"target":name, @"previous":[value description], @"value":expected};
        }
        usleep(4000);
    } while (now() < end);
    require(NO, [@"Switch did not change: " stringByAppendingString:name]);
    return nil;
}

- (NSDictionary *)command:(NSString *)line index:(int)index {
    if ([line isEqual:@"quit"]) return @{@"closed":@YES};
    if ([line isEqual:@"jpeg"]) return [self capture:nil app:[self foreground] index:index];
    if (_mountedView && [line isEqual:[@"wait " stringByAppendingString:_mountedView]]) {
        [self foreground];
        return @{@"found":_mountedView};
    }
    if (_mobile || [line hasPrefix:@"wait "]) return [self targetCommand:line index:index];
    if ([line isEqual:@"tile"]) {
        id app = [self foreground];
        id node = [app accessibilityAttributeValue:@"AXFocusedUIElement"];
        require(node != nil, @"No focused tile");
        return [self capture:node app:app index:index];
    }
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
        uint32_t usage = [keys[key] unsignedIntValue];
        [self sendContact:^void *(BOOL down) { return self.key(usage, down); }];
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
        NSURL *marker = nil;
        @try {
            require(argc == 4, @"Expected simulator UUID, platform and fixture name");
            SimulatorProbe *probe = [SimulatorProbe new];
            marker = [probe launch:[[NSUUID alloc] initWithUUIDString:@(argv[1])]
                          platform:@(argv[2]) fixture:@(argv[3])];
            respond(@{@"pid":@(probe.pid)});
            double startDeadline = now() + 20;
            while (![NSFileManager.defaultManager fileExistsAtPath:marker.path]) {
                require(now() < startDeadline, @"Timed out waiting for an active fixture");
                usleep(10000);
            }
            NSString *process = [NSString stringWithContentsOfURL:marker encoding:NSUTF8StringEncoding error:nil];
            NSString *expected = @(probe.pid).stringValue;
            if ([@(argv[3]) hasPrefix:@"view."]) {
                probe.mountedView = @(argv[3]);
                expected = [expected stringByAppendingFormat:@":%@", probe.mountedView];
            }
            require([process isEqual:expected], @"Wrong fixture readiness signal");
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
                        NSDictionary *ready = nil;
                        do {
                            id app = [probe foregroundIfReady];
                            if (app && probe.mountedView) {
                                ready = @{@"found":probe.mountedView};
                            } else if (probe.mobile && app) {
                                NSString *name = @{@"settings":@"settings-category-appearance",
                                                   @"home-settings":@"settings-category-editHome",
                                                   @"playback":@"Autoplay next episode",
                                                   @"appearance":@"appearance-cards",
                                                   @"cards":@"card-label-customization",
                                                   @"navigation":@"Search", @"detail":@"detail-hero-play"}[@(argv[3])];
                                if ([probe target:name app:app]) ready = @{@"found":name};
                            } else {
                                ready = [probe focusIn:app];
                            }
                            if (ready) break;
                            usleep(10000);
                        } while (now() < deadline);
                        require(ready != nil, @"No initial fixture accessibility target");
                        [probe selectDisplay];
                        respond(ready);
                        continue;
                    }
                    NSDictionary *reply = [probe command:@(command) index:i];
                    respond(reply);
                    if (reply[@"closed"]) return 0;
                }
            }
        } @catch (NSException *exception) {
            respond(@{@"error":exception.reason ?: @"Simulator error"});
        } @finally {
            if (marker) {
                for (NSString *extension in @[@"wait", @"settled"]) {
                    NSURL *file = [marker URLByAppendingPathExtension:extension];
                    if ([NSFileManager.defaultManager fileExistsAtPath:file.path] &&
                        ![NSFileManager.defaultManager removeItemAtURL:file error:nil]) {
                        fprintf(stderr, "Cannot remove fixture navigation signal\n");
                        return 1;
                    }
                }
            }
        }
        return 1;
    }
}
