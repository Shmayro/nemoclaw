#!/bin/bash
# Keeps the store templates on the released NemoClaw version.
#
#   stores.sh bump <X.Y.Z> [YYYY-MM-DD]
#       Sets the image tag and app version in templates/casaos and
#       templates/umbrel (plus CasaOS update_at and release notes), then checks
#       the result with yq. Prints "changed" or "unchanged".
#
#   stores.sh sync <checkout of Shmayro/umbrel-apps>
#       Copies every entry of templates/umbrel into that checkout (folders are
#       mirrored, files the store keeps on its own, README and LICENSE, stay).
#       Prints "changed" or "unchanged".
#
# The Unraid XML carries no version (Community Apps reads it from the repo and
# the image tag is `latest`), Coolify and TrueNAS use `latest`: none are bumped.
set -euo pipefail
shopt -s inherit_errexit 2>/dev/null || true

root="$(cd "$(dirname "$0")/../.." && pwd)"
casaos="$root/templates/casaos/docker-compose.yml"
umbrel_dir="$root/templates/umbrel"
umbrel_compose="$umbrel_dir/shmayro-nemoclaw/docker-compose.yml"
umbrel_app="$umbrel_dir/shmayro-nemoclaw/umbrel-app.yml"

die() { echo "stores.sh: $*" >&2; exit 1; }

# Fails unless yq reads <expected> at <path> in <file>.
expect() { # file path expected
  local got
  got="$(yq -r "$2" "$1")"
  [ "$got" = "$3" ] || die "$1: $2 is '$got', expected '$3'"
}

bump() {
  local version="${1:-}" today="${2:-$(date -u +%F)}"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version must be X.Y.Z, got '$version'"
  [[ "$today" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "date must be YYYY-MM-DD, got '$today'"

  local before after
  before="$(cat "$casaos" "$umbrel_compose" "$umbrel_app")"

  # Already on this version: leave update_at alone so a rebuild of the same
  # release does not touch the files.
  if [ "$(yq -r '.["x-casaos"].version' "$casaos")" != "$version" ]; then
    sed -i.bak -E "s#^(  update_at: ).*#\1\"${today}\"#" "$casaos"
  fi
  sed -i.bak -E \
    -e "s#^(    image: shmayro/nemoclaw:).*#\1${version}#" \
    -e "s#^(  version: ).*#\1\"${version}\"#" \
    -e "/^  release_notes:/{n;s#^(    en_US: ).*#\1NemoClaw v${version}.#;}" \
    "$casaos"
  sed -i.bak -E "s#^(    image: shmayro/nemoclaw:).*#\1${version}#" "$umbrel_compose"
  sed -i.bak -E \
    -e "s#^(version: ).*#\1\"${version}\"#" \
    -e "/^releaseNotes:/{n;s#^(  NemoClaw )v[0-9.]+(,)#\1v${version}\2#;}" \
    "$umbrel_app"
  rm -f "$casaos.bak" "$umbrel_compose.bak" "$umbrel_app.bak"

  expect "$casaos" '.services.nemoclaw.image' "shmayro/nemoclaw:${version}"
  expect "$casaos" '.["x-casaos"].version' "$version"
  expect "$casaos" '.["x-casaos"].release_notes.en_US' "NemoClaw v${version}."
  yq -r '.["x-casaos"].update_at' "$casaos" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' \
    || die "$casaos: update_at is not a date"
  expect "$umbrel_compose" '.services.web.image' "shmayro/nemoclaw:${version}"
  expect "$umbrel_app" '.version' "$version"
  yq -r '.releaseNotes' "$umbrel_app" | grep -q "^NemoClaw v${version}," \
    || die "$umbrel_app: releaseNotes does not name v${version}"

  after="$(cat "$casaos" "$umbrel_compose" "$umbrel_app")"
  if [ "$before" = "$after" ]; then echo unchanged; else echo changed; fi
}

sync() {
  local dest="${1:-}"
  [ -d "$dest/.git" ] || die "sync needs a git checkout of the Umbrel store, got '$dest'"
  local entry name
  for entry in "$umbrel_dir"/*; do
    name="$(basename "$entry")"
    if [ -d "$entry" ]; then
      # --checksum: a bump keeps the file size and a fresh clone can share the
      # mtime second, which rsync's quick check would take as unchanged.
      rsync -a --checksum --delete "$entry/" "$dest/$name/"
    else
      cp "$entry" "$dest/$name"
    fi
  done
  if [ -z "$(git -C "$dest" status --porcelain)" ]; then echo unchanged; else echo changed; fi
}

bot=(-c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com')

# Pushes HEAD of <dir> to main of its origin, or only checks it can with
# DRY_RUN=1. A real push rebases once if main moved meanwhile.
push_main() { # dir
  if [ "${DRY_RUN:-0}" = 1 ]; then
    git -C "$1" push --dry-run origin HEAD:refs/heads/main
    return
  fi
  # Checkouts in CI are shallow: fetch main so a rebase finds the base.
  git -C "$1" fetch -q origin main
  if ! git -C "$1" push origin HEAD:refs/heads/main; then
    git -C "$1" "${bot[@]}" pull --rebase origin main
    git -C "$1" push origin HEAD:refs/heads/main
  fi
}

# CI only (it commits in this checkout): bump, commit to main, then sync the
# Umbrel store. Env: UMBREL_APPS_DEPLOY_KEY (private SSH key of a deploy key
# with write access on Shmayro/umbrel-apps),
# UMBREL_APPS_REPO (default Shmayro/umbrel-apps), DRY_RUN=1 to push nothing.
release() {
  local version="${1:-}" repo="${UMBREL_APPS_REPO:-Shmayro/umbrel-apps}"
  [ "${GITHUB_ACTIONS:-}" = true ] || die "release commits in this checkout: CI only"
  local changed synced
  if [ "${DRY_RUN:-0}" = 1 ]; then
    echo "Dry run: nothing is pushed"
  else
    # A rerun keeps its old GITHUB_SHA: bump what main holds now.
    git -C "$root" fetch -q origin main
    git -C "$root" checkout -q --detach FETCH_HEAD
  fi

  local current
  current="$(yq -r '.["x-casaos"].version' "$casaos")"
  if [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && [ "$current" != "$version" ] \
    && [ "$(printf '%s\n' "$current" "$version" | sort -V | tail -1)" = "$current" ]; then
    echo "::notice::Templates already on newer ${current}: ${version} is not published to the stores"
    return 0
  fi

  changed="$(bump "$version")"
  if [ "$changed" = changed ]; then
    git -C "$root" diff
    git -C "$root" add templates
    git -C "$root" "${bot[@]}" commit -qm "chore(templates): store apps on NemoClaw v${version}"
    if [ "${DRY_RUN:-0}" = 1 ]; then
      # A pull request's token cannot push; the publish job's can (it pushes the badges too).
      echo "Would push this commit to main"
    else
      push_main "$root"
    fi
  else
    echo "Templates already on ${version}"
  fi

  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  if [ -n "${UMBREL_APPS_DEPLOY_KEY:-}" ]; then
    # Deploy key of the store repo (write access to it only), and GitHub's
    # published host key (api.github.com/meta), so no host is trusted on first use.
    (umask 077; printf '%s\n' "$UMBREL_APPS_DEPLOY_KEY" >"$work/key")
    echo "github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl" >"$work/known_hosts"
    export GIT_SSH_COMMAND="ssh -i $work/key -o IdentitiesOnly=yes -o UserKnownHostsFile=$work/known_hosts -o StrictHostKeyChecking=yes"
    git clone -q "git@github.com:${repo}.git" "$work/store"
  elif [ "${DRY_RUN:-0}" = 1 ]; then
    echo "::warning::UMBREL_APPS_DEPLOY_KEY is not set: the push to ${repo} is not checked"
    git clone -q "https://github.com/${repo}.git" "$work/store"
  else
    die "UMBREL_APPS_DEPLOY_KEY is not set: cannot update ${repo}"
  fi
  synced="$(sync "$work/store")"
  if [ "$synced" = changed ]; then
    git -C "$work/store" add -A
    git -C "$work/store" diff --cached
    git -C "$work/store" "${bot[@]}" commit -qm "NemoClaw v${version} (from Shmayro/nemoclaw@$(git -C "$root" rev-parse --short HEAD))"
  else
    echo "${repo} already in sync"
  fi
  # Also on a no-op, so a dry run always checks the key can push.
  if [ -n "${UMBREL_APPS_DEPLOY_KEY:-}" ] || [ "${DRY_RUN:-0}" != 1 ]; then
    push_main "$work/store"
  fi
}

case "${1:-}" in
  bump) shift; bump "$@" ;;
  sync) shift; sync "$@" ;;
  release) shift; release "$@" ;;
  *) die "usage: stores.sh bump <X.Y.Z> [YYYY-MM-DD] | sync <umbrel-apps checkout> | release <X.Y.Z>" ;;
esac
