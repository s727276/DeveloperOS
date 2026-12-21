/* ---- Vibe agent transport ----
   Included by share.c after its text helpers. The phone leaves one job for the helper in macOS; the
   helper polls for it, runs it, and posts short progress events back. */

#define VIBE_EVENTS 256
static pthread_mutex_t vibe_mu = PTHREAD_MUTEX_INITIALIZER;
static char *vibe_job;
static int vibe_job_waiting;
static char vibe_cancel_id[128];
static char vibe_approval_job[128];
static int vibe_approval_answer;
static char *vibe_events[VIBE_EVENTS];
static unsigned long long vibe_seqs[VIBE_EVENTS];
static unsigned long long vibe_next_seq = 1;
static time_t vibe_seen;

int hv_vibe_put_job(const char *json) {
    if (!json || !*json) return -1;
    pthread_mutex_lock(&vibe_mu);
    if (vibe_job_waiting || vibe_job) {
        pthread_mutex_unlock(&vibe_mu);
        return -2;
    }
    vibe_job = strdup(json);
    vibe_job_waiting = vibe_job != NULL;
    pthread_mutex_unlock(&vibe_mu);
    return vibe_job ? 0 : -1;
}

char *hv_vibe_take_job(void) {
    pthread_mutex_lock(&vibe_mu);
    char *job = vibe_job_waiting ? vibe_job : NULL;
    vibe_job = NULL;
    vibe_job_waiting = 0;
    pthread_mutex_unlock(&vibe_mu);
    return job;
}

void hv_vibe_cancel(const char *job_id) {
    pthread_mutex_lock(&vibe_mu);
    snprintf(vibe_cancel_id, sizeof vibe_cancel_id, "%s", job_id ? job_id : "");
    /* A job still waiting is left for the helper: it sees the cancel and answers Stopped, so the
       phone always gets a result and never waits forever. */
    pthread_mutex_unlock(&vibe_mu);
}

int hv_vibe_is_cancelled(const char *job_id) {
    if (!job_id || !*job_id) return 0;
    pthread_mutex_lock(&vibe_mu);
    int yes = vibe_cancel_id[0] && !strcmp(vibe_cancel_id, job_id);
    pthread_mutex_unlock(&vibe_mu);
    return yes;
}

void hv_vibe_decide_approval(const char *job_id, int approved) {
    if (!job_id || !*job_id) return;
    pthread_mutex_lock(&vibe_mu);
    snprintf(vibe_approval_job, sizeof vibe_approval_job, "%s", job_id);
    vibe_approval_answer = approved ? 1 : -1;
    pthread_mutex_unlock(&vibe_mu);
}

int hv_vibe_take_approval(const char *job_id) {
    if (!job_id || !*job_id) return 0;
    pthread_mutex_lock(&vibe_mu);
    int answer = (vibe_approval_job[0] && !strcmp(vibe_approval_job, job_id)) ? vibe_approval_answer : 0;
    if (answer != 0) {
        vibe_approval_job[0] = 0;
        vibe_approval_answer = 0;
    }
    pthread_mutex_unlock(&vibe_mu);
    return answer;
}

void hv_vibe_push_event(const char *json) {
    if (!json || !*json) return;
    pthread_mutex_lock(&vibe_mu);
    unsigned long long seq = vibe_next_seq++;
    unsigned slot = (unsigned)(seq % VIBE_EVENTS);
    free(vibe_events[slot]);
    vibe_events[slot] = strdup(json);
    vibe_seqs[slot] = vibe_events[slot] ? seq : 0;
    vibe_seen = time(NULL);
    pthread_mutex_unlock(&vibe_mu);
}

char *hv_vibe_take_events(unsigned long long since, unsigned long long *next) {
    if (next) *next = since;
    Text t = {0};
    pthread_mutex_lock(&vibe_mu);
    unsigned long long low = vibe_next_seq > VIBE_EVENTS ? vibe_next_seq - VIBE_EVENTS : 1;
    if (since + 1 > low) low = since + 1;
    for (unsigned long long seq = low; seq < vibe_next_seq; seq++) {
        unsigned slot = (unsigned)(seq % VIBE_EVENTS);
        if (vibe_seqs[slot] != seq || !vibe_events[slot]) continue;
        addf(&t, "{\"seq\":%llu,\"event\":%s}\n", seq, vibe_events[slot]);
        if (next) *next = seq;
    }
    pthread_mutex_unlock(&vibe_mu);
    return t.s;
}

void hv_vibe_heartbeat(void) {
    pthread_mutex_lock(&vibe_mu);
    vibe_seen = time(NULL);
    pthread_mutex_unlock(&vibe_mu);
}

long hv_vibe_agent_ago(void) {
    pthread_mutex_lock(&vibe_mu);
    long ago = vibe_seen ? (long)(time(NULL) - vibe_seen) : -1;
    pthread_mutex_unlock(&vibe_mu);
    return ago;
}

void hv_vibe_reset(void) {
    pthread_mutex_lock(&vibe_mu);
    free(vibe_job);
    vibe_job = NULL;
    vibe_job_waiting = 0;
    vibe_cancel_id[0] = 0;
    vibe_approval_job[0] = 0;
    vibe_approval_answer = 0;
    for (unsigned i = 0; i < VIBE_EVENTS; i++) {
        free(vibe_events[i]);
        vibe_events[i] = NULL;
        vibe_seqs[i] = 0;
    }
    vibe_next_seq = 1;
    vibe_seen = 0;
    pthread_mutex_unlock(&vibe_mu);
}

void hv_vibe_free(void *p) { free(p); }

void hv_share_set_vibe_agent(const char *vibe_agent) {
    if (vibe_agent) snprintf(vibe_agent_path, sizeof vibe_agent_path, "%s", vibe_agent);
}

void hv_share_set_vibe_scripts(const char *xcode, const char *build, const char *sign) {
    if (xcode) snprintf(vibe_xcode_script, sizeof vibe_xcode_script, "%s", xcode);
    if (build) snprintf(vibe_build_script, sizeof vibe_build_script, "%s", build);
    if (sign) snprintf(vibe_sign_script, sizeof vibe_sign_script, "%s", sign);
}

static int serve_helper(Conn *c, Request *r, const char *path) {
    if (body_discard(c, r) != 0) return -1;
    int fd = path[0] ? open(path, O_RDONLY) : -1;
    struct stat st;
    if (fd < 0 || fstat(fd, &st) != 0) {
        if (fd >= 0) close(fd);
        return respond_empty(c, r, 404, "Not Found");
    }
    char *data = malloc((size_t)st.st_size);
    ssize_t got = data ? pread(fd, data, (size_t)st.st_size, 0) : -1;
    close(fd);
    int rc = got == st.st_size ? respond(c, r, 200, "OK", "Content-Type: application/octet-stream\r\n", data, (size_t)got)
                               : respond_empty(c, r, 500, "Internal Server Error");
    free(data);
    return rc;
}

/* What "curl -s http://10.0.2.4/.henge/vibe-install | sh" runs in macOS, after the Henge install script. */
static const char vibe_install_script[] =
    "#!/bin/sh\n"
    "D=\"$HOME/Library/Application Support/DeveloperOS\"\n"
    "VP=\"$HOME/Library/LaunchAgents/com.andrew.developeros.agent.plist\"\n"
    "mkdir -p \"$D\" \"$HOME/Library/LaunchAgents\"\n"
    "defaults write -g AppleLanguages -array en-US 2>/dev/null\n"
    "defaults write -g AppleLocale -string en_US 2>/dev/null\n"
    "defaults write com.apple.HIToolbox AppleCurrentKeyboardLayoutInputSourceID -string com.apple.keylayout.US 2>/dev/null\n"
    "defaults write com.apple.HIToolbox AppleEnabledInputSources -array '{ InputSourceKind = \"Keyboard Layout\"; \"KeyboardLayout ID\" = 0; \"KeyboardLayout Name\" = ABC; }' 2>/dev/null\n"
    "defaults write com.apple.HIToolbox AppleSelectedInputSources -array '{ InputSourceKind = \"Keyboard Layout\"; \"KeyboardLayout ID\" = 0; \"KeyboardLayout Name\" = ABC; }' 2>/dev/null\n"
    "launchctl bootout \"gui/$(id -u)/com.andrew.developeros.agent\" 2>/dev/null\n"
    "launchctl bootout \"gui/$(id -u)/com.hengevibe.agent\" 2>/dev/null\n"
    "curl -fsS http://" HV_SHARE_ADDR "/.henge/vibe-agent | gunzip > \"$D/vibe-agent\" || { echo 'Could not fetch the Developer OS helper.'; exit 1; }\n"
    "chmod 755 \"$D/vibe-agent\"\n"
    "cat > \"$VP\" <<EOF\n"
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
    "<plist version=\"1.0\"><dict>\n"
    "<key>Label</key><string>com.andrew.developeros.agent</string>\n"
    "<key>ProgramArguments</key><array><string>$D/vibe-agent</string></array>\n"
    "<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>\n"
    "<key>LimitLoadToSessionType</key><string>Aqua</string>\n"
    "<key>ProcessType</key><string>Background</string>\n"
    "</dict></plist>\n"
    "EOF\n"
    "launchctl bootstrap \"gui/$(id -u)\" \"$VP\"\n"
    "echo 'Developer OS helper is running. You can close this window.'\n";
