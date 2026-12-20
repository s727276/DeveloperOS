#!/usr/bin/env python3
"""Temporary fix: use the Objective-C lowercaseString accessor for the endpoint scheme."""
from pathlib import Path

path = Path("tools/vibe-agent.m")
text = path.read_text()
old = 'if (![url.scheme.lowercased isEqualToString:@"http"])'
new = 'if (![[url.scheme lowercaseString] isEqualToString:@"http"])'
assert text.count(old) == 1
path.write_text(text.replace(old, new, 1))
print("Fixed endpoint scheme check.")
