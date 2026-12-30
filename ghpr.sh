#!/usr/bin/env bash
# Commit the current tree, push the branch, and open a pull request for one repo.
#
# Usage:
#   ghpr.sh --repo <path> --branch <name> --commit <message> --title <pr title> [--ready]
#
# The pull request body is --body, or stdin when stdin is not a terminal.
# With neither, the commit message is the body.
# New pull requests are drafts unless --ready is passed.
#
# Call once per repository. This script does not choose the repo, commit
# message, or title, and it does not edit source files. If origin already has
# the requested branch and this checkout is not continuing an open pull
# request on it, the script pushes <branch>-2, -3, … instead of that branch.

set -euo pipefail

usage() {
	cat <<'EOF'
Usage: ghpr.sh --repo <path> --branch <name> --commit <message> --title <pr title> [--body <text>] [--ready]

The pull request body may be passed with --body or on stdin.
New pull requests are drafts unless --ready is passed.
EOF
}

repo=""
branch=""
commit=""
title=""
body=""
ready=0

while [[ $# -gt 0 ]]; do
	case "$1" in
	--repo)
		repo="${2:-}"
		shift 2
		;;
	--branch)
		branch="${2:-}"
		shift 2
		;;
	--commit)
		commit="${2:-}"
		shift 2
		;;
	--title)
		title="${2:-}"
		shift 2
		;;
	--body)
		body="${2:-}"
		shift 2
		;;
	--ready)
		ready=1
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		echo "unknown argument: $1" >&2
		usage >&2
		exit 2
		;;
	esac
done

if [[ -z "$repo" || -z "$branch" || -z "$commit" || -z "$title" ]]; then
	usage >&2
	exit 2
fi

if [[ "$branch" == *" "* || "$branch" == */ || "$branch" == /* ]]; then
	echo "invalid branch name: $branch" >&2
	exit 2
fi

root=$(git -C "$repo" rev-parse --show-toplevel)
cd "$root"

if [[ -z "$body" && ! -t 0 ]]; then
	body=$(cat)
fi
if [[ -z "$body" ]]; then
	body="$commit"
fi

commit_re='^[a-z]+: '
title_re='^[a-z]+\([^)]+\): '
if [[ ! "$commit" =~ $commit_re ]]; then
	echo "warning: commit subject is not '<type>: message'" >&2
fi
if [[ ! "$title" =~ $title_re ]]; then
	echo "warning: PR title is not '<type>(scope): title'" >&2
fi

base=$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)
base="${base#origin/}"
if [[ -z "$base" ]]; then
	if git show-ref --verify --quiet refs/heads/main; then
		base=main
	elif git show-ref --verify --quiet refs/heads/master; then
		base=master
	else
		echo "cannot detect the default branch" >&2
		exit 1
	fi
fi

current=$(git branch --show-current)
if [[ -z "$current" ]]; then
	echo "detached HEAD; checkout a branch first" >&2
	exit 1
fi

# Print the remote commit SHA when origin has the branch (exit 0),
# exit 1 when it does not, exit 2 when the check failed.
remote_branch_sha() {
	local out rc=0
	out=$(git ls-remote --exit-code --heads origin "$1" 2>/dev/null) || rc=$?
	case "$rc" in
	0)
		printf '%s\n' "${out%%[[:space:]]*}"
		return 0
		;;
	2) return 1 ;;
	*)
		echo "could not check origin/$1 (git ls-remote exit $rc)" >&2
		return 2
		;;
	esac
}

# Print the first <name>-N that is free on origin and locally.
next_free_branch() {
	local name="$1"
	local i=2
	local candidate rc
	while ((i <= 50)); do
		candidate="${name}-${i}"
		rc=0
		remote_branch_sha "$candidate" >/dev/null || rc=$?
		if [[ "$rc" -eq 2 ]]; then
			return 2
		fi
		if [[ "$rc" -eq 1 ]] && ! git show-ref --verify --quiet "refs/heads/$candidate"; then
			printf '%s\n' "$candidate"
			return 0
		fi
		i=$((i + 1))
	done
	echo "could not find a free branch name starting at $name" >&2
	return 1
}

requested="$branch"
rc=0
remote_sha=$(remote_branch_sha "$branch") || rc=$?
if [[ "$rc" -eq 2 ]]; then
	exit 1
fi
if [[ "$rc" -eq 0 ]]; then
	reuse=0
	if [[ "$current" == "$branch" ]]; then
		local_sha=$(git rev-parse HEAD)
		if [[ -n "$remote_sha" && "$remote_sha" == "$local_sha" ]]; then
			reuse=1
		elif open_url=$(gh pr list --head "$branch" --state open --json url --jq '.[0].url // ""' 2>/dev/null); then
			if [[ -n "$open_url" ]]; then
				reuse=1
			fi
		else
			tracked=""
			tracked=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null || true)
			if [[ "$tracked" == "origin/$branch" ]]; then
				echo "warning: could not list open pull requests; keeping $branch because it already tracks origin/$branch" >&2
				reuse=1
			fi
		fi
	fi
	if [[ "$reuse" -eq 0 ]]; then
		branch=$(next_free_branch "$requested") || exit 1
		echo "origin/$requested already exists; this checkout is not continuing an open pull request on it, so using $branch" >&2
		if [[ "$current" == "$requested" ]]; then
			git checkout -b "$branch"
			current="$branch"
		fi
	fi
fi

if [[ "$current" != "$branch" ]]; then
	if [[ "$current" == "$base" ]]; then
		git checkout -b "$branch"
	elif [[ "$current" =~ ^[0-9]+- ]]; then
		echo "refusing to leave issue branch $current" >&2
		exit 2
	elif git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' >/dev/null 2>&1; then
		echo "refusing to rename published branch $current to $branch" >&2
		exit 2
	else
		git branch -m "$branch"
	fi
fi

is_secret() {
	local base="${1##*/}"
	case "$base" in
	.env | .env.* | credentials.json | credentials*.json | service-account.json | *.pem | id_rsa | *.p12)
		return 0
		;;
	*)
		return 1
		;;
	esac
}

secret=0
while IFS= read -r line; do
	[[ -z "$line" ]] && continue
	path="${line:3}"
	path="${path##* -> }"
	if is_secret "$path"; then
		echo "refusing to commit secret: $path" >&2
		secret=1
	fi
done < <(git status --porcelain)
if [[ "$secret" -ne 0 ]]; then
	exit 1
fi

if [[ -n "$(git status --porcelain)" ]]; then
	git add -A
	git commit -m "$commit"
fi

ahead=$(git rev-list --count "$base"..HEAD)
if [[ "$ahead" -eq 0 ]]; then
	echo "nothing to pull-request: no commits ahead of $base" >&2
	exit 1
fi

# Push first. -u may fail after a successful push if .git/config is not writable
# (e.g. Cursor sandbox without required_permissions: ["all"]).
if ! git push -u origin HEAD; then
	echo "warning: git push -u failed; retrying push without updating local tracking" >&2
	git push origin HEAD
fi

upstream=""
if upstream=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null); then
	:
fi
if [[ "$upstream" != "origin/$branch" ]]; then
	if git branch --set-upstream-to="origin/$branch" 2>/dev/null; then
		upstream=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}')
	else
		echo "warning: could not set upstream tracking (is .git/config writable?); continuing with origin/$branch" >&2
		upstream=""
	fi
fi
if [[ -n "$upstream" && "$upstream" != "origin/$branch" ]]; then
	echo "upstream is $upstream, expected origin/$branch" >&2
	exit 1
fi
if ! git ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1; then
	echo "origin/$branch was not found after push" >&2
	exit 1
fi

# gh pr view also returns merged and closed pull requests. Only an open one
# means this branch already has the pull request we should update.
if open_url=$(gh pr list --head "$branch" --state open --json url --jq '.[0].url // ""' 2>/dev/null); then
	if [[ -n "$open_url" ]]; then
		echo "$open_url"
		exit 0
	fi
fi

if [[ "$ready" -eq 1 ]]; then
	gh pr create --base "$base" --head "$branch" --title "$title" --body "$body"
else
	gh pr create --draft --base "$base" --head "$branch" --title "$title" --body "$body"
fi
