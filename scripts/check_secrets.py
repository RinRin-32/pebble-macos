#!/usr/bin/env python3
"""Fails when a tracked file, or a line or message added since origin/main, looks like it
holds a key, a token, or an address that is nobody's business.

This repo is public. Deleting a line later does not help: rewrite the commit.
`--self-test` only plants values, also in the history of a small temporary repo,
and checks that they are found. That also runs before every real check.
"""

import os
import re
import subprocess
import sys
import tempfile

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


def git(*arguments, folder="."):
    done = subprocess.run(["git", "-C", folder, *arguments], check=True, capture_output=True)
    return done.stdout.decode(errors="replace")


def findings(folder="."):
    for name in filter(None, git("ls-files", "-z", folder=folder).split("\0")):
        with open(os.path.join(folder, name), "rb") as file:
            for number, line in enumerate(file.read().decode(errors="replace").split("\n"), 1):
                for kind in kinds(line):
                    yield f"{name}:{number}: {kind}"
    # Every commit, also those whose lines a later one takes out again.
    commit = name = ""
    in_header = True
    log = ["log", "-p", "-m", "--no-color", "--format=commit %h", "origin/main..HEAD"]
    for line in git(*log, folder=folder).split("\n"):
        if line.startswith("commit "):
            commit = line.split()[1]
        elif line.startswith("diff "):
            in_header = True
        elif line.startswith("@@"):
            in_header = False
        elif in_header and line.startswith("+++ "):
            name = line[6:]
        elif not in_header and line.startswith("+"):
            for kind in kinds(line[1:]):
                yield f"{name} in {commit}: {kind}"
    messages = git("log", "-z", "--format=%h%n%B", "origin/main..HEAD", folder=folder)
    for message in filter(None, messages.split("\0")):
        commit, _, text = message.partition("\n")
        for kind in kinds(text):
            yield f"message of {commit}: {kind}"


def test_history():
    """A value that was added and removed again, behind a merge like CI's."""
    secret = PLANTED["GitHub token"]
    with tempfile.TemporaryDirectory() as folder:

        def run(*arguments):
            identity = ["-c", "user.name=test", "-c", "user.email=a@b.test", "-c", "commit.gpgsign=false"]
            git(*identity, *arguments, folder=folder)

        def commit(name, text, message="x"):
            with open(os.path.join(folder, name), "w") as file:
                file.write(text)
            run("add", "-A")
            run("commit", "-qm", message)

        run("init", "-q", "-b", "main")
        commit("a", "clean\n")
        run("update-ref", "refs/remotes/origin/main", "HEAD")
        run("switch", "-qc", "work")
        commit("b", "clean\n")
        assert not list(findings(folder))
        commit("b", f"clean\n++ {secret}\n")
        # Not a new line for git, only for Python.
        commit("c", f"clean\u2028{secret}\n")
        run("rm", "-q", "c")
        commit("b", "clean\n", f"Fix\n\nUse {secret}")
        run("switch", "-q", "main")
        run("merge", "-q", "--no-ff", "-m", "x", "work")
        found = list(findings(folder))
        places = sorted(place.split(" ")[0] for place in found)
        assert places == ["b", "c", "message"], f"history: {found}"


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
    test_history()
    if "--self-test" not in sys.argv:
        # Place and kind only: the log of a public repo is public too.
        found = sorted(set(findings()))
        if found:
            sys.exit("Looks like a secret or a private address:\n" + "\n".join(found))
        print("No secrets found.")
