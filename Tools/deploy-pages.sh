#!/bin/bash
# The pages branch still uses GitHub's branch-based Pages build.
set -euo pipefail
repo=aolast/CropTack
[[ $GITHUB_REPOSITORY_ID == 1495987929 && $GITHUB_EVENT_NAME == push ]]
[[ $(gh api "repos/$repo/releases/latest" --jq .tag_name) == "$GITHUB_REF_NAME" ]]
git clone --single-branch -b codex/pages "https://github.com/$repo.git" .build/site
cd .build/site
if [[ -s ../pages/site.patch ]]; then
    if [[ $(git rev-parse HEAD) == "$(cat ../pages/base)" ]]; then
        git apply --index ../pages/site.patch
        git -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
            commit -m "Update CropTack downloads and demos for $GITHUB_REF_NAME"
        git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push origin HEAD:refs/heads/codex/pages
    else
        # A retry after a successful push is fine. Never overwrite a competing change.
        git apply --reverse --check ../pages/site.patch
    fi
fi
# A push made with GITHUB_TOKEN does not itself trigger a Pages build.
gh api -X POST "repos/$repo/pages/builds"
for attempt in {1..60}; do
    current=$(gh api "repos/$repo/pages/builds/latest" --jq '[.commit,.status]|join(" ")')
    if [[ "$current" == "$(git rev-parse HEAD) built" ]]; then exit 0; fi
    if [[ "$current" == "$(git rev-parse HEAD) errored" ]]; then break; fi
    sleep 10
done
echo "Pages did not finish deploying" >&2
exit 1
