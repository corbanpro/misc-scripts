#!/bin/bash

dirs=(~/dev ~/.scripts ~/.config ~/.config/nvim)

# Shared repo discovery (same as uall.sh): a root is a repo if it has .git,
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

repos=()
for root in "${dirs[@]}"; do
	while IFS= read -r repo_path; do
		repos+=("$repo_path")
	done < <(discover_repos "$root")
done

check_ssh=0
for arg in "$@"; do
	case "$arg" in
	--ssh) check_ssh=1 ;;
	esac
done

print_dir() {
	local dir="${1/#$HOME/~}"
	echo -e "${C_CYAN}$(printf "%-36s" $dir) $2${C_RESET}"
}

# Function to check for uncommitted changes
check_uncommitted_changes() {
	local dir=$1
	if [ -n "$(git -C "$dir" status --porcelain)" ]; then
		print_dir "$dir"
	fi
}

# Function to check for unpushed commits
check_unpushed_commits() {
	local dir=$1
	if [ -z "$(git -C "$dir" remote)" ]; then
		return
	fi
	push_status=$(git -C "$dir" rev-list --left-right --count @{upstream}...HEAD 2>/dev/null)
	if [ $? -ne 0 ]; then
		echo "Warning: Repository in $dir has no upstream set."
		return
	fi
	local behind_ahead=(${push_status})
	local ahead=${behind_ahead[1]}
	if [ "$ahead" -gt 0 ]; then
		print_dir "$dir"
	fi
}

# Function to check if the branch is on master
check_branch_not_master() {
	local dir="$1"
	local branch=$(git -C "$dir" rev-parse --abbrev-ref HEAD 2>/dev/null)

	if [ -z "$branch" ]; then
		echo "Failed to get branch for $dir" >&2
		return 1
	fi

	# Check if branch is NOT master or main
	if [ "$branch" != "master" ] && [ "$branch" != "main" ]; then
		print_dir "$dir" "$branch"
	fi
}

check_for_extra_branches() {
	local dir="$1"

	count=$(git -C "$dir" branch --format='%(refname:short)' | grep -v "^main$" | grep -v "^master$" | grep -v "^debug/.*" | grep -v "^draft/.*" | grep -v "^archive/.*" | grep -v "^x/.*" | wc -l)

	if [[ "$count" -gt 0 ]]; then
		print_dir "$dir" "$count"
	fi
}

# scp-style (git@host:path) or ssh://, rather than https://
is_ssh_remote() {
	local url="$1"
	case "$url" in
	ssh://* | git+ssh://*) return 0 ;;
	*://*) return 1 ;;
	*@*:*) return 0 ;;
	esac
	return 1
}

check_ssh_remotes() {
	local dir="$1"
	local name url
	while read -r name url _; do
		if is_ssh_remote "$url"; then
			print_dir "$dir" "$url"
		fi
	done < <(git -C "$dir" remote -v 2>/dev/null | awk '!seen[$2]++ { print $1, $2 }')
}

check_main_up_to_date() {
	local dir="$1"

	# Fetch latest refs (required)
	git -C "$dir" fetch origin main --quiet 2>/dev/null || git -C "$dir" fetch origin master --quiet

	# Check if we're on main
	local current_branch=$(git -C "$dir" rev-parse --abbrev-ref HEAD 2>/dev/null)

	if [[ "$current_branch" == "main" || "$current_branch" == "master" ]]; then
		# Check if local main is behind origin/main
		if [[ "$(git -C "$dir" rev-list --count main..origin/main 2>/dev/null || git -C "$dir" rev-list --count master..origin/master 2>/dev/null)" -gt 0 ]]; then
			print_dir "$dir"
		fi
	fi
}

# Run one mode's check against a discovered repo
check_directory() {
	local dir=$1
	case "$mode" in
	unpushed) check_unpushed_commits "$dir" ;;
	uncommitted) check_uncommitted_changes "$dir" ;;
	master) check_branch_not_master "$dir" ;;
	extra_branches) check_for_extra_branches "$dir" ;;
	master_current) check_main_up_to_date "$dir" ;;
	ssh) check_ssh_remotes "$dir" ;;
	esac
}

mode="uncommitted"
echo "Checking for untracked changes"

for d in "${repos[@]}"; do
	check_directory "$d"
done

mode="unpushed"
echo
echo "Checking for unpushed commits"

for d in "${repos[@]}"; do
	check_directory "$d"
done

mode="master"
echo
echo "Checking for branches not on main"

for d in "${repos[@]}"; do
	check_directory "$d"
done

mode="extra_branches"
echo
echo "Checking for extra branches"

for d in "${repos[@]}"; do
	check_directory "$d"
done

if [[ "$check_ssh" -eq 1 ]]; then
	mode="ssh"
	echo
	echo "Checking for SSH remotes"

	for d in "${repos[@]}"; do
		check_directory "$d"
	done
fi
