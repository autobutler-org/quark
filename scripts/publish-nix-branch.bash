#!/usr/bin/env bash
# Commit a quark-nix.tar.gz flake to the nix-release branch, one commit per
# release. A flake input that follows the branch locks to a commit, so
# `nix flake update` moves it and a new release never breaks an old lock.
set -euo pipefail

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  echo "usage: $0 <version> <quark-nix.tar.gz> [remote]   (remote defaults to origin)" >&2
  exit 2
fi
readonly version="${1#v}" tarball="$2" remote="${3:-origin}" branch=nix-release
git_dir="$(git rev-parse --absolute-git-dir)"
readonly git_dir

stage="$(mktemp -d)"
trap 'rm -rf "${stage}"' EXIT
mkdir "${stage}/tree"
tar -xzf "${tarball}" -C "${stage}/tree" --strip-components=1
test -f "${stage}/tree/flake.nix"

# Exit 2 is "no such branch", which only the first release sees. Anything else is a real failure.
status=0
git ls-remote --exit-code --heads "${remote}" "refs/heads/${branch}" >/dev/null || status=$?
parent=()
case "${status}" in
  0)
    git fetch --quiet --no-tags "${remote}" "refs/heads/${branch}"
    parent=(-p "$(git rev-parse FETCH_HEAD)")
    ;;
  2) ;;
  *)
    echo "Could not read ${branch} from ${remote}" >&2
    exit 1
    ;;
esac

# A throwaway index, so the checkout is left alone.
export GIT_INDEX_FILE="${stage}/index"
git --git-dir="${git_dir}" --work-tree="${stage}/tree" -C "${stage}/tree" add --all --force .
tree="$(git write-tree)"
if [ "${#parent[@]}" -gt 0 ] && [ "$(git rev-parse "${parent[1]}^{tree}")" = "${tree}" ]; then
  echo "${branch} already has Quark ${version}"
  exit 0
fi
commit="$(git commit-tree "${tree}" ${parent[@]+"${parent[@]}"} -m "Quark ${version}")"
git push --quiet "${remote}" "${commit}:refs/heads/${branch}"
echo "Published Quark ${version} to ${branch}"
