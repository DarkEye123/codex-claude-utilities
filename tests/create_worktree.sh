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

# Remove each PATH directory that has a real codebase-memory-mcp.
CLEAN_PATH=""
IFS=: read -ra path_dirs <<<"$PATH"
for dir in "${path_dirs[@]}"; do
  [[ -x "$dir/codebase-memory-mcp" ]] && continue
  CLEAN_PATH="${CLEAN_PATH:+$CLEAN_PATH:}$dir"
done

# The stub writes its arguments to a file. STUB_EXIT sets its exit code.
mkdir "$TMP/stub"
cat >"$TMP/stub/codebase-memory-mcp" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$STUB_ARGS"
if [[ "${STUB_EXIT:-0}" != 0 ]]; then
  echo '{"project":"x","status":"error","reason":"target_unavailable"}'
  exit "$STUB_EXIT"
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
grep -qx -- "--repo-path" "$STUB_ARGS" || fail "did not give --repo-path"
grep -qx "$TMP/repo/worktrees/ok" "$STUB_ARGS" || fail "did not give the absolute worktree path: $(cat "$STUB_ARGS")"
grep -q "^Graph project: stub-project$" <<<"$out" || fail "did not show the graph project"

# 2. The index fails: the worktree stays and the script succeeds.
rm -f "$STUB_ARGS"
out="$(STUB_EXIT=1 PATH="$TMP/stub:$CLEAN_PATH" bash "$SCRIPT" broken --no-fetch 2>&1)" || fail "a failed index failed the script: $out"
[[ -d worktrees/broken ]] || fail "removed the worktree after a failed index"
grep -q "Index failed" <<<"$out" || fail "did not warn about the failed index"
grep -q "^Graph project: failed$" <<<"$out" || fail "did not show the failed index in the summary"

# 3. The CLI is not installed.
rm -f "$STUB_ARGS"
out="$(PATH="$CLEAN_PATH" bash "$SCRIPT" plain --no-fetch 2>&1)" || fail "failed without the CLI: $out"
[[ -d worktrees/plain ]] || fail "did not create the worktree without the CLI"
[[ ! -e "$STUB_ARGS" ]] || fail "ran the CLI when it is not on PATH"
grep -q "^Graph project: skipped" <<<"$out" || fail "did not show the skipped index"

if ((failures)); then
  exit 1
fi
echo "PASS"
