#!/usr/bin/env bash
# Runs every check for the repository. Run this before every push:
#   ./scripts/check-all.sh
# GitHub Actions is not used for this project.
set -euo pipefail
cd "$(dirname "$0")/.."

step() { printf '\n== %s ==\n' "$1"; }

step "No emojis"
python3 scripts/check-no-emoji.py

step "No AI-assistant mentions or files"
if git ls-files --cached --others --exclude-standard | grep -Ei '(^|/)(CLAUDE\.md|AGENTS\.md|\.claude/)'; then
  echo "Assistant files found."; exit 1
fi
if git grep -nIi -e 'claude' -e 'anthropic' -- ':!scripts/check-all.sh' ':!.gitignore'; then
  echo "AI-assistant mentions found."; exit 1
fi
echo "None found."

step "Database security rules"
(cd supabase/tests && { [ -d node_modules ] || npm install --silent; } && npm test --silent)

step "Encryption core"
(cd crypto && cargo test --quiet 2>&1 | grep -E "^test result" && cargo clippy --quiet --all-targets -- -D warnings && cargo fmt --check)
echo "Encryption core OK."

step "Email templates"
node --experimental-strip-types --no-warnings supabase/tests/email-templates.test.ts

step "Web"
(cd web && { [ -d node_modules ] || npm ci --silent; } \
  && npm test --silent \
  && npm run lint --silent \
  && npm run typecheck --silent \
  && NEXT_PUBLIC_SUPABASE_URL=https://example.supabase.co NEXT_PUBLIC_SUPABASE_ANON_KEY=placeholder npm run build --silent >/dev/null)
echo "Web OK."

if [ -x android/gradlew ]; then
  step "Android"
  diff <(tail -n +3 android/app/src/main/res/values-yi/strings.xml) <(tail -n +3 android/app/src/main/res/values-ji/strings.xml) \
    || { echo "values-yi and values-ji Yiddish strings differ."; exit 1; }
  (cd android && ./gradlew --quiet testDebugUnitTest assembleDebug)
  echo "Android OK."
fi

step "iOS"
echo "Not checked here: build and test in Xcode on a Mac (Product > Test)."

printf '\nAll checks passed.\n'
