#!/usr/bin/env bash
# Usage: bash tests/create_worktree.sh
# Tests the codebase-memory-mcp index step. A stub replaces the real CLI.
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd -P)/create_worktree.sh"
TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

# Isolate from the user's git config.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@test GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@test

failures=0
fail() {
  echo "FAIL: $*"
  failures=$((failures + 1))
}

# Build a PATH without a real codebase-memory-mcp. A PATH directory with the real CLI
# can also have git or sed, so link its other files into a copy of the directory.
CLEAN_PATH=""
shadow_count=0
IFS=: read -ra path_dirs <<<"$PATH"
for dir in "${path_dirs[@]}"; do
  if [[ -x "$dir/codebase-memory-mcp" ]]; then
    shadow_count=$((shadow_count + 1))
    shadow="$TMP/shadow-$shadow_count"
    mkdir "$shadow"
    for file in "$dir"/*; do
      [[ "$(basename "$file")" == codebase-memory-mcp ]] || ln -s "$file" "$shadow/"
    done
    dir="$shadow"
  fi
  CLEAN_PATH="${CLEAN_PATH:+$CLEAN_PATH:}$dir"
done

# The stub writes its arguments to a file. STUB_EXIT sets its exit code, and STUB_OUTPUT
# replaces its output on success.
mkdir "$TMP/stub"
cat >"$TMP/stub/codebase-memory-mcp" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$STUB_ARGS"
if [[ "${STUB_EXIT:-0}" != 0 ]]; then
  echo '{"project":"x","status":"error","reason":"target_unavailable"}'
  exit "$STUB_EXIT"
fi
if [[ -n "${STUB_OUTPUT:-}" ]]; then
  echo "$STUB_OUTPUT"
  exit 0
fi
echo '{"project":"stub-project","status":"indexed"}'
EOF
chmod +x "$TMP/stub/codebase-memory-mcp"
export STUB_ARGS="$TMP/args"

git init -q --bare "$TMP/origin.git"
git init -q "$TMP/repo"
cd "$TMP/repo"
git remote add origin "$TMP/origin.git"
echo worktrees/ >.gitignore
git add -A
git commit -q -m init

# 1. The CLI is installed and the index succeeds.
out="$(PATH="$TMP/stub:$CLEAN_PATH" bash "$SCRIPT" ok --no-fetch 2>&1)" || fail "failed with an installed CLI: $out"
[[ -d worktrees/ok ]] || fail "did not create the worktree"
expected_args="cli
--progress
index_repository
--repo-path
$TMP/repo/worktrees/ok
--index-worktree
true"
[[ "$(cat "$STUB_ARGS")" == "$expected_args" ]] || fail "wrong CLI arguments: $(cat "$STUB_ARGS")"
grep -q "^Graph project: stub-project$" <<<"$out" || fail "did not show the graph project"

# 2. The index fails: the worktree stays and the script succeeds.
rm -f "$STUB_ARGS"
out="$(STUB_EXIT=1 PATH="$TMP/stub:$CLEAN_PATH" bash "$SCRIPT" broken --no-fetch 2>&1)" || fail "a failed index failed the script: $out"
[[ -d worktrees/broken ]] || fail "removed the worktree after a failed index"
grep -qF "Index failed. Run 'codebase-memory-mcp cli index_repository --repo-path $TMP/repo/worktrees/broken --index-worktree true' later." <<<"$out" \
  || fail "did not warn with the command to index later"
grep -q "^Graph project: failed$" <<<"$out" || fail "did not show the failed index in the summary"

# 3. The index succeeds, but the output has no project name.
out="$(STUB_OUTPUT='{}' PATH="$TMP/stub:$CLEAN_PATH" bash "$SCRIPT" unnamed --no-fetch 2>&1)" || fail "failed without a project name: $out"
grep -q "^Graph project: indexed (project name not found in the output)$" <<<"$out" || fail "did not show the index without a project name"

# 4. The CLI is not installed.
rm -f "$STUB_ARGS"
out="$(PATH="$CLEAN_PATH" bash "$SCRIPT" plain --no-fetch 2>&1)" || fail "failed without the CLI: $out"
[[ -d worktrees/plain ]] || fail "did not create the worktree without the CLI"
[[ ! -e "$STUB_ARGS" ]] || fail "ran the CLI when it is not on PATH"
grep -q "^Graph project: skipped" <<<"$out" || fail "did not show the skipped index"

if ((failures)); then
  exit 1
fi
echo "PASS"
