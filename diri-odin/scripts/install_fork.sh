#!/usr/bin/env bash
# Builds the fork as a release and installs it in Applications, keeping running agents (install.sh).
# DIRI_RELEASE=false: no usage statistics sent to upstream, and no upstream update over the fork.
set -euo pipefail
cd "$(dirname "$0")/.."
release="$(git describe --tags --abbrev=0 --match 'odin-v*')"
DIRI_RELEASE=false DIRI_VERSION="${release#odin-v}" exec scripts/install.sh "$@"
