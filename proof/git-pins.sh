#!/usr/bin/env bash
# A source checkout of the tested commit serving under systemd, updated to Git pins with the token variable missing.
source "$(dirname "$0")/common.sh"
SRC="$HOME/openclaw-src"; OTHER=v2026.12.20
echo "node $(node --version), git $(git --version | cut -d' ' -f3), $(. /etc/os-release; echo "$PRETTY_NAME")"
user_manager
git clone --quiet --filter=blob:none --single-branch --branch main --no-tags --no-checkout https://github.com/openclaw/openclaw.git "$SRC" || exit 1
cd "$SRC" || exit 1
git fetch --quiet --no-tags "https://github.com/$GITHUB_REPOSITORY.git" "$FIX_SHA" && git checkout --quiet -B main FETCH_HEAD || exit 1
git branch --quiet --set-upstream-to=origin/main main; echo "checkout: $(git rev-parse HEAD), tracks $(git rev-parse --abbrev-ref '@{u}')"
corepack enable pnpm
pnpm install --frozen-lockfile > "$WORK/pnpm.log" 2>&1; echo "pnpm install: exit $?"
pnpm build > "$WORK/build.log" 2>&1; echo "pnpm build: exit $?"
OC=(node "$SRC/openclaw.mjs")
start_service; seed; state
say "a pin on the commit that is already serving, with the variable missing from this shell"
update unset --sha "$FIX_SHA" --yes
say "a pin on another release, with the variable missing from this shell"
update unset --tag "$OTHER" --yes
state; echo "checkout after both: $(git rev-parse HEAD), $(git status --porcelain | wc -l) changed files"
