#!/usr/bin/env bash
# deploy_gh_pages.sh -- publish a directory as the content of a branch (default gh-pages).
#
#   tools/deploy_gh_pages.sh SITE_DIR REMOTE_URL [BRANCH]
#
# If BRANCH exists on the remote, the directory replaces its content in one new commit on top
# of it (no force push). If it does not exist, it is created as an orphan branch. Nothing is
# pushed when the content is unchanged.
#
# Environment:
#   GH_TOKEN          token for HTTPS authentication (sent as an HTTP header, not in the URL)
#   DEPLOY_MESSAGE    commit message (default: "Deploy site")
#   GIT_AUTHOR_NAME, GIT_AUTHOR_EMAIL   commit identity (default: github-actions[bot])
set -euo pipefail

[ $# -ge 2 ] || { echo "usage: $0 SITE_DIR REMOTE_URL [BRANCH]" >&2; exit 2; }
site="$(cd "$1" && pwd)"
remote="$2"
branch="${3:-gh-pages}"
message="${DEPLOY_MESSAGE:-Deploy site}"

git_auth() {
  if [ -n "${GH_TOKEN:-}" ]; then
    local basic
    basic="$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')"
    git -c "http.extraheader=AUTHORIZATION: basic $basic" "$@"
  else
    git "$@"
  fi
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
git init -q "$work"
cd "$work"
git config user.name "${GIT_AUTHOR_NAME:-github-actions[bot]}"
git config user.email "${GIT_AUTHOR_EMAIL:-41898282+github-actions[bot]@users.noreply.github.com}"
git remote add origin "$remote"

set +e
git_auth ls-remote --exit-code --heads origin "$branch" > /dev/null
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  git_auth fetch -q --depth 1 origin "$branch"
  git checkout -q -b "$branch" FETCH_HEAD
  echo "Updating branch $branch"
elif [ "$rc" -eq 2 ]; then
  git symbolic-ref HEAD "refs/heads/$branch"
  echo "Branch $branch does not exist; creating it"
else
  echo "Cannot query $remote (git ls-remote exit code $rc)" >&2
  exit 1
fi

# replace the content with the site
find . -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
cp -a "$site"/. .
git add -A
if git rev-parse -q --verify HEAD > /dev/null && git diff --cached --quiet; then
  echo "Content unchanged; nothing to push"
  exit 0
fi
git commit -q -m "$message"
git_auth push -q origin "HEAD:refs/heads/$branch"
echo "Pushed $(git rev-parse --short HEAD) to $branch"
