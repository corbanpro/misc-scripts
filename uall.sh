#!/bin/bash

# Shared repo discovery (same as cgit.sh): a root is a repo if it has .git,
# otherwise its direct children that have .git are the repos. Skips archive/.
discover_repos() {
	local root=$1
	[ -d "$root" ] || return
	if [ -e "$root/.git" ]; then
		printf '%s\n' "$root"
		return
	fi
	find "$root" -mindepth 1 -maxdepth 1 -type d ! -name archive -exec test -e '{}/.git' \; -print | sort
}

dirs=("$HOME/dev" "$HOME/.scripts" "$HOME/.config" "$HOME/.config/nvim")

repos=()
# bash 3.2 (macOS /bin/bash) has no associative arrays, so dedupe with a delimited string.
seen="|"
for root in "${dirs[@]}"; do
	while IFS= read -r repo_path; do
		case "$seen" in *"|$repo_path|"*) continue ;; esac
		if [ -n "$(git -C "$repo_path" remote)" ]; then
			seen="$seen$repo_path|"
			repos+=("$repo_path")
		fi
	done < <(discover_repos "$root")
done

skip_repos=("x-bff")
if ((${#skip_repos[@]} > 0)); then
	kept=()
	for r in "${repos[@]}"; do
		name="${r##*/}"
		for s in "${skip_repos[@]}"; do
			[[ "$name" == "$s" ]] && continue 2
		done
		kept+=("$r")
	done
	repos=("${kept[@]}")
fi

while getopts "nvr:" opt; do
	case $opt in
	v) verbose=true ;;
	n) not_repo=true ;;
	r) repo="$OPTARG" ;;
	*) echo "Unknown flag" ;;
	esac
done

function echo_verbose {
	if [[ $verbose == true ]]; then
		echo -e "$@"
	fi
}

function update_repo {
	dir=$1
	label="~${dir#"$HOME"}"
	cd "$dir" || return 1

	if [ -n "$(git status --porcelain)" ]; then
		echo -e "\033[0;33mSkipping update to $label because there are local changes\033[0m"
		return
	fi

	echo_verbose "Starting Update: \033[32m$label\033[0m"

	echo_verbose "\033[34mSwitching to main branch on $label\033[0m"

	if [[ $verbose == true ]]; then
		git switch $(git symbolic-ref refs/remotes/origin/HEAD | sed 's@^refs/remotes/origin/@@') || return 1
	else
		git switch $(git symbolic-ref refs/remotes/origin/HEAD | sed 's@^refs/remotes/origin/@@') --quiet || return 1
	fi

	echo_verbose "\033[34mPulling Changes on $label\033[0m"

	if [[ $verbose == true ]]; then
		git pull || return 1
	else
		git pull --no-stat --quiet || return 1
	fi

	echo_verbose "\033[36mtrimming merged branches for $label\033[0m"

	(git branch --merged main 2>/dev/null || git branch --merged master) | grep -vE "^\s*main|^\s*master|^\*" | while read -r branch; do
		if [[ ! $branch == debug/* && ! $branch == archive/* ]]; then
			git branch -d "$branch" >/dev/null
		fi
	done

	echo_verbose "\033[32mUpdate Complete: $label\033[0m"
	echo_verbose
}

function update_failed {
	dir=$1
	echo -e "\033[31mUpdate Failed: ~${dir#"$HOME"}\033[0m"
}

function run_update {
	dir=$1
	update_repo "$dir" || update_failed "$dir"
}

function run {
	run_update "$1" &
}

if [[ -n "$repo" ]]; then
	for r in "${repos[@]}"; do
		if [[ $not_repo == true ]]; then
			if [[ ! "${r}" =~ "${repo}" ]]; then
				run "$r"
			fi
		else
			if [[ "${r}" =~ "${repo}" ]]; then
				run "$r"
			fi
		fi
	done
else
	for r in "${repos[@]}"; do
		run "$r"
	done
fi

wait

if [[ $verbose == true ]]; then
	echo -e "\033[32mAll updates completed.\033[0m"
fi
