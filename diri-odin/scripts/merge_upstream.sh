#!/usr/bin/env bash
# Never pushes and never touches the installed app; docs/fork.md says how the fork is laid out.
set -euo pipefail

cd "$(dirname "$0")/.."
root="$(git rev-parse --show-toplevel)"
work="$(mktemp -d "${TMPDIR:-/tmp}/diri-merge.XXXXXX")"
trap 'rm -rf "${work}"' EXIT

latest_release() { git tag -l 'odin-v*' --sort=-v:refname | head -1; }

# Lines the fork changes in files upstream owns: what a merge can conflict on.
footprint() { # base
    git -C "${root}" diff --diff-filter=M --numstat "$1" HEAD | awk '{a += $1; d += $2; n++} END {printf "%d lines added, %d removed, in %d upstream files\n", a, d, n}'
}

use_odin() { # the compiler release upstream builds with
    local want
    want="$(grep -oE 'dev-[0-9]{4}-[0-9]{2}' "${root}/.github/workflows/odin-release.yml" | head -1)"
    if [[ ! -x "${HOME}/.local/share/odin/${want}/odin" ]]; then
        echo "Upstream builds with Odin ${want}, which is not in ~/.local/share/odin/${want}." >&2
        echo "Get it from https://github.com/odin-lang/Odin/releases/tag/${want}, then run: $0 --check" >&2
        exit 1
    fi
    export PATH="${HOME}/.local/share/odin/${want}:${PATH}"
}

check() {
    use_odin
    local t bad=0 pids=() targets=(darwin_arm64 linux_amd64 windows_amd64)
    echo "==> Type check: ${targets[*]}"
    for t in "${targets[@]}"; do odin check src -no-entry-point -target:"${t}" >"${work}/${t}" 2>&1 & pids+=($!); done
    for i in "${!pids[@]}"; do wait "${pids[$i]}" || { bad=1; echo "--- ${targets[$i]}"; grep -A3 'Error' "${work}/${targets[$i]}" | head -40; }; done
    [[ "${bad}" == 0 ]] || { echo "It does not compile: upstream changed something the fork calls." >&2; exit 1; }
    echo "==> Tests (about two minutes)"
    mkdir -p "${work}/home"
    if ! env -u CLAUDE_CONFIG_DIR HOME="${work}/home" ./build.sh --test >"${work}/tests" 2>&1; then
        grep -aE 'ERROR|FATAL|failed' "${work}/tests" | tail -30 || tail -30 "${work}/tests"
        echo "Tests failed. test_fork_* are the fork's own (src/fork_tests.odin)." >&2
        exit 1
    fi
    tail -1 "${work}/tests"
    echo "==> Good. To use it: ./build.sh --app"
}

case "${1:-}" in
    --check) check; exit ;;
    -h|--help)
        cat <<USAGE
usage: scripts/merge_upstream.sh [REF]        merge REF (default: the latest odin-v* release) on a new branch, then check it
       scripts/merge_upstream.sh --status     what a merge would bring and where it would conflict; changes nothing
       scripts/merge_upstream.sh --check      only the type check and tests, as after solving a conflict
USAGE
        exit ;;
esac

git fetch --quiet --tags upstream
status=0
[[ "${1:-}" == "--status" ]] && { status=1; shift; }
ref="${1:-$(latest_release)}"
base="$(git merge-base HEAD "${ref}")"
new="$(git rev-list --count "HEAD..${ref}")"
echo "Fork: $(footprint "${base}")"
echo "${ref}: ${new} new commits"
[[ "${new}" != 0 ]] || { echo "Already merged."; exit 0; }

if [[ "${status}" == 1 ]]; then
    git log --format='  %s' "HEAD..${ref}" | head -40
    if out="$(git merge-tree --write-tree --name-only --no-messages HEAD "${ref}")"; then echo "Merges without a conflict."
    else echo "Conflicts in:"; tail -n +2 <<<"${out}" | sed 's/^/  /'; fi
    exit 0
fi

[[ -z "$(git status --porcelain)" ]] || { echo "Commit or set aside your changes first." >&2; exit 1; }
branch="fork/$(tr '/' '-' <<<"${ref#odin-v}")"
git switch -c "${branch}"
# rerere: a conflict solved once is solved the same way next time.
if ! git -c rerere.enabled=true merge --no-ff --no-edit "${ref}"; then
    echo "Solve these, commit, then run: $0 --check" >&2
    git diff --name-only --diff-filter=U >&2
    exit 1
fi
check
