#!/bin/bash
# Fails when a tracked file, or a line added since origin/main, looks like it
# holds a key, a token, or an address that is nobody's business. This repo is
# public. Deleting a line later does not help: rewrite the commit instead.
set -euo pipefail
cd "$(dirname "$0")/.."

patterns=(
    '-----BEGIN [A-Z ]*PRIVATE KEY'
    'gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}'
    'sk-[A-Za-z0-9_-]{20,}'
    'AKIA[0-9A-Z]{16}'
    'xox[abprs]-[A-Za-z0-9-]{10,}'
    'eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}'
    '[a-z0-9-]+\.ts\.net'
    '\b100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}\b'
    '/Users/[a-z][a-z0-9]+'
    '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.(com|net|org|me|io|dev|ch|de)\b'
)
allowed='noreply@anthropic\.com|git@github\.com|/Users/(runner|someone)'
expression="$(IFS='|'; echo "${patterns[*]}")"

# File and line only: the log of a public repo is public too.
found="$( {
    git grep -nIE -e "$expression" -- ':!scripts/check_secrets.sh' || true
    if git rev-parse -q --verify origin/main >/dev/null; then
        git log -p --no-color --format='commit %h' origin/main..HEAD -- . ':!scripts/check_secrets.sh' \
            | awk '/^commit /{c=$2} /^\+\+\+ /{f=substr($2,3)} /^\+[^+]/{print f ":" c ":" $0}' \
            | grep -E -e "$expression" || true
    fi
} | grep -vE "$allowed" | cut -d: -f1,2 | sort -u )" || true

if [ -n "$found" ]; then
    echo "Looks like a secret or a private address (file:line or file:commit):"
    echo "$found"
    exit 1
fi
echo "No secrets found."
