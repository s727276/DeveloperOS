// Vibe agent: runs inside the hidden macOS virtual Mac as a LaunchAgent (com.hengevibe.agent).
// It polls the phone's share server at 10.0.2.4 for one job, runs an OpenAI-compatible tool loop,
// executes shell commands in ~/Henge, and posts short progress events back. Nothing is stored on disk
// here except command output in the system temporary folder (removed at once).
#import <Foundation/Foundation.h>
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
static const NSUInteger kEventTextMax = 3500;
static const NSUInteger kModelTextMax = 12000;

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

static NSString *textOf(id value) {
    if ([value isKindOfClass:[NSString class]]) return value;
    return nil;
}

// Plain HTTP on purpose: the share server is on a private slirp address and has no TLS. URLSession's
// App Transport Security refuses http:// in a command-line tool, so this uses a socket directly.
static NSData *rawHTTPAuth(NSString *host, int port, NSString *method, NSString *path, NSData *body, NSString *bearer, int *statusOut) {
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
    NSString *auth = bearer.length ? [NSString stringWithFormat:@"Authorization: Bearer %@\r\n", bearer] : @"";
    NSString *head = [NSString stringWithFormat:@"%@ %@ HTTP/1.1\r\nHost: %@\r\nContent-Type: application/json\r\n%@Content-Length: %lu\r\nConnection: close\r\n\r\n",
                      method, path, host, auth, (unsigned long)payload.length];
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

static NSData *rawHTTP(NSString *host, int port, NSString *method, NSString *path, NSData *body, int *statusOut) {
    return rawHTTPAuth(host, port, method, path, body, nil, statusOut);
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

static NSString *stringOrEmpty(id value) {
    return [value isKindOfClass:[NSString class]] ? value : @"";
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

static NSData *httpsPost(NSURL *url, NSString *apiKey, NSData *body, NSError **errorOut, long *statusOut) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:180];
    request.HTTPMethod = @"POST";
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:[NSString stringWithFormat:@"Bearer %@", apiKey] forHTTPHeaderField:@"Authorization"];
    [request setValue:@"HengeVibe/1.0" forHTTPHeaderField:@"User-Agent"];
    request.HTTPBody = body;
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 180;
    config.timeoutIntervalForResource = 240;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSData *answer = nil;
    __block NSError *answerError = nil;
    __block long status = 0;
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        answer = data;
        answerError = error;
        if ([response isKindOfClass:[NSHTTPURLResponse class]]) status = ((NSHTTPURLResponse *)response).statusCode;
        dispatch_semaphore_signal(done);
    }];
    [task resume];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_SEC)) != 0) {
        [task cancel];
        if (errorOut) *errorOut = [NSError errorWithDomain:@"HengeVibe" code:1 userInfo:@{NSLocalizedDescriptionKey: @"The model request timed out."}];
        if (statusOut) *statusOut = 0;
        [session invalidateAndCancel];
        return nil;
    }
    [session finishTasksAndInvalidate];
    if (errorOut) *errorOut = answerError;
    if (statusOut) *statusOut = status;
    return answer;
}

// HTTPS goes through URLSession. A plain http:// endpoint (a LAN model server, for example) uses the
// same socket helper as the share server, so App Transport Security never blocks it. Returns nil and
// fills errorOut on a connection failure; a non-2xx HTTP answer still returns its body in answer.
static NSData *postModel(NSURL *url, NSString *apiKey, NSData *body, NSError **errorOut, long *statusOut) {
    if (![[url.scheme lowercaseString] isEqualToString:@"http"]) return httpsPost(url, apiKey, body, errorOut, statusOut);
    NSString *host = url.host;
    if (!host.length) {
        if (errorOut) *errorOut = [NSError errorWithDomain:@"HengeVibe" code:2 userInfo:@{NSLocalizedDescriptionKey: @"The endpoint has no host name."}];
        if (statusOut) *statusOut = 0;
        return nil;
    }
    int port = url.port ? url.port.intValue : 80;
    NSString *path = url.path.length ? url.path : @"/";
    if (url.query.length) path = [path stringByAppendingFormat:@"?%@", url.query];
    int status = 0;
    NSData *answer = rawHTTPAuth(host, port, @"POST", path, body, apiKey, &status);
    if (statusOut) *statusOut = status;
    if (status == 0) {
        if (errorOut) *errorOut = [NSError errorWithDomain:@"HengeVibe" code:3 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Could not connect to %@ on port %d.", host, port]}];
        return nil;
    }
    return answer ?: [NSData data];
}

static NSString *chatCompletionsURL(NSString *endpoint) {
    NSString *base = [endpoint stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([base hasSuffix:@"/"]) base = [base substringToIndex:base.length - 1];
    if ([base hasSuffix:@"/chat/completions"]) return base;
    return [base stringByAppendingString:@"/chat/completions"];
}

static NSString *systemPrompt(void) {
    return @"You are Vibe, a coding agent running inside a hidden macOS virtual machine on the user's iPhone. The user is blind and talks to you by voice through a chat screen. They never see or control the Mac desktop.\n"
           @"How to work:\n"
           @"- Use run_shell to do the work. Make one clear change or check per call. Read output before the next step.\n"
           @"- The shared folder is ~/Henge. It is the same folder the user sees in the Files app under HengeVibe, Shared. Keep projects in subfolders of ~/Henge. Put finished unsigned IPA files in ~/Henge too.\n"
           @"- You may install tools with Homebrew or other installers, and install Xcode command line tools. Commands run as the Mac's user. If a Mac password was supplied, sudo already has it, so use sudo -n or normal sudo without asking for a password. Never print passwords, API keys, or tokens.\n"
           @"- Do not ask the user to look at or touch the Mac. Do not sign in to an Apple Account. Do not sign IPAs. Unsigned IPA output is correct.\n"
           @"- Some installs are slow because the Mac is emulated. For a very long install, run it in the background with output in a log under ~/Henge/.vibe, then check the log in later calls.\n"
           @"- Speak to the user in short, plain sentences. No markdown, no lists, no code blocks. Say what you found and what you will try next before each command.\n"
           @"- When the task is finished, call finish with a short spoken summary and the folder or file names the user can find in Files. If something failed and cannot be fixed, call finish and say so plainly.";
}

static NSArray *toolDefinitions(void) {
    return @[
        @{@"type": @"function", @"function": @{
              @"name": @"run_shell",
              @"description": @"Run one non-interactive zsh command in the shared folder ~/Henge on the hidden Mac. Use it to inspect files, write code, install tools, build projects and copy finished unsigned IPAs into ~/Henge. Long installs should run in the background with a log file. The Mac password, if set, is available to sudo; never print it.",
              @"parameters": @{@"type": @"object", @"properties": @{
                                    @"command": @{@"type": @"string", @"description": @"The complete shell command to run."},
                                    @"purpose": @{@"type": @"string", @"description": @"One short sentence, in plain words, that tells the user what this command does."},
                                    @"timeout_seconds": @{@"type": @"integer", @"description": @"Maximum seconds to wait, from 1 to 1800. Default 180."}},
                              @"required": @[@"command", @"purpose"]}}},
        @{@"type": @"function", @"function": @{
              @"name": @"finish",
              @"description": @"Finish this request and give the user a short spoken summary. Use plain sentences. Include where the files are in the shared folder.",
              @"parameters": @{@"type": @"object", @"properties": @{
                                    @"summary": @{@"type": @"string", @"description": @"Short plain-language summary for the user."}},
                              @"required": @[@"summary"]}}}
    ];
}

static NSString *providerErrorText(NSData *data) {
    if (!data.length) return @"";
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if ([obj isKindOfClass:[NSDictionary class]]) {
        id err = obj[@"error"];
        if ([err isKindOfClass:[NSDictionary class]]) {
            NSString *m = textOf(err[@"message"]);
            if (m.length) return m;
        }
        NSString *m = textOf(obj[@"message"]) ?: textOf(err);
        if (m.length) return m;
    }
    NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return s ?: @"";
}

static void processJob(NSDictionary *job, NSString *home) {
    NSString *jobId = stringOrEmpty(job[@"id"]);
    if (!jobId.length) jobId = NSUUID.UUID.UUIDString;
    NSString *prompt = stringOrEmpty(job[@"prompt"]);
    NSString *apiKey = stringOrEmpty(job[@"apiKey"]);
    NSString *endpoint = stringOrEmpty(job[@"endpoint"]);
    NSString *model = stringOrEmpty(job[@"model"]);
    NSString *sudoPassword = stringOrEmpty(job[@"sudoPassword"]);
    NSString *folder = stringOrEmpty(job[@"workspace"]);
    if (!folder.length || [folder hasPrefix:@"/"] || [folder containsString:@".."]) folder = @"Henge";
    NSString *workspace = [home stringByAppendingPathComponent:folder];
    [[NSFileManager defaultManager] createDirectoryAtPath:workspace withIntermediateDirectories:YES attributes:nil error:NULL];
    if (!prompt.length) { postEvent(jobId, @"result", @"The prompt was empty."); return; }
    if (!apiKey.length || !endpoint.length || !model.length) {
        postEvent(jobId, @"result", @"I need a model API key, endpoint and model name first. Open Settings and fill them in.");
        return;
    }
    postEvent(jobId, @"status", @"I am starting on this.");
    NSMutableArray *messages = [@[
        @{@"role": @"system", @"content": systemPrompt()},
        @{@"role": @"user", @"content": prompt}
    ] mutableCopy];
    NSInteger maxSteps = 28;
    if ([job[@"maxSteps"] isKindOfClass:[NSNumber class]]) maxSteps = MAX(2, MIN(80, [job[@"maxSteps"] integerValue]));
    NSString *urlString = chatCompletionsURL(endpoint);
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url || !url.scheme) {
        postEvent(jobId, @"result", @"The model endpoint is not a valid web address. Check it in Settings.");
        return;
    }
    for (NSInteger step = 0; step < maxSteps; step++) {
        if (jobCancelled(jobId)) { postEvent(jobId, @"result", @"Stopped."); return; }
        NSDictionary *payload = @{@"model": model, @"messages": messages, @"tools": toolDefinitions(), @"tool_choice": @"auto", @"temperature": @0.2};
        NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
        if (!body) { postEvent(jobId, @"result", @"I could not prepare the model request."); return; }
        NSError *netError = nil;
        long status = 0;
        NSData *answer = postModel(url, apiKey, body, &netError, &status);
        if (!answer) {
            postEvent(jobId, @"output", [NSString stringWithFormat:@"Model connection error: %@", netError.localizedDescription ?: @"unknown error"]);
            postEvent(jobId, @"result", @"I could not reach the model provider. Check the API key, endpoint and model name in Settings, and check that the Mac has a network connection.");
            return;
        }
        if (status < 200 || status >= 300) {
            NSString *why = clip(providerErrorText(answer), 900);
            if (why.length) postEvent(jobId, @"output", why);
            NSString *spoken = status == 401 || status == 403 ? @"The model provider refused the API key. Check the key in Settings." : [NSString stringWithFormat:@"The model provider returned an error, code %ld. Check the endpoint and model name in Settings.", status];
            postEvent(jobId, @"result", spoken);
            return;
        }
        id parsed = [NSJSONSerialization JSONObjectWithData:answer options:0 error:NULL];
        if (![parsed isKindOfClass:[NSDictionary class]]) { postEvent(jobId, @"result", @"The model provider sent an answer I could not read."); return; }
        NSArray *choices = parsed[@"choices"];
        NSDictionary *choice = [choices isKindOfClass:[NSArray class]] && choices.count ? choices[0] : nil;
        NSDictionary *message = [choice isKindOfClass:[NSDictionary class]] ? choice[@"message"] : nil;
        if (![message isKindOfClass:[NSDictionary class]]) {
            NSString *why = clip(providerErrorText(answer), 900);
            if (why.length) postEvent(jobId, @"output", why);
            postEvent(jobId, @"result", @"The model provider sent an answer without a message. Check that the endpoint is OpenAI-compatible and the model name is right.");
            return;
        }
        NSString *content = textOf(message[@"content"]) ?: @"";
        NSArray *toolCalls = [message[@"tool_calls"] isKindOfClass:[NSArray class]] ? message[@"tool_calls"] : @[];
        if (content.length) {
            NSString *said = oneLine(content, 700);
            if (said.length) postEvent(jobId, toolCalls.count ? @"status" : @"result", said);
        }
        if (!toolCalls.count) {
            if (!content.length) postEvent(jobId, @"result", @"I finished, but the model gave no summary.");
            return;
        }
        NSMutableDictionary *assistant = [@{@"role": @"assistant", @"content": content.length ? content : @""} mutableCopy];
        assistant[@"tool_calls"] = toolCalls;
        [messages addObject:assistant];
        BOOL finished = NO;
        for (NSDictionary *call in toolCalls) {
            if (![call isKindOfClass:[NSDictionary class]]) continue;
            NSString *callId = stringOrEmpty(call[@"id"]);
            NSDictionary *fn = [call[@"function"] isKindOfClass:[NSDictionary class]] ? call[@"function"] : @{};
            NSString *name = stringOrEmpty(fn[@"name"]);
            id rawArgs = fn[@"arguments"];
            NSDictionary *args = nil;
            if ([rawArgs isKindOfClass:[NSDictionary class]]) args = rawArgs;
            else if ([rawArgs isKindOfClass:[NSString class]]) {
                NSData *ad = [(NSString *)rawArgs dataUsingEncoding:NSUTF8StringEncoding];
                id a = ad ? [NSJSONSerialization JSONObjectWithData:ad options:0 error:NULL] : nil;
                if ([a isKindOfClass:[NSDictionary class]]) args = a;
            }
            if (!args) args = @{};
            if (jobCancelled(jobId)) { postEvent(jobId, @"result", @"Stopped."); return; }
            if ([name isEqualToString:@"finish"]) {
                NSString *summary = clip(stringOrEmpty(args[@"summary"]), 1100);
                postEvent(jobId, @"result", summary.length ? summary : @"I finished.");
                finished = YES;
                break;
            }
            if ([name isEqualToString:@"run_shell"] || [name isEqualToString:@"run"]) {
                NSString *command = stringOrEmpty(args[@"command"]);
                NSString *purpose = oneLine(stringOrEmpty(args[@"purpose"]), 300);
                if (!purpose.length) purpose = @"I am running a command.";
                if (!command.length) {
                    [messages addObject:@{@"role": @"tool", @"tool_call_id": callId, @"content": @"Error: command was empty."}];
                    continue;
                }
                NSTimeInterval timeout = 180;
                if ([args[@"timeout_seconds"] isKindOfClass:[NSNumber class]]) timeout = MAX(1, MIN(1800, [args[@"timeout_seconds"] doubleValue]));
                postEvent(jobId, @"status", purpose);
                postEvent(jobId, @"command", clip(command, 1000));
                int code = 0;
                NSString *output = runShell(command, timeout, jobId, sudoPassword, workspace, &code);
                postEvent(jobId, @"output", clip(output, 2200));
                BOOL cancelled = jobCancelled(jobId);
                NSString *forModel = [NSString stringWithFormat:@"Exit code: %d\n%@", code, clip(output, kModelTextMax)];
                [messages addObject:@{@"role": @"tool", @"tool_call_id": callId, @"content": forModel}];
                if (cancelled) { postEvent(jobId, @"result", @"Stopped."); return; }
                continue;
            }
            [messages addObject:@{@"role": @"tool", @"tool_call_id": callId, @"content": [NSString stringWithFormat:@"Error: unknown tool %@. Use run_shell or finish.", name]}];
        }
        if (finished) return;
    }
    postEvent(jobId, @"result", @"I reached the step limit for one request. Tell me to keep going and I will continue.");
}

int main(void) {
    @autoreleasepool {
        signal(SIGPIPE, SIG_IGN);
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
