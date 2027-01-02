#!/usr/bin/env bash
# Verify before connecting; the pre-push hook only compares outgoing IDs.
set -euo pipefail

reject() {
    echo 'Missing, malformed or unverified push update. Use just push.' >&2
    exit 1
}

check_updates() {
    local line source oid destination old seen=false
    local fields='^([^[:space:]]+) ([0-9a-f]+) (refs/[^[:space:]]+) ([0-9a-f]+)$'
    while IFS= read -r line; do
        [[ $line =~ $fields ]] || reject
        source=${BASH_REMATCH[1]}
        oid=${BASH_REMATCH[2]}
        destination=${BASH_REMATCH[3]}
        old=${BASH_REMATCH[4]}
        [[ ( ${#oid} == 40 || ${#oid} == 64 ) && ${#old} -eq ${#oid} ]] || reject
        git check-ref-format "$destination" || reject
        seen=true
        if [[ $oid =~ ^0+$ ]]; then
            [[ $source == '(delete)' ]] || reject
            continue
        fi
        [[ $source != '(delete)' ]] || reject
        case $destination in
            refs/tags/*) continue ;;
            refs/heads/*) [[ $oid == "${TOOLS_VERIFIED_COMMIT:-}" ]] || reject ;;
            *) continue ;; # Other namespaces are the caller's policy.
        esac
    done
    # A partial final line is not a complete Git update.
    [[ -z $line ]] || reject
    if [[ $seen != true ]]; then
        echo 'Git supplied no updates. Check whether the branch is up to date or needs a fast-forward before using just push.' >&2
        exit 1
    fi
}

branch_ref() {
    case $1 in
        refs/*|-*) echo "Expected an unqualified branch name: $1" >&2; exit 1 ;;
    esac
    git check-ref-format "refs/heads/$1" || exit 1
    printf 'refs/heads/%s\n' "$1"
}

cleanup() {
    if [[ -f $checkout/.git ]]; then
        git worktree remove --force "$checkout"
    fi
    rm -rf "$scratch"
}

push_branch() {
    local remote=$1 source destination commit
    source=$(branch_ref "$2")
    destination=$(branch_ref "$3")
    commit=$(git show-ref --verify --hash "$source")
    unset TOOLS_VERIFIED_COMMIT

    scratch=$(mktemp -d)
    checkout=$scratch/verify
    trap cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    git worktree add --detach "$checkout" "$commit"
    (
        cd "$checkout"
        # Git commands in the recipe must use the detached checkout's index and HEAD.
        unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX
        unset PACKAGES TARGETS BUILD_ONLY SKIP_LINT
        # Inherited just options can skip recipes or select another checkout.
        for option in "${!JUST_@}"; do unset "$option"; done
        export GOLANGCI_LINT_CACHE="${GOLANGCI_LINT_CACHE:-$scratch/lint}"
        just verify
    )
    cleanup
    trap - EXIT HUP INT TERM

    if [[ $(git show-ref --verify --hash "$source") != "$commit" ]]; then
        echo "$source moved during verification. Use just push again." >&2
        exit 1
    fi
    # The hook checks Git's actual choice in case the branch moves again.
    TOOLS_VERIFIED_COMMIT=$commit git push --no-follow-tags --set-upstream -- "$remote" "$source:$destination"
}

if [[ $# == 4 && $1 == push ]]; then
    push_branch "$2" "$3" "$4"
elif [[ $# == 1 && $1 == check ]]; then
    check_updates
else
    echo 'Usage: push.sh push REMOTE LOCAL_BRANCH REMOTE_BRANCH | push.sh check' >&2
    exit 2
fi
