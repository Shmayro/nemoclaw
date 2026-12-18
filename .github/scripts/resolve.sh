#!/bin/bash
# Decides what the pipeline builds, from NVIDIA/NemoClaw upstream and what is
# already on Docker Hub. Writes to $GITHUB_OUTPUT (or stdout when run locally):
#
#   stable_ref      vX.Y.Z tag that NVIDIA's `lkg` (last known good) points at
#   stable_version  X.Y.Z
#   edge_ref        commit sha of the NVIDIA/NemoClaw branch named by EDGE_BRANCH
#   matrix          JSON list of {channel, arch, runner, ref, version, commit} to build
#   push            true when the build may publish (default branch, not a PR)
#   no_cache        true for the weekly base-image refresh
#
# Rebuild rules: a push to main, a manual run or the weekly refresh builds both
# channels; the daily check builds a channel only when its upstream commit
# differs from the one recorded in the published image's labels.
#
# Env: EVENT_NAME, SCHEDULE (cron of the scheduled run), REF_NAME,
#      DEFAULT_BRANCH, IMAGE, EDGE_BRANCH.
set -euo pipefail

UPSTREAM=https://github.com/NVIDIA/NemoClaw.git
IMAGE="${IMAGE:-shmayro/nemoclaw}"
WEEKLY_CRON="${WEEKLY_CRON:-23 4 * * 1}"
# Edge follows the upstream branch of the release line `lkg` comes from: `v0`
# (the JS CLI this image installs). NVIDIA's default branch `v1` is a Rust
# rewrite the installer cannot build yet; move edge there with the v1 port.
EDGE_BRANCH="${EDGE_BRANCH:-v0}"
out="${GITHUB_OUTPUT:-/dev/stdout}"

refs="$(git ls-remote --tags --heads "$UPSTREAM")"
lkg_commit="$(awk '$2 == "refs/tags/lkg^{}" {print $1}' <<<"$refs")"
[ -n "$lkg_commit" ] || lkg_commit="$(awk '$2 == "refs/tags/lkg" {print $1}' <<<"$refs")"
[ -n "$lkg_commit" ] || { echo "upstream has no lkg tag" >&2; exit 1; }
# The stable release tag on the lkg commit (annotated tags peel with ^{}).
stable_ref="$(awk -v c="$lkg_commit" '$1 == c {print $2}' <<<"$refs" \
  | sed -E 's#^refs/tags/##; s#\^\{\}$##' \
  | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1)"
[ -n "$stable_ref" ] || { echo "no vX.Y.Z tag on lkg commit ${lkg_commit}" >&2; exit 1; }
edge_commit="$(awk -v b="refs/heads/${EDGE_BRANCH}" '$2 == b {print $1}' <<<"$refs")"
[ -n "$edge_commit" ] || { echo "upstream has no branch ${EDGE_BRANCH}" >&2; exit 1; }

# Upstream commit recorded in a published tag's labels (empty when absent).
published_commit() {
  docker buildx imagetools inspect "${IMAGE}:$1" --format '{{json .Image}}' 2>/dev/null \
    | jq -r 'if has("config") then . else (.["linux/amd64"] // to_entries[0].value) end
             | .config.Labels["io.github.shmayro.nemoclaw.commit"] // empty' 2>/dev/null || true
}

push=false
if [ "${EVENT_NAME:-}" != "pull_request" ] && [ "${REF_NAME:-}" = "${DEFAULT_BRANCH:-main}" ]; then
  push=true
fi
no_cache=false
build_stable=false
build_edge=false
case "${EVENT_NAME:-}" in
  pull_request)
    build_stable=true ;;
  push | workflow_dispatch)
    build_stable=true; build_edge=true ;;
  schedule)
    if [ "${SCHEDULE:-}" = "$WEEKLY_CRON" ]; then
      build_stable=true; build_edge=true; no_cache=true
    else
      [ "$(published_commit latest)" = "$lkg_commit" ] || build_stable=true
      [ "$(published_commit edge)" = "$edge_commit" ] || build_edge=true
    fi ;;
  *)
    build_stable=true ;;
esac

entries=()
add() { # channel ref version commit
  local arch runner
  for arch in amd64 arm64; do
    # Pull requests: amd64 only, enough to gate a change.
    [ "${EVENT_NAME:-}" = "pull_request" ] && [ "$arch" = "arm64" ] && continue
    runner=ubuntu-24.04; [ "$arch" = "arm64" ] && runner=ubuntu-24.04-arm
    entries+=("$(jq -cn --arg c "$1" --arg a "$arch" --arg r "$runner" --arg ref "$2" --arg v "$3" --arg sha "$4" \
      '{channel:$c, arch:$a, runner:$r, ref:$ref, version:$v, commit:$sha}')")
  done
}
$build_stable && add stable "$stable_ref" "$stable_ref" "$lkg_commit"
$build_edge && add edge "$edge_commit" "" "$edge_commit"
matrix="$(printf '%s\n' "${entries[@]}" | jq -cs 'map(select(. != null))')"
[ "${#entries[@]}" -gt 0 ] || matrix='[]'

{
  echo "stable_ref=${stable_ref}"
  echo "stable_version=${stable_ref#v}"
  echo "stable_commit=${lkg_commit}"
  echo "edge_ref=${edge_commit}"
  echo "matrix=${matrix}"
  echo "push=${push}"
  echo "no_cache=${no_cache}"
} >>"$out"
echo "stable ${stable_ref} (${lkg_commit}) build=${build_stable}; edge ${edge_commit} build=${build_edge}; push=${push}; no_cache=${no_cache}" >&2
