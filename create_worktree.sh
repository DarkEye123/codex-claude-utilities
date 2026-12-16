#!/usr/bin/env bash
# shellcheck shell=bash

# create_worktree.sh – create a git worktree plus copy all top-level .env* files and ./custom dir.
# Optional: -c copies node_modules. Supports --base for new branches and --no-fetch.
# Indexes the worktree with the codebase-memory-mcp CLI when it is on the PATH.
# For full usage details and examples run: ./create_worktree.sh --help

set -euo pipefail
IFS=$'\n\t'

SCRIPT_VERSION="v2.0.1 (2025-09-12)"

# Color support (TTY + basic capability detection)
if [ -t 1 ]; then
    if command -v tput >/dev/null 2>&1 && tput setaf 2 >/dev/null 2>&1; then
        C_GREEN="$(tput setaf 2)"; C_YELLOW="$(tput setaf 3)"; C_RED="$(tput setaf 1)"; C_BOLD="$(tput bold)"; C_RESET="$(tput sgr0)"
    else
        C_GREEN=$'\e[32m'; C_YELLOW=$'\e[33m'; C_RED=$'\e[31m'; C_BOLD=$'\e[1m'; C_RESET=$'\e[0m'
    fi
else
    C_GREEN=""; C_YELLOW=""; C_RED=""; C_BOLD=""; C_RESET=""
fi

cleanup_on_error() {
    local status=$?
    if [[ $status -ne 0 ]]; then
        echo "${C_RED}ERROR:${C_RESET} Script failed (exit $status). Partial worktree at '$WORKTREE_PATH' may need manual cleanup." >&2
    fi
}
trap cleanup_on_error EXIT

# Ensure we're inside a git repository
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "${C_RED}Error:${C_RESET} Not inside a git repository." >&2
    exit 1
fi

SCRIPT_NAME="$(basename "$0")"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

show_help() {
    cat <<EOF
${SCRIPT_NAME} (${SCRIPT_VERSION})

Usage: $SCRIPT_NAME <worktree_name> [branch_name] [options]

Creates a git worktree and copies all top-level .env* files. Optional node_modules copy (-c).

Positional:
    worktree_name          Name for the new worktree (required)
    branch_name            Existing or new branch (defaults to worktree_name), not its base

Options:
    -c                     Copy node_modules directory recursively
    --base <branch>        Base branch for newly created branch (if target doesn't exist)
    --no-fetch             Skip 'git fetch' (default is to fetch)
    --help                 Show this help and exit

Behavior:
    - A new branch starts from the current HEAD, or from --base when given
    - Fails if worktree path exists or branch already attached elsewhere
    - Copies every file matching ./.env* (no filtering) as requested
    - Pushes a new branch to origin right away (no pre-push hook), so its upstream is origin/<branch>
    - Asks before it reuses an existing origin/<branch> when --base is given
    - Indexes the worktree with codebase-memory-mcp when it is installed

Examples:
    $SCRIPT_NAME feature-x
    $SCRIPT_NAME feature-x fix/feature-x
    $SCRIPT_NAME feature-x -c --base origin/main
EOF
}

COPY_NODE_MODULES=false
WORKTREE_NAME=""
BRANCH_NAME=""
BASE_BRANCH="" # Only used when creating a new branch and provided via --base
DO_FETCH=true

while [[ $# -gt 0 ]]; do
    case "$1" in
        --help)
            show_help; exit 0 ;;
        -c)
            COPY_NODE_MODULES=true; shift ;;
        --base)
            if [[ $# -lt 2 ]]; then echo "${C_RED}Error:${C_RESET} --base requires an argument" >&2; exit 1; fi
            BASE_BRANCH="$2"; shift 2 ;;
        --no-fetch)
            DO_FETCH=false; shift ;;
        --*)
            echo "${C_RED}Error:${C_RESET} Unknown option: $1" >&2; exit 1 ;;
        -*)
            echo "${C_RED}Error:${C_RESET} Unknown flag: $1" >&2; exit 1 ;;
        *)
            if [[ -z $WORKTREE_NAME ]]; then
                WORKTREE_NAME="$1"
            elif [[ -z $BRANCH_NAME ]]; then
                BRANCH_NAME="$1"
            else
                echo "${C_YELLOW}Warning:${C_RESET} Ignoring extra positional argument: $1" >&2
            fi
            shift ;;
    esac
done

if [ -z "$WORKTREE_NAME" ]; then
    echo "${C_RED}Error:${C_RESET} Worktree name is required" >&2
    echo
    show_help
    exit 1
fi

if [ -z "$BRANCH_NAME" ]; then
    BRANCH_NAME="$WORKTREE_NAME"
fi

WORKTREE_PATH="./worktrees/$WORKTREE_NAME"

# Validation for worktree name (no leading slash, no .. segments, approved chars)
if [[ "$WORKTREE_NAME" == /* ]]; then
    echo "${C_RED}Error:${C_RESET} Worktree name must be relative (no leading /)." >&2
    exit 1
fi
if [[ "$WORKTREE_NAME" == *..* ]]; then
    echo "${C_RED}Error:${C_RESET} Worktree name must not contain '..'." >&2
    exit 1
fi
if [[ "$WORKTREE_NAME" =~ [^a-zA-Z0-9._/-] ]]; then
    echo "${C_RED}Error:${C_RESET} Invalid characters in worktree name. Allowed: letters, numbers, ., -, _, /." >&2
    exit 1
fi

if [ -e "$WORKTREE_PATH" ]; then
    echo "${C_RED}Error:${C_RESET} Path '$WORKTREE_PATH' already exists. Remove it first or choose a different name." >&2
    exit 1
fi

# Fetch updates unless disabled
if $DO_FETCH; then
    echo "Fetching remote refs..."
    git fetch --prune --quiet || echo "${C_YELLOW}Warning:${C_RESET} git fetch failed (network issue or auth?). Continuing with local refs only; remote branch detection may be stale. Use --no-fetch to suppress this step."
fi

# A new branch was asked for (--base), but origin/<branch> already exists: ask before reusing it
while [[ -n "$BASE_BRANCH" ]] && ! git show-ref --verify --quiet "refs/heads/$BRANCH_NAME" \
    && git show-ref --verify --quiet "refs/remotes/origin/$BRANCH_NAME"; do
    echo "${C_YELLOW}Warning:${C_RESET} origin/$BRANCH_NAME already exists. Reusing it ignores --base '$BASE_BRANCH'." >&2
    if [[ ! -t 0 ]]; then
        echo "No terminal: reusing origin/$BRANCH_NAME." >&2
        break
    fi
    read -r -t 60 -p "[u]se origin/$BRANCH_NAME, [r]ename the new branch, [a]bort? (60s, then use) " CHOICE || CHOICE=u
    case "$CHOICE" in
        u|U) break ;;
        r|R) read -r -p "New branch name: " BRANCH_NAME ;;
        *) echo "Aborted." >&2; exit 1 ;;
    esac
done

# Abort if branch already checked out in another worktree
if git worktree list --porcelain | grep -q "^branch refs/heads/$BRANCH_NAME$"; then
    echo "${C_RED}Error:${C_RESET} Branch '$BRANCH_NAME' already has an attached worktree." >&2
    git worktree list
    exit 1
fi

echo "${C_BOLD}Creating worktree${C_RESET} '$WORKTREE_NAME' at '$WORKTREE_PATH'..."

if [[ ! -d "./worktrees" ]]; then
    mkdir -p ./worktrees
    echo "INFO: Created worktrees directory"
fi

BRANCH_STATUS="" # existing-local | from-remote | new
BASE_USED=""
if git show-ref --verify --quiet "refs/heads/$BRANCH_NAME"; then
    echo "Using existing local branch: $BRANCH_NAME"
    BRANCH_STATUS="existing-local"
    git worktree add "$WORKTREE_PATH" "$BRANCH_NAME"
elif git show-ref --verify --quiet "refs/remotes/origin/$BRANCH_NAME"; then
    echo "Creating local branch from remote: origin/$BRANCH_NAME"
    BRANCH_STATUS="from-remote"
    BASE_USED="origin/$BRANCH_NAME"
    git worktree add -b "$BRANCH_NAME" "$WORKTREE_PATH" "origin/$BRANCH_NAME"
else
    # New branch scenario
    if [ -n "$BASE_BRANCH" ]; then
        echo "Creating new branch '$BRANCH_NAME' from base '$BASE_BRANCH'"
        BRANCH_STATUS="new"
        BASE_USED="$BASE_BRANCH"
        git worktree add --no-track -b "$BRANCH_NAME" "$WORKTREE_PATH" "$BASE_BRANCH"
    else
        echo "Creating new branch: $BRANCH_NAME"
        BRANCH_STATUS="new"
        git worktree add --no-track -b "$BRANCH_NAME" "$WORKTREE_PATH"
    fi
    # Push now so origin/<branch> exists and is the upstream (not the base).
    # --no-verify: skip the pre-push hook during creation; later pushes run it.
    if ! git -C "$WORKTREE_PATH" push --no-verify -u origin "$BRANCH_NAME"; then
        echo "${C_YELLOW}Warning:${C_RESET} Push failed. The branch has no upstream. Run 'git push -u origin $BRANCH_NAME' later." >&2
    fi
fi

echo "Copying .env files..."
ENV_COUNT=0
while IFS= read -r env_file; do
    [[ -n "$env_file" ]] || continue # empty heredoc line when no .env* files exist
    cp "$env_file" "$WORKTREE_PATH/"
    echo "Copied $env_file"
    ENV_COUNT=$((ENV_COUNT+1))
done <<EOF
$(find . -maxdepth 1 -name ".env*" -type f | sort)
EOF
echo "Copied $ENV_COUNT .env file(s)."

CUSTOM_COPIED=false
if [[ -d "./custom" ]]; then
    echo "Copying ./custom directory..."
    cp -R "./custom" "$WORKTREE_PATH/"
    echo "Copied ./custom to $WORKTREE_PATH/"
    CUSTOM_COPIED=true
else
    echo "INFO: No ./custom directory found - skipping."
fi

echo -e "\nINFO: Running create_agents.sh for created worktree..."
"$SCRIPT_DIR/create_agents.sh" "$(pwd)/$WORKTREE_PATH"
AGENTS_MD_PATH="$(pwd)/$WORKTREE_PATH/AGENTS.md"
if [[ ! -f "$AGENTS_MD_PATH" ]]; then
    echo "${C_RED}ERROR:${C_RESET} AGENTS.md not found at $AGENTS_MD_PATH" >&2
fi
echo -e "INFO: create_agents.sh completed.\n"

NODE_MODULES_COPIED=false
if [[ "$COPY_NODE_MODULES" == "true" ]]; then
    if [[ -d "./node_modules" ]]; then
        echo "Copying node_modules (this may take a moment)..."
        cp -R "./node_modules" "$WORKTREE_PATH/"
        echo "Copied node_modules to $WORKTREE_PATH/"
        echo "INFO: This worktree now has an isolated dependency tree (changes here won't affect root)."
        NODE_MODULES_COPIED=true
    else
        echo "${C_YELLOW}WARNING:${C_RESET} node_modules directory not found - cannot copy with -c flag"
        echo "INFO: Run 'npm install' at repository root or inside the worktree to generate dependencies, then retry if needed."
    fi
else
    echo "INFO: Skipping node_modules copy (use -c to create an isolated copy)"
    echo "INFO: Node will fall back to the repository root 'node_modules' via upward module resolution."
    echo "INFO: Only run 'npm install' inside this worktree if you change dependencies and want a separate install."
fi

# Index the worktree for codebase-memory-mcp, so that agents have a graph before they start.
# The CLI runs without an agent. A failed index does not fail the worktree.
GRAPH_PROJECT="skipped (codebase-memory-mcp not installed)"
if command -v codebase-memory-mcp >/dev/null 2>&1; then
    echo "Indexing the worktree with codebase-memory-mcp..."
    WORKTREE_ABS_PATH="$(cd "$WORKTREE_PATH" && pwd)"
    # The CLI prints its progress to stderr and the JSON result to stdout.
    # --index-worktree true indexes the worktree also when the server setting ignore_worktrees is on.
    if INDEX_OUTPUT="$(codebase-memory-mcp cli --progress index_repository \
        --repo-path "$WORKTREE_ABS_PATH" --index-worktree true)"; then
        GRAPH_PROJECT="$(sed -n 's/^{"project":"\([^"]*\)".*/\1/p' <<<"$INDEX_OUTPUT" | head -n 1)"
        GRAPH_PROJECT="${GRAPH_PROJECT:-indexed (project name not found in the output)}"
    else
        echo "${C_YELLOW}Warning:${C_RESET} Index failed. Run 'codebase-memory-mcp cli index_repository --repo-path $(printf '%q' "$WORKTREE_ABS_PATH") --index-worktree true' later." >&2
        echo "$INDEX_OUTPUT" >&2
        GRAPH_PROJECT="failed"
    fi
fi

echo
echo "${C_GREEN}Worktree created successfully${C_RESET}" \
    "(branch: $BRANCH_NAME | status: $BRANCH_STATUS | base: ${BASE_USED:-n/a})"
echo "Location: $WORKTREE_PATH"
echo "Env files copied: $ENV_COUNT"
echo "custom dir copied: $CUSTOM_COPIED"
echo "node_modules copied: $NODE_MODULES_COPIED"
echo "Graph project: $GRAPH_PROJECT"
echo
echo "Next: cd $WORKTREE_PATH"
echo "VSCode: code $WORKTREE_PATH"
echo "Remove later: git worktree remove $WORKTREE_PATH"
