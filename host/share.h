#ifndef HENGEVM_SHARE_H
#define HENGEVM_SHARE_H

#include <stddef.h>

/* What the Mac and the device share: a folder and the clipboard (see share.c). The guest reaches this
   at HV_SHARE_ADDR, port 80, which the network hands to the Unix socket. Returns 0, or -1 if the socket
   can't be made. agent is the gzipped helper that runs inside macOS, served to the guest; it may be NULL. */
#define HV_SHARE_ADDR "10.0.2.4"
int hv_share_start(const char *folder, const char *socket_path, const char *agent);
/* The gzipped Vibe helper, served at /.henge/vibe-agent. Call before or after hv_share_start. */
void hv_share_set_vibe_agent(const char *vibe_agent);
/* Build and sign scripts served at /.henge/vibe-xcode-ios.sh, vibe-build-ios.sh and vibe-sign-ipa.sh. */
void hv_share_set_vibe_scripts(const char *xcode, const char *build, const char *sign);

/* The device's clipboard, for the guest to pick up. */
void hv_share_set_clipboard(const char *text);
/* What the guest last copied, once: a malloc'd string, or NULL if nothing is new. */
char *hv_share_take_clipboard(void);
/* Seconds since the helper in macOS was last heard from, or -1 if it never has been. */
long hv_share_agent_seen(void);

/* ---- Vibe agent transport ----
   The device leaves one job for the helper in macOS. The helper polls for it, runs it, and posts short
   progress events back. Events are NDJSON objects: {"seq":N,"event":{...}}. All strings returned here are
   malloc'd and released with hv_vibe_free. */
int hv_vibe_put_job(const char *json);       /* 0 queued, -2 one is still waiting, -1 bad */
char *hv_vibe_take_job(void);                /* the waiting job, once, or NULL */
void hv_vibe_cancel(const char *job_id);     /* ask the helper to stop that job */
int hv_vibe_is_cancelled(const char *job_id);
void hv_vibe_push_event(const char *json);   /* called by the guest, through HTTP */
void hv_vibe_decide_approval(const char *job_id, int approved); /* 1 yes, 0 no */
int hv_vibe_take_approval(const char *job_id); /* 1 yes, -1 no, 0 waiting */
char *hv_vibe_take_events(unsigned long long since, unsigned long long *next);
void hv_vibe_heartbeat(void);
long hv_vibe_agent_ago(void);
void hv_vibe_reset(void);
void hv_vibe_free(void *p);

#endif
