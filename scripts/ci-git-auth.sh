#!/usr/bin/env bash
# Configure HTTPS credentials for component repositories in CI.
#
# Public component repositories clone without credentials. When the
# organization keeps them private, set COMPONENT_TOKEN to a fine-grained
# token with Contents: Read on those repositories; this script stores it in
# the runner's ephemeral credential store so `git clone` and `./run.sh fetch`
# can authenticate after the SSH-to-HTTPS URL rewrite.
set -euo pipefail

token="${COMPONENT_TOKEN:-}"
if [ -z "$token" ]; then
    exit 0
fi

umask 077
printf 'https://x-access-token:%s@github.com\n' "$token" >"$HOME/.git-credentials"
chmod 600 "$HOME/.git-credentials"
git config --global credential.helper store
