// Developer OS guest agent: runs inside the hidden macOS virtual Mac as a LaunchAgent
// (com.andrew.developeros.agent). It polls the phone's share server at 10.0.2.4 for one job from
// the iPhone, runs its steps or reads the Mac accessibility tree, and posts short progress events
// back. Since version 2.5.0 the agent's brain is the local model on the iPhone: this helper has no
// model, no API key and no cloud connection. It only runs steps the app sends.
#import <Foundation/Foundation.h>
#import <ApplicationServices/ApplicationServices.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

static NSString *const kShareHost = @"10.0.2.4";
static NSString *const kVibeBase = @"/.henge/vibe";
static const NSUInteger kEventTextMax = 16000;

static NSString *clip(NSString *s, NSUInteger max) {
    if (![s isKindOfClass:[NSString class]]) return @"";
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length <= max) return s;
    return [[s substringToIndex:max] stringByAppendingString:@"\n... cut here ..."];
}

static NSString *oneLine(NSString *s, NSUInteger max) {
    if (![s isKindOfClass:[NSString class]]) return @"";
    s = clip(s, max);
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    return s;
}

static NSString *stringOrEmpty(id value) {
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

// Plain HTTP on purpose: the share server is on a private slirp address and has no TLS. URLSession's
// App Transport Security refuses http:// in a command-line tool, so this uses a socket directly.
static NSData *rawHTTP(NSString *host, int port, NSString *method, NSString *path, NSData *body, int *statusOut) {
    if (statusOut) *statusOut = 0;
    struct addrinfo hints;
    memset(&hints, 0, sizeof hints);
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    char service[16];
    snprintf(service, sizeof service, "%d", port);
    struct addrinfo *res = NULL;
    if (getaddrinfo(host.UTF8String, service, &hints, &res) != 0) return nil;
    int fd = -1;
    for (struct addrinfo *a = res; a; a = a->ai_next) {
        fd = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
        if (fd < 0) continue;
        if (connect(fd, a->ai_addr, a->ai_addrlen) == 0) break;
        close(fd);
        fd = -1;
    }
    freeaddrinfo(res);
    if (fd < 0) return nil;
    struct timeval tv = {.tv_sec = 40};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
    int on = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    NSData *payload = body ?: [NSData data];
    NSString *head = [NSString stringWithFormat:@"%@ %@ HTTP/1.1\r\nHost: %@\r\nContent-Type: application/json\r\nContent-Length: %lu\r\nConnection: close\r\n\r\n",
                      method, path, host, (unsigned long)payload.length];
    NSData *headData = [head dataUsingEncoding:NSUTF8StringEncoding];
    const char *hp = headData.bytes;
    size_t hn = headData.length, sent = 0;
    while (sent < hn) {
        ssize_t w = send(fd, hp + sent, hn - sent, 0);
        if (w <= 0) { close(fd); return nil; }
        sent += (size_t)w;
    }
    const char *bp = payload.bytes;
    size_t bn = payload.length, bsent = 0;
    while (bsent < bn) {
        ssize_t w = send(fd, bp + bsent, bn - bsent, 0);
        if (w <= 0) { close(fd); return nil; }
        bsent += (size_t)w;
    }
    NSMutableData *all = [NSMutableData data];
    char piece[16384];
    for (;;) {
        ssize_t got = recv(fd, piece, sizeof piece, 0);
        if (got <= 0) break;
        [all appendBytes:piece length:(NSUInteger)got];
    }
    close(fd);
    NSRange split = [all rangeOfData:[NSData dataWithBytes:"\r\n\r\n" length:4] options:0 range:NSMakeRange(0, all.length)];
    if (split.location == NSNotFound || statusOut == NULL) return nil;
    NSString *headers = [[NSString alloc] initWithData:[all subdataWithRange:NSMakeRange(0, split.location)] encoding:NSUTF8StringEncoding];
    int status = 0;
    if (sscanf(headers.UTF8String, "HTTP/1.1 %d", &status) != 1) return nil;
    *statusOut = status;
    return [all subdataWithRange:NSMakeRange(NSMaxRange(split), all.length - NSMaxRange(split))];
}

static NSData *localCall(NSString *method, NSString *subpath, NSDictionary *json) {
    NSData *body = json ? [NSJSONSerialization dataWithJSONObject:json options:0 error:NULL] : nil;
    int status = 0;
    NSData *answer = rawHTTP(kShareHost, 80, method, [kVibeBase stringByAppendingString:subpath], body, &status);
    return (status >= 200 && status < 300) ? answer : nil;
}

static void postEvent(NSString *jobId, NSString *kind, NSString *text) {
    NSDictionary *event = @{@"jobId": jobId ?: @"", @"kind": kind ?: @"status", @"text": clip(text ?: @"", kEventTextMax)};
    localCall(@"POST", @"/event", event);
}

static BOOL jobCancelled(NSString *jobId) {
    NSString *path = [NSString stringWithFormat:@"/cancel?id=%@", jobId ?: @""];
    int status = 0;
    rawHTTP(kShareHost, 80, @"GET", [kVibeBase stringByAppendingString:path], nil, &status);
    return status == 200;
}

static void heartbeat(void) {
    localCall(@"POST", @"/heartbeat", @{});
}

// Runs one non-interactive zsh command, with output in a temporary file so a timeout or cancel can
// still collect what was printed. Returns the combined output; sets exitCode to 124 on timeout.
static NSString *runShell(NSString *command, NSTimeInterval timeout, NSString *jobId, NSString *sudoPassword, NSString *workspace, int *exitCode) {
    *exitCode = -1;
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"vibe-%@.out", NSUUID.UUID.UUIDString]];
    if (![[NSFileManager defaultManager] createFileAtPath:tmp contents:nil attributes:nil]) return @"Could not create the command's output file.";
    NSFileHandle *out = [NSFileHandle fileHandleForWritingAtPath:tmp];
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/zsh"];
    NSString *script = command;
    if (sudoPassword.length) {
        // sudo reads its password from the environment variable, never from the command line. A small
        // keep-alive refreshes the timestamp while a long install runs.
        script = [NSString stringWithFormat:@"( while true; do printf '%%s\\n' \"$VIBE_SUDO_PASSWORD\" | sudo -S -p '' -v >/dev/null 2>&1; sleep 40; done ) &\nVIBE_KEEP=$!\ntrap 'kill $VIBE_KEEP 2>/dev/null' EXIT\n%@\n", command];
    }
    task.arguments = @[@"-lc", script];
    task.currentDirectoryURL = [NSURL fileURLWithPath:workspace isDirectory:YES];
    task.standardInput = [NSFileHandle fileHandleWithNullDevice];
    task.standardOutput = out;
    task.standardError = out;
    NSMutableDictionary *env = [[[NSProcessInfo processInfo] environment] mutableCopy];
    env[@"PATH"] = @"/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/local/sbin:/usr/bin:/bin:/usr/sbin:/sbin";
    env[@"HOMEBREW_NO_AUTO_UPDATE"] = @"1";
    env[@"HOMEBREW_NO_INSTALL_CLEANUP"] = @"1";
    env[@"HOMEBREW_NO_ENV_HINTS"] = @"1";
    env[@"NONINTERACTIVE"] = @"1";
    env[@"CI"] = @"1";
    env[@"TERM"] = @"dumb";
    if (sudoPassword.length) env[@"VIBE_SUDO_PASSWORD"] = sudoPassword;
    task.environment = env;
    NSError *launchError = nil;
    if (![task launchAndReturnError:&launchError]) {
        [out closeFile];
        [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
        return [NSString stringWithFormat:@"The command could not start: %@", launchError.localizedDescription ?: @"unknown error"];
    }
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    BOOL timedOut = NO, cancelled = NO, killed = NO, hardKilled = NO;
    while (task.isRunning) {
        if (jobCancelled(jobId)) {
            cancelled = YES;
            if (!killed) { kill(task.processIdentifier, SIGTERM); killed = YES; }
            if (!hardKilled && [deadline timeIntervalSinceNow] < timeout - 2.0) {
                // Give it two seconds, then stop it for good.
                NSDate *hard = [NSDate dateWithTimeIntervalSinceNow:2.0];
                while (task.isRunning && [hard timeIntervalSinceNow] > 0) usleep(100000);
                if (task.isRunning) { kill(task.processIdentifier, SIGKILL); hardKilled = YES; }
                break;
            }
        }
        if ([deadline timeIntervalSinceNow] <= 0) {
            timedOut = YES;
            kill(task.processIdentifier, SIGTERM);
            usleep(800000);
            if (task.isRunning) kill(task.processIdentifier, SIGKILL);
            break;
        }
        usleep(120000);
    }
    for (int i = 0; i < 20 && task.isRunning; i++) usleep(100000);
    [out closeFile];
    struct stat st;
    NSMutableString *result = [NSMutableString string];
    if (stat(tmp.fileSystemRepresentation, &st) == 0 && st.st_size > 0) {
        NSFileHandle *reader = [NSFileHandle fileHandleForReadingAtPath:tmp];
        NSUInteger want = (NSUInteger)MIN((off_t)(2 << 20), st.st_size);
        NSData *data = [reader readDataOfLength:want];
        [reader closeFile];
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (!text) text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
        if (text) [result appendString:text];
        if (st.st_size > (off_t)want) [result appendString:@"\n... output is longer; only the first part is shown ..."];
    }
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    if (cancelled) {
        *exitCode = 130;
        [result appendString:@"\n[Stopped by the user.]"];
    } else if (timedOut) {
        *exitCode = 124;
        [result appendFormat:@"\n[The command ran longer than %.0f seconds and was stopped.]", timeout];
    } else {
        *exitCode = task.terminationReason == NSTaskTerminationReasonUncaughtSignal ? 128 + task.terminationStatus : task.terminationStatus;
    }
    return result.length ? result : @"[No output.]";
}

// Runs one plan made by the app on the iPhone (the local model decides the steps there). The
// helper only runs the steps and posts short plain progress lines. No model, key or cloud call.
static void runPlan(NSString *jobId, id rawSteps, NSString *summary, NSString *sudoPassword, NSString *workspace) {
    if (![rawSteps isKindOfClass:[NSArray class]] || ![(NSArray *)rawSteps count]) {
        postEvent(jobId, @"result", @"I had no steps to run.");
        return;
    }
    NSArray *steps = (NSArray *)rawSteps;
    postEvent(jobId, @"status", @"I am starting on this.");
    NSInteger limit = (NSInteger)MIN((NSUInteger)8, steps.count);
    for (NSInteger i = 0; i < limit; i++) {
        if (jobCancelled(jobId)) { postEvent(jobId, @"result", @"Stopped."); return; }
        id raw = steps[(NSUInteger)i];
        if (![raw isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *step = raw;
        NSString *command = stringOrEmpty(step[@"command"]);
        if (!command.length) continue;
        NSString *purpose = oneLine(stringOrEmpty(step[@"purpose"]), 300);
        if (!purpose.length) purpose = @"I am running a step.";
        NSTimeInterval timeout = 300;
        if ([step[@"timeout"] isKindOfClass:[NSNumber class]]) {
            timeout = MAX(1, MIN(1800, [step[@"timeout"] doubleValue]));
        }
        postEvent(jobId, @"status", purpose);
        postEvent(jobId, @"command", clip(command, 1000));
        int code = 0;
        NSString *output = runShell(command, timeout, jobId, sudoPassword, workspace, &code);
        postEvent(jobId, @"output", clip(output, 2200));
        if (jobCancelled(jobId)) { postEvent(jobId, @"result", @"Stopped."); return; }
        if (code != 0) {
            postEvent(jobId, @"result", @"One step failed, so I stopped. Tell me what to try next.");
            return;
        }
    }
    NSString *said = clip(summary ?: @"", 1100);
    postEvent(jobId, @"result", said.length ? said : @"I finished.");
}

// MARK: Mac touch: read the Mac accessibility tree

static NSString *axStringAttr(AXUIElementRef el, CFStringRef attr) {
    CFTypeRef v = NULL;
    if (AXUIElementCopyAttributeValue(el, attr, &v) != kAXErrorSuccess || !v) return nil;
    NSString *out = nil;
    if (CFGetTypeID(v) == CFStringGetTypeID()) out = [NSString stringWithString:(__bridge NSString *)v];
    CFRelease(v);
    return out;
}

static NSString *axValueAttr(AXUIElementRef el, CFStringRef attr) {
    CFTypeRef v = NULL;
    if (AXUIElementCopyAttributeValue(el, attr, &v) != kAXErrorSuccess || !v) return nil;
    NSString *out = nil;
    CFTypeID t = CFGetTypeID(v);
    if (t == CFStringGetTypeID()) out = [NSString stringWithString:(__bridge NSString *)v];
    else if (t == CFNumberGetTypeID()) out = [NSString stringWithFormat:@"%lld", [(__bridge NSNumber *)v longLongValue]];
    else if (t == CFBooleanGetTypeID()) out = (__bridge NSNumber *)v ? ([(__bridge NSNumber *)v boolValue] ? @"1" : @"0") : nil;
    CFRelease(v);
    return out;
}

static BOOL axBoolAttr(AXUIElementRef el, CFStringRef attr, BOOL fallback, BOOL *found) {
    CFTypeRef v = NULL;
    if (AXUIElementCopyAttributeValue(el, attr, &v) != kAXErrorSuccess || !v) return fallback;
    BOOL result = fallback;
    CFTypeID t = CFGetTypeID(v);
    if (t == CFBooleanGetTypeID() || t == CFNumberGetTypeID()) {
        result = [(__bridge NSNumber *)v boolValue];
        if (found) *found = YES;
    }
    CFRelease(v);
    return result;
}

static BOOL axFrame(AXUIElementRef el, CGRect *frame) {
    CFTypeRef pv = NULL, sv = NULL;
    if (AXUIElementCopyAttributeValue(el, kAXPositionAttribute, &pv) != kAXErrorSuccess || !pv) return NO;
    if (AXUIElementCopyAttributeValue(el, kAXSizeAttribute, &sv) != kAXErrorSuccess || !sv) {
        CFRelease(pv);
        return NO;
    }
    CGPoint p = CGPointZero;
    CGSize s = CGSizeZero;
    BOOL ok = pv && sv && CFGetTypeID(pv) == AXValueGetTypeID() && CFGetTypeID(sv) == AXValueGetTypeID()
        && AXValueGetValue((AXValueRef)pv, (AXValueType)kAXValueCGPointType, &p)
        && AXValueGetValue((AXValueRef)sv, (AXValueType)kAXValueCGSizeType, &s);
    CFRelease(pv);
    CFRelease(sv);
    if (ok) *frame = CGRectMake(p.x, p.y, s.width, s.height);
    return ok;
}

static NSString *axPlainRole(NSString *role, NSString *subrole) {
    if ([role isEqualToString:@"AXButton"]) {
        if ([subrole isEqualToString:@"AXCloseButton"]) return @"close button";
        return @"button";
    }
    if ([role isEqualToString:@"AXLink"]) return @"link";
    if ([role isEqualToString:@"AXStaticText"]) return @"text";
    if ([role isEqualToString:@"AXSecureTextField"]) return @"secure text field";
    if ([role isEqualToString:@"AXTextField"] || [role isEqualToString:@"AXTextArea"] || [role isEqualToString:@"AXSearchField"]) return @"text field";
    if ([role isEqualToString:@"AXCheckBox"] || [role isEqualToString:@"AXSwitch"]) return @"check box";
    if ([role isEqualToString:@"AXRadioButton"]) return @"radio button";
    if ([role isEqualToString:@"AXPopUpButton"]) return @"pop-up button";
    if ([role isEqualToString:@"AXMenuButton"]) return @"menu button";
    if ([role isEqualToString:@"AXMenuItem"]) return @"menu item";
    if ([role isEqualToString:@"AXSlider"]) return @"slider";
    if ([role isEqualToString:@"AXTab"]) return @"tab";
    if ([role isEqualToString:@"AXRow"]) return @"row";
    if ([role isEqualToString:@"AXHeading"]) return @"heading";
    if ([role isEqualToString:@"AXImage"]) return @"image";
    return nil;
}

static void axCollect(AXUIElementRef el, int depth, CGRect screen, NSMutableArray *out, int *visited) {
    if (!el || depth > 10 || *visited > 500 || out.count >= 120) return;
    (*visited)++;
    NSString *role = axStringAttr(el, kAXRoleAttribute);
    if (!role.length) return;
    if ([role isEqualToString:@"AXMenuBar"] || [role isEqualToString:@"AXMenu"] || [role isEqualToString:@"AXApplication"]) return;
    NSString *title = axStringAttr(el, kAXTitleAttribute);
    NSString *desc = axStringAttr(el, kAXDescriptionAttribute);
    NSString *value = axValueAttr(el, kAXValueAttribute);
    NSString *placeholder = axStringAttr(el, kAXPlaceholderValueAttribute);
    NSString *help = axStringAttr(el, kAXHelpAttribute);
    NSString *subrole = axStringAttr(el, kAXSubroleAttribute);
    NSString *plain = axPlainRole(role, subrole);
    BOOL enabled = axBoolAttr(el, kAXEnabledAttribute, YES, NULL);
    CGRect frame = CGRectZero;
    BOOL hasFrame = axFrame(el, &frame);
    if (plain && enabled && hasFrame && frame.size.width > 1 && frame.size.height > 1 && CGRectIntersectsRect(frame, screen)) {
        NSString *label = title.length ? title : (desc.length ? desc : (placeholder.length ? placeholder : help));
        if (!label.length && [role isEqualToString:@"AXStaticText"]) label = value;
        if (!label.length && [plain isEqualToString:@"secure text field"]) label = placeholder.length ? placeholder : @"Password";
        if (!label.length && [plain isEqualToString:@"text field"]) label = @"Text field";
        if (!label.length && [plain isEqualToString:@"close button"]) label = @"Close";
        if (!label.length && ([plain isEqualToString:@"button"] || [plain isEqualToString:@"check box"] || [plain isEqualToString:@"radio button"] || [plain isEqualToString:@"pop-up button"] || [plain isEqualToString:@"menu button"])) label = value;
        if (label.length) {
            NSMutableDictionary *item = [NSMutableDictionary dictionary];
            item[@"label"] = oneLine(label, 160);
            item[@"role"] = plain;
            item[@"x"] = @(frame.origin.x);
            item[@"y"] = @(frame.origin.y);
            item[@"w"] = @(frame.size.width);
            item[@"h"] = @(frame.size.height);
            if (axBoolAttr(el, kAXSelectedAttribute, NO, NULL)) item[@"selected"] = @YES;
            if (axBoolAttr(el, kAXFocusedAttribute, NO, NULL)) item[@"focused"] = @YES;
            BOOL checkedFound = NO;
            BOOL checked = axBoolAttr(el, kAXValueAttribute, NO, &checkedFound);
            if (checkedFound && [plain isEqualToString:@"check box"]) item[@"checked"] = @(checked);
            if (value.length && value.length < 120 && ![value isEqualToString:label] && ![plain isEqualToString:@"check box"]) {
                item[@"value"] = oneLine(value, 120);
            }
            [out addObject:item];
        }
    }
    if (out.count >= 120) return;
    CFTypeRef children = NULL;
    if (AXUIElementCopyAttributeValue(el, kAXChildrenAttribute, &children) == kAXErrorSuccess && children) {
        if (CFGetTypeID(children) == CFArrayGetTypeID()) {
            CFArrayRef array = (CFArrayRef)children;
            CFIndex count = CFArrayGetCount(array);
            for (CFIndex i = 0; i < count && out.count < 120; i++) {
                AXUIElementRef child = (AXUIElementRef)CFArrayGetValueAtIndex(array, i);
                axCollect(child, depth + 1, screen, out, visited);
            }
        }
        CFRelease(children);
    }
}

static NSString *axTreeJSON(void) {
    NSDictionary *payload = nil;
    if (!AXIsProcessTrusted()) {
        payload = @{@"ok": @NO, @"error": @"not_trusted"};
    } else {
        CGRect screen = CGDisplayBounds(CGMainDisplayID());
        AXUIElementRef sys = AXUIElementCreateSystemWide();
        CFTypeRef appRef = NULL;
        NSMutableArray *elements = [NSMutableArray array];
        NSString *appName = @"";
        NSString *focusedRole = @"";
        NSString *focusedLabel = @"";
        CFTypeRef focusedRef = NULL;
        if (AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute, &focusedRef) == kAXErrorSuccess && focusedRef) {
            AXUIElementRef f = (AXUIElementRef)focusedRef;
            NSString *frole = axStringAttr(f, kAXRoleAttribute);
            NSString *fsub = axStringAttr(f, kAXSubroleAttribute);
            NSString *fplain = axPlainRole(frole, fsub);
            if (fplain.length) focusedRole = fplain;
            NSString *flabel = axStringAttr(f, kAXTitleAttribute);
            if (!flabel.length) flabel = axStringAttr(f, kAXDescriptionAttribute);
            if (!flabel.length) flabel = axStringAttr(f, kAXPlaceholderValueAttribute);
            if (!flabel.length && [frole isEqualToString:@"AXSecureTextField"]) flabel = @"Password";
            if (flabel.length) focusedLabel = oneLine(flabel, 160);
            CFRelease(focusedRef);
        }
        if (AXUIElementCopyAttributeValue(sys, kAXFocusedApplicationAttribute, &appRef) == kAXErrorSuccess && appRef) {
            AXUIElementRef app = (AXUIElementRef)appRef;
            NSString *title = axStringAttr(app, kAXTitleAttribute);
            if (title.length) appName = title;
            CFTypeRef windows = NULL;
            if (AXUIElementCopyAttributeValue(app, kAXWindowsAttribute, &windows) == kAXErrorSuccess && windows) {
                if (CFGetTypeID(windows) == CFArrayGetTypeID()) {
                    CFArrayRef array = (CFArrayRef)windows;
                    CFIndex count = CFArrayGetCount(array);
                    int visited = 0;
                    for (CFIndex i = 0; i < count && elements.count < 120; i++) {
                        AXUIElementRef window = (AXUIElementRef)CFArrayGetValueAtIndex(array, i);
                        axCollect(window, 0, screen, elements, &visited);
                    }
                }
                CFRelease(windows);
            }
            CFRelease(appRef);
            payload = @{@"ok": @YES, @"app": appName, @"width": @(screen.size.width), @"height": @(screen.size.height), @"elements": elements, @"focusedRole": focusedRole, @"focusedLabel": focusedLabel};
        } else {
            payload = @{@"ok": @NO, @"error": @"no_window"};
        }
        CFRelease(sys);
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{\"ok\":false,\"error\":\"encode\"}";
}

static void processJob(NSDictionary *job, NSString *home) {
    NSString *jobId = stringOrEmpty(job[@"id"]);
    if (!jobId.length) jobId = NSUUID.UUID.UUIDString;
    NSString *mode = stringOrEmpty(job[@"mode"]);
    NSString *sudoPassword = stringOrEmpty(job[@"sudoPassword"]);
    NSString *folder = stringOrEmpty(job[@"workspace"]);
    if (!folder.length || [folder hasPrefix:@"/"] || [folder containsString:@".."]) folder = @"Henge";
    NSString *workspace = [home stringByAppendingPathComponent:folder];
    [[NSFileManager defaultManager] createDirectoryAtPath:workspace withIntermediateDirectories:YES attributes:nil error:NULL];
    if ([mode isEqualToString:@"applePlan"]) {
        runPlan(jobId, job[@"plan"], stringOrEmpty(job[@"summary"]), sudoPassword, workspace);
        return;
    }
    if ([mode isEqualToString:@"ax"]) {
        // Mac touch: read the focused application's accessibility tree for the iPhone.
        @autoreleasepool {
            postEvent(jobId, @"elements", axTreeJSON());
        }
        return;
    }
    // Version 2.5.0: this helper has no model of its own. The agent's brain is on the iPhone.
    postEvent(jobId, @"result", @"This Mac helper only runs steps from the iPhone. It has no model and makes no cloud request.");
}

// Runs /usr/bin/defaults directly (no shell).
static void runDefaults(NSArray<NSString *> *args) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/defaults"];
    task.arguments = args;
    task.standardInput = [NSFileHandle fileHandleWithNullDevice];
    task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    [task launchAndReturnError:NULL];
    [task waitUntilExit];
}

// Sets the system language and region and the keyboard input to US. Runs on every helper
// start. Since 2.6.0 the language and region come from the choices saved in Developer OS
// Settings, Mac account, which VibeProvision.swift writes to /Users/Shared/.henge-language
// (one line: "<language code> <locale>", for example "es es_ES"). English (United States)
// when that file is missing or not valid, as before.
static void applyEnglishDefaults(void) {
    NSString *language = @"en-US", *locale = @"en_US";
    NSString *text = [NSString stringWithContentsOfFile:@"/Users/Shared/.henge-language" encoding:NSUTF8StringEncoding error:NULL];
    NSArray<NSString *> *parts = text ? [[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] componentsSeparatedByString:@" "] : @[];
    if (parts.count == 2 && parts[0].length >= 2 && parts[0].length <= 8 && parts[1].length >= 4 && parts[1].length <= 16) {
        language = [parts[0] isEqualToString:@"en"] ? @"en-US" : parts[0];
        locale = parts[1];
    }
    runDefaults(@[@"write", @"-g", @"AppleLanguages", @"-array", language]);
    runDefaults(@[@"write", @"-g", @"AppleLocale", @"-string", locale]);
    runDefaults(@[@"write", @"com.apple.HIToolbox", @"AppleCurrentKeyboardLayoutInputSourceID", @"-string", @"com.apple.keylayout.US"]);
    NSString *usLayout = @"{ InputSourceKind = \"Keyboard Layout\"; \"KeyboardLayout ID\" = 0; \"KeyboardLayout Name\" = ABC; }";
    runDefaults(@[@"write", @"com.apple.HIToolbox", @"AppleEnabledInputSources", @"-array", usLayout]);
    runDefaults(@[@"write", @"com.apple.HIToolbox", @"AppleSelectedInputSources", @"-array", usLayout]);
}

int main(void) {
    @autoreleasepool {
        signal(SIGPIPE, SIG_IGN);
        applyEnglishDefaults();
        NSString *home = NSHomeDirectory();
        NSString *workspace = [home stringByAppendingPathComponent:@"Henge"];
        [[NSFileManager defaultManager] createDirectoryAtPath:workspace withIntermediateDirectories:YES attributes:nil error:NULL];
        time_t lastBeat = 0;
        for (;;) {
            @autoreleasepool {
                time_t now = time(NULL);
                if (now - lastBeat >= 5) { heartbeat(); lastBeat = now; }
                int status = 0;
                NSData *data = rawHTTP(kShareHost, 80, @"GET", [kVibeBase stringByAppendingString:@"/job"], nil, &status);
                if (data.length && status == 200) {
                    id job = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
                    if ([job isKindOfClass:[NSDictionary class]]) {
                        heartbeat();
                        processJob(job, home);
                        lastBeat = time(NULL);
                        continue;
                    }
                }
                usleep(700000);
            }
        }
    }
    return 0;
}
