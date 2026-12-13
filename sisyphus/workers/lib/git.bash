#!/bin/bash
# Shared Git upstream publishing helper.

git_push_upstream() {
  local repo_path="$1"
  shift
  local push_url="${SISYPHUS_push_url:-}"
  if [ -z "$push_url" ]; then
    return 0
  fi

  cd "$repo_path" || return 1
  if git remote get-url upstream >/dev/null 2>&1; then
    git remote set-url upstream "$push_url"
  else
    git remote add upstream "$push_url"
  fi

  # 10-minute bounded push (matches historical git.sh / git-worktree.sh policy).
  timeout 600 git push "$@" upstream \
    || { echo "[git] WARNING: push to upstream failed (will retry on next sync)" >&2; return 1; }
}
