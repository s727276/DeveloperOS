    if (!strcmp(what, "vibe-agent") && !strcmp(r->method, "GET")) return serve_helper(c, r, vibe_agent_path);
    if (!strcmp(what, "vibe-xcode-ios.sh") && !strcmp(r->method, "GET")) return serve_helper(c, r, vibe_xcode_script);
    if (!strcmp(what, "vibe-build-ios.sh") && !strcmp(r->method, "GET")) return serve_helper(c, r, vibe_build_script);
    if (!strcmp(what, "vibe-sign-ipa.sh") && !strcmp(r->method, "GET")) return serve_helper(c, r, vibe_sign_script);
    if (!strcmp(what, "vibe-install") && !strcmp(r->method, "GET")) {
        if (body_discard(c, r) != 0) return -1;
        return respond(c, r, 200, "OK", "Content-Type: text/plain\r\n", vibe_install_script, sizeof vibe_install_script - 1);
    }
    if (!strcmp(what, "vibe/job") && !strcmp(r->method, "GET")) {
        if (body_discard(c, r) != 0) return -1;
        char *job = hv_vibe_take_job();
        if (!job) return respond_empty(c, r, 204, "No Content");
        int rc = respond(c, r, 200, "OK", "Content-Type: application/json\r\n", job, strlen(job));
        free(job);
        return rc;
    }
    if (!strcmp(what, "vibe/event") && !strcmp(r->method, "POST")) {
        size_t len = 0;
        char *body = body_small(c, r, &len);
        if (!body) return -1;
        hv_vibe_push_event(body);
        free(body);
        return respond_empty(c, r, 204, "No Content");
    }
    if (!strcmp(what, "vibe/heartbeat") && !strcmp(r->method, "POST")) {
        if (body_discard(c, r) != 0) return -1;
        hv_vibe_heartbeat();
        return respond_empty(c, r, 204, "No Content");
    }
    if (!strcmp(what, "vibe/cancel") && !strcmp(r->method, "GET")) {
        if (body_discard(c, r) != 0) return -1;
        char id[100] = {0};
        const char *q = strstr(r->query, "id=");
        if (q) {
            q += 3;
            size_t n = 0;
            while (q[n] && q[n] != '&' && n + 1 < sizeof id) { id[n] = q[n]; n++; }
        }
        return hv_vibe_is_cancelled(id) ? respond(c, r, 200, "OK", "Content-Type: text/plain\r\n", "yes", 3)
                                        : respond_empty(c, r, 204, "No Content");
    }
    if (!strcmp(what, "vibe/approval") && !strcmp(r->method, "GET")) {
        if (body_discard(c, r) != 0) return -1;
        char id[100] = {0};
        const char *q = strstr(r->query, "id=");
        if (q) {
            q += 3;
            size_t n = 0;
            while (q[n] && q[n] != '&' && n + 1 < sizeof id) { id[n] = q[n]; n++; }
        }
        int answer = hv_vibe_take_approval(id);
        if (answer == 1) return respond(c, r, 200, "OK", "Content-Type: text/plain\r\n", "yes", 3);
        if (answer == -1) return respond(c, r, 200, "OK", "Content-Type: text/plain\r\n", "no", 2);
        return respond_empty(c, r, 204, "No Content");
    }
    if (!strcmp(what, "vibe/health") && !strcmp(r->method, "GET")) {
        if (body_discard(c, r) != 0) return -1;
        char body[96];
        long ago = hv_vibe_agent_ago();
        snprintf(body, sizeof body, "{\"agent\":%s,\"ago\":%ld}", ago >= 0 && ago < 45 ? "true" : "false", ago);
        return respond(c, r, 200, "OK", "Content-Type: application/json\r\n", body, strlen(body));
    }
