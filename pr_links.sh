#!/usr/bin/env bash
# Print the title and link of every open, non-draft pull request by corbanpro
# in signalscode that is not labeled include-in-next-deploy.
#
# is:open is:pr author:corbanpro archived:false draft:false org:signalscode
# sort:updated-desc -label:include-in-next-deploy

set -euo pipefail

gh search prs \
	is:open \
	is:pr \
	author:corbanpro \
	archived:false \
	draft:false \
	org:signalscode \
	sort:updated-desc \
	--sort updated \
	--order desc \
	--limit 1000 \
	--json title,url \
	--template '{{range .}}{{.title}}{{"\n"}}{{.url}}{{"\n\n"}}{{end}}' \
	-- -label:include-in-next-deploy
