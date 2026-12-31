#!/usr/bin/env python3
"""Fails when a tracked file, or a line added since origin/main, looks like it
holds a key, a token, or an address that is nobody's business.

This repo is public. Deleting a line later does not help: rewrite the commit.
`--self-test` plants one value of each kind and checks that it is found.
"""

import re
import subprocess
import sys

PATTERNS = {
    "private key": r"-----BEGIN [A-Z ]*PRIVATE KEY",
    "GitHub token": r"\b(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,})",
    "API key": r"\bsk-[A-Za-z0-9_-]{20,}",
    "AWS key": r"\bAKIA[0-9A-Z]{16}\b",
    "Slack token": r"\bxox[abprs]-[A-Za-z0-9-]{10,}",
    "login token": r"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}",
    "Tailscale name": r"\b[A-Za-z0-9-]+\.ts\.net\b",
    "Tailscale address": r"\b100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d{1,3}\.\d{1,3}\b",
    "private address": r"\b(?:192\.168|10\.\d{1,3})\.\d{1,3}\.\d{1,3}\b",
    "home folder": r"/(?:Users|home)/[A-Za-z][\w.-]+",
    "email": r"\b[\w.%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}\b",
}
# Whole values that are fine, not lines: another value beside one still counts.
ALLOWED = re.compile(r"noreply@anthropic\.com|git@github\.com|/Users/runner|[\w.%+-]+@(?:[\w-]+\.)*(?:example|test|invalid)")
PLANTED = {
    "private key": "-----BEGIN RSA " + "PRIVATE KEY-----",
    "GitHub token": "ghp_" + "a1" * 18,
    "API key": "sk-" + "a1" * 12,
    "AWS key": "AKIA" + "A1" * 8,
    "Slack token": "xoxb-" + "1" * 12,
    "login token": "eyJ" + "a" * 12 + "." + "eyJ" + "b" * 12,
    "Tailscale name": "host.tail1234.ts" + ".net",
    "Tailscale address": "100." + "101.102.103",
    "private address": "192." + "168.1.20",
    "home folder": "/Users" + "/somebody/file",
    "email": "somebody@" + "mail.example.org",
}


def kinds(line):
    return [
        kind
        for kind, pattern in PATTERNS.items()
        if any(not ALLOWED.fullmatch(match.group()) for match in re.finditer(pattern, line))
    ]


def git(*arguments):
    done = subprocess.run(["git", *arguments], check=True, capture_output=True)
    return done.stdout.decode(errors="replace")


def findings():
    for name in filter(None, git("ls-files", "-z").split("\0")):
        with open(name, "rb") as file:
            for number, line in enumerate(file.read().decode(errors="replace").splitlines(), 1):
                for kind in kinds(line):
                    yield f"{name}:{number}: {kind}"
    commit = name = ""
    log = ["log", "-p", "-m", "--first-parent", "--no-color", "--format=commit %h", "origin/main..HEAD"]
    for line in git(*log).splitlines():
        if line.startswith("commit "):
            commit = line.split()[1]
        elif line.startswith("+++ "):
            name = line[6:]
        elif line.startswith("+"):
            for kind in kinds(line[1:]):
                yield f"{name} in {commit}: {kind}"


def self_test():
    assert PLANTED.keys() == PATTERNS.keys()
    for kind, value in PLANTED.items():
        # In a sentence, and next to a value that is allowed.
        for line in (value, f'x = "{value}",', f"noreply@anthropic.com {value} end"):
            assert kind in kinds(line), f"not found: {kind}"
    for line in ("noreply@anthropic.com", "a@b.test", "version 10.15.7", "uses: actions/checkout@9c091b # v7"):
        assert not kinds(line), f"wrongly found: {line}"


if __name__ == "__main__":
    self_test()
    if "--self-test" not in sys.argv:
        # Place and kind only: the log of a public repo is public too.
        found = sorted(set(findings()))
        if found:
            sys.exit("Looks like a secret or a private address:\n" + "\n".join(found))
        print("No secrets found.")
