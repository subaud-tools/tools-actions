#!/usr/bin/env bash
# Verify before connecting; the pre-push hook only compares outgoing IDs.
set -euo pipefail

reject() {
    echo 'Missing, malformed or unverified push update. Use just push for branches or just push-tag for tags.' >&2
    exit 1
}

tag_commit() {
    # The hook already has a push connection. Never fetch missing objects here.
    GIT_NO_LAZY_FETCH=1 git rev-parse --verify "$1^{commit}"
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
            refs/tags/*) oid=$(tag_commit "$oid") || reject ;;
            refs/heads/*) ;;
            *) continue ;; # Other namespaces are the caller's policy.
        esac
        [[ $oid == "${TOOLS_VERIFIED_COMMIT:-}" ]] || reject
    done
    # A partial final line is not a complete Git update.
    [[ -z $line ]] || reject
    if [[ $seen != true ]]; then
        echo 'Git supplied no updates. Compare local and remote refs before retrying just push or just push-tag.' >&2
        exit 1
    fi
}

qualified_ref() {
    case $2 in
        refs/*|-*) echo "Expected an unqualified name: $2" >&2; exit 1 ;;
    esac
    git check-ref-format "refs/$1/$2" || exit 1
    printf 'refs/%s/%s\n' "$1" "$2"
}

cleanup() {
    if [[ -f $checkout/.git ]]; then
        git worktree remove --force "$checkout"
    fi
    rm -rf "$scratch"
}

push_ref() {
    local command=$1 remote=$2 source destination oid commit
    if [[ $command == push-tag ]]; then
        source=$(qualified_ref tags "$3")
        destination=$source
        oid=$(git show-ref --verify --hash "$source")
        commit=$(tag_commit "$oid")
        set --
    else
        source=$(qualified_ref heads "$3")
        destination=$(qualified_ref heads "$4")
        oid=$(git show-ref --verify --hash "$source")
        commit=$oid
        set -- --set-upstream
    fi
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

    if [[ $(git show-ref --verify --hash "$source") != "$oid" ]]; then
        echo "$source moved during verification. Use just $command again." >&2
        exit 1
    fi
    # Keep the exact annotation even if the tag name moves after the check.
    # Branches need their name for upstream tracking; the hook checks the ID.
    if [[ $command == push-tag ]]; then source=$oid; fi
    TOOLS_VERIFIED_COMMIT=$commit git push --no-follow-tags "$@" -- "$remote" "$source:$destination"
}

if [[ ( $# == 4 && $1 == push ) || ( $# == 3 && $1 == push-tag ) ]]; then
    push_ref "$@"
elif [[ $# == 1 && $1 == check ]]; then
    check_updates
else
    echo 'Usage: push.sh push REMOTE LOCAL_BRANCH REMOTE_BRANCH | push.sh push-tag REMOTE TAG | push.sh check' >&2
    exit 2
fi
