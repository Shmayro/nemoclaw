#!/bin/bash
# Build-time NemoClaw install, run once from the Dockerfile.
#
# Uses NVIDIA's own installer (scripts/install.sh of the selected ref) but only
# its CLI phase: a Docker build has no Docker daemon, so the installer's host
# preparation and onboarding phases cannot run here. Onboarding runs later,
# inside the container, with `nemoclaw onboard`.
#
# NEMOCLAW_REF: a release tag (v0.0.145), `lkg` (NVIDIA's last known good,
# the official installer's default) or a branch/sha (the head commit of
# NVIDIA's `v0` branch for edge builds).
set -euo pipefail

REF="${NEMOCLAW_REF:-lkg}"
SRC=/opt/nemoclaw

# Treeless clone: full commit history and tags (cheap), files only for the
# checked-out commit, so `git describe` can name any ref.
git clone -q --filter=tree:0 --no-checkout https://github.com/NVIDIA/NemoClaw.git "$SRC"
git -C "$SRC" -c advice.detachedHead=false checkout -q --detach "$REF"

# Stamp the version the way NVIDIA's installer does (.version), from the
# nearest release tag: 0.0.145 for a release, 0.1.1-16-g9e197055 for a commit
# after it. A commit no release tag reaches (a branch cut apart from the
# releases) gets 0.0.0-g<sha> instead of failing the build.
if ! version="$(git -C "$SRC" describe --tags --match 'v[0-9]*' --exclude '*-msi-*' 2>/dev/null)"; then
  version="v0.0.0-g$(git -C "$SRC" rev-parse --short=8 HEAD)"
fi
echo "${version#v}" > "$SRC/.version"
echo "Building NemoClaw $(cat "$SRC/.version") from ${REF}"

export NEMOCLAW_NON_INTERACTIVE=1 NEMOCLAW_ACCEPT_THIRD_PARTY_SOFTWARE=1 NEMOCLAW_NO_EXPRESS=1
export NEMOCLAW_INSTALL_TAG="$REF"

# shellcheck disable=SC1091
source "$SRC/scripts/install.sh"
# Read by the sourced installer functions.
# shellcheck disable=SC2034
NON_INTERACTIVE=1
# shellcheck disable=SC2034
ACCEPT_THIRD_PARTY_SOFTWARE=1
install_nemoclaw
verify_nemoclaw

# OpenShell CLI at the exact version this NemoClaw pins, into /usr/local/bin.
_NEMOCLAW_OPENSHELL_INSTALL_DIR=/usr/local/bin bash "$SRC/scripts/install-openshell.sh"

# Record what was built, for labels, the smoke test and the README badges.
git -C "$SRC" rev-parse HEAD > /opt/nemoclaw-build-commit
nemoclaw --version | tee /opt/nemoclaw-build-version
openshell --version | tee /opt/openshell-build-version
