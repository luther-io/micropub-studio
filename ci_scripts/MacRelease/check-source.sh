#!/bin/bash
set -euo pipefail

if [[ $GITHUB_REPOSITORY != luther-io/micropub-studio || $GITHUB_REF != refs/heads/main ||
      ! $GITHUB_SHA =~ ^[0-9a-f]{40}$ ]]; then
    echo "Mac release: expected the Studio main branch." >&2
    exit 1
fi
head=$(git rev-parse HEAD)
changes=$(git status --porcelain)
remote=$(gh api "repos/$GITHUB_REPOSITORY/commits/main" --jq .sha)
if [[ -n $changes || $head != "$GITHUB_SHA" || $remote != "$head" ]]; then
    echo "Mac release: expected a clean checkout of current main. Start a new run for the latest build." >&2
    exit 1
fi
