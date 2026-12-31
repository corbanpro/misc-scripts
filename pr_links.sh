#!/usr/bin/env bash
# Print the files-changed link of every open pull request by corbanpro in
# signalscode that is not labeled deploy: include in next. By default skips
# drafts; pass --drafts to include them.
# Optionally filter results to PRs whose title contains the given search string.
# Pass -d/--descriptions to also print each PR title.
#
# Usage: pr_links [--drafts] [-d|--descriptions] [title-search]
#
# is:open is:pr author:corbanpro archived:false draft:false org:signalscode
# sort:updated-desc -label:"deploy: include in next"
# (--drafts omits draft:false)

set -euo pipefail

show_descriptions=0
include_drafts=0
args=()

while [[ $# -gt 0 ]]; do
	case "$1" in
	-d | --descriptions)
		show_descriptions=1
		shift
		;;
	--drafts)
		include_drafts=1
		shift
		;;
	-h | --help)
		cat <<'EOF'
Usage: pr_links [--drafts] [-d|--descriptions] [title-search]

Print /changes links for open PRs by corbanpro in signalscode that are not
labeled deploy: include in next. Drafts are excluded unless --drafts is set.
An optional title-search keeps only PRs whose title contains that string.

  --drafts            include draft PRs (default: non-draft only)
  -d, --descriptions  also print each PR title
EOF
		exit 0
		;;
	--)
		shift
		args+=("$@")
		break
		;;
	-*)
		echo "unknown flag: $1" >&2
		echo "Usage: pr_links [--drafts] [-d|--descriptions] [title-search]" >&2
		exit 2
		;;
	*)
		args+=("$1")
		shift
		;;
	esac
done

query="${args[*]:-}"

search_args=(
	is:open
	is:pr
	author:corbanpro
	archived:false
	org:signalscode
	sort:updated-desc
)
if [[ $include_drafts -eq 0 ]]; then
	search_args+=(draft:false)
fi

gh search prs \
	"${search_args[@]}" \
	--sort updated \
	--order desc \
	--limit 1000 \
	--json title,url \
	-- -label:"deploy: include in next" |
	jq -r --arg q "$query" --arg d "$show_descriptions" '
	.[]
	| select($q == "" or (.title | ascii_downcase | contains($q | ascii_downcase)))
	| (.url + "/changes") as $link
	| if $d == "1" then "\(.title)\n\($link)\n" else $link end
'
