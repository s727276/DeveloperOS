#!/usr/bin/env python3
"""One-shot patch: wire the Vibe transport includes into host/share.c and update the setup command."""
from pathlib import Path

share = Path("host/share.c")
s = share.read_text()


def once(old, new):
    global s
    assert s.count(old) == 1, f"anchor count {s.count(old)}: {old[:60]!r}"
    s = s.replace(old, new, 1)


once("static char agent_path[PATH_MAX];\n",
     "static char agent_path[PATH_MAX];\nstatic char vibe_agent_path[PATH_MAX];\n")
anchor = "/* ---- /.henge/ ---- */\n"
once(anchor, "#include \"vibe_transport.inc\"\n\n" + anchor)
once('    if (!strcmp(what, "agent") && !strcmp(r->method, "GET")) return serve_agent(c, r);\n',
     '    if (!strcmp(what, "agent") && !strcmp(r->method, "GET")) return serve_agent(c, r);\n#include "vibe_routes.inc"\n')
share.write_text(s)

sharing = Path("ios/Henge/Sharing.swift")
t = sharing.read_text()
old = 'static let setUpCommand = "curl -s http://10.0.2.4/.henge/install | sh"'
new = 'static let setUpCommand = "curl -s http://10.0.2.4/.henge/install | sh && curl -s http://10.0.2.4/.henge/vibe-install | sh"'
assert t.count(old) == 1
sharing.write_text(t.replace(old, new, 1))
print("Vibe share patch applied.")
