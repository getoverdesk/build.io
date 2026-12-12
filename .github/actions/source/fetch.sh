#!/usr/bin/env bash
# Fetches the source repository at refs/tags/$TAG into $GITHUB_WORKSPACE/src.
#
# Only the tag (and master, with CHECK_MASTER=true) is fetched: no other branch
# or tag name of the source repository ever reaches this public log. Git's
# output goes to a file under $RUNNER_TEMP that is never printed or uploaded.
# The key lives in a private folder for the fetch only and is deleted after it,
# whatever happens; it is never written to the git config.
#
# Refuses a tag that is not vX.Y.Z or not annotated, a tag that does not point
# at EXPECTED_COMMIT (when given: it moved during the run), and, with
# CHECK_MASTER=true, a tag whose commit is not on master.
set -euo pipefail

SOURCE_REPO="getoverdesk/overdesk-app"

if ! [[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::The tag must be vX.Y.Z"
  exit 1
fi
if [ -z "$DEPLOY_KEY" ]; then
  echo "::error::The source deploy key is not set (secret OVERDESK_APP_DEPLOY_KEY of the release environment)"
  exit 1
fi

# Unix paths for ssh, also under Git Bash on Windows.
tmp="$RUNNER_TEMP"
ws="$GITHUB_WORKSPACE"
if command -v cygpath >/dev/null 2>&1; then tmp="$(cygpath -u "$tmp")"; ws="$(cygpath -u "$ws")"; fi
ssh_dir="$tmp/source-ssh"
log="$tmp/source-fetch.log"
rm -rf "$ssh_dir"
# Windows (Git Bash on NTFS) cannot set Unix modes; the runner is single-use there.
if [ "${RUNNER_OS:-}" = Windows ]; then mkdir "$ssh_dir"; else mkdir -m 700 "$ssh_dir"; fi
trap 'rm -rf "$ssh_dir"' EXIT
(umask 077 && printf '%s\n' "$DEPLOY_KEY" | tr -d '\r' > "$ssh_dir/key")
# GitHub's published host keys (https://api.github.com/meta, ssh_keys): no trust on first use.
cat > "$ssh_dir/known_hosts" <<'EOF'
github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
github.com ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEmKSENjQEezOmxkZMy7opKgwFB9nkt5YRrYMjNuG5N87uRgg6CLrbo5wAdT/y6v0mKV0U2w0WZ2YB/++Tpockg=
github.com ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCj7ndNxQowgcQnjshcLrqPEiiphnt+VTTvDP6mHBL9j1aNUkY4Ue1gvwnGLVlOhGeYrnZaMgRK6+PKCUXaDbC7qtbW8gIkhL7aGCsOr/C56SJMy/BCZfxd1nWzAOxSDPgVsmerOBYfNqltV9/hWCqBywINIR+5dIg6JTJ72pcEpEjcYgXkE2YEFXV1JHnsKgbLWNlhScqb2UmyRkQyytRLtL+38TGxkxCflmO+5Z8CSSNY7GidjMIZ7Q4zMjA2n1nGrlTDkzwDCsw+wqFPGQA179cnfGWOWRVruj16z6XyvxvjJwbz0wQZ75XK5tKSb7FNyeIEs4TT4jk+S4dhPeAUC5y+bDYirYgM4GC7uEnztnZyaVWQ7B381AK4Qdrwt51ZqExKbQpTUNn+EjqoTwvqNj4kqx5QUCI0ThS/YkOxJCXmPUWZbhjpCg56i+2aB6CmK2JGhn57K5mj0MNdBXA4/WnwH6XoPWJzK5Nyu2zB3nAZp+S5hpQs+p1vN1/wsjk=
EOF
export GIT_SSH_COMMAND="ssh -i '$ssh_dir/key' -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile='$ssh_dir/known_hosts' -o LogLevel=ERROR"
export GIT_TERMINAL_PROMPT=0

dest="$ws/src"
rm -rf "$dest"
git -c init.defaultBranch=main init -q "$dest"
git -C "$dest" remote add origin "git@github.com:$SOURCE_REPO.git"

refs=("+refs/tags/$TAG:refs/tags/$TAG")
if [ "$CHECK_MASTER" = true ]; then refs+=("+refs/heads/master:refs/remotes/origin/master"); fi
if ! git -C "$dest" -c protocol.version=2 fetch --quiet --no-tags --no-recurse-submodules origin "${refs[@]}" > "$log" 2>&1; then
  echo "::error::Could not fetch $TAG from the source repository (no such tag, or the deploy key has no access)"
  exit 1
fi
rm -rf "$ssh_dir"

# release.sh makes annotated tags: their message is the release notes.
if [ "$(git -C "$dest" cat-file -t "refs/tags/$TAG")" != tag ]; then
  echo "::error::$TAG is not an annotated tag"
  exit 1
fi
commit="$(git -C "$dest" rev-parse "refs/tags/$TAG^{commit}")"
if [ -n "$EXPECTED_COMMIT" ] && [ "$commit" != "$EXPECTED_COMMIT" ]; then
  echo "::error::$TAG now points at $commit, not $EXPECTED_COMMIT: it moved during the run"
  exit 1
fi
if [ "$CHECK_MASTER" = true ] && ! git -C "$dest" merge-base --is-ancestor "$commit" refs/remotes/origin/master; then
  echo "::error::$TAG is not on master"
  exit 1
fi
git -C "$dest" -c advice.detachedHead=false checkout -q --detach "$commit" >> "$log" 2>&1
[ "$(git -C "$dest" rev-parse HEAD)" = "$commit" ] || { echo "::error::the checkout is not $commit"; exit 1; }

echo "Source: $TAG at $commit"
echo "commit=$commit" >> "$GITHUB_OUTPUT"
