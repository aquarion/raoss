#!/bin/bash
# Redeploy every PHP docker app in the istic + aquarion GitHub orgs so they pick up a new PHP patch release.
#
# Usage: php_redeploy.sh [-n|--dry-run] [-y|--yes] [MIN_VERSION]
#   MIN_VERSION  e.g. 8.4.15. Repos on that PHP minor stream are only released once the
#                base image on Docker Hub actually carries >= MIN_VERSION. Default: latest patch.
#
# A "PHP app" = non-archived repo with a Dockerfile (root, or docker/production/) whose FROM line mentions php, plus a
# .github/workflows/release.yml (workflow_dispatch, version_bump input). Redeploy = run that
# workflow with version_bump=patch, which rebuilds the image from the floating base tag.
# Skipped (with a reason): digest-pinned bases (dependabot's job) and fully-pinned .php-version.

set -uo pipefail

ORGS="istic aquarion"
DRY=0; YES=0; MIN=""
for a in "$@"; do
	case "$a" in
		-n|--dry-run) DRY=1 ;;
		-y|--yes) YES=1 ;;
		[0-9]*.[0-9]*.[0-9]*) MIN="$a" ;;
		*) echo "Unknown argument: $a" >&2; exit 2 ;;
	esac
done

version_ge() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" = "$2" ]; } # $1 >= $2

declare -A LATEST
latest_for() { # latest patch for minor stream $1 (cached)
	[ -z "${LATEST[$1]:-}" ] && LATEST[$1]=$(curl -fsS "https://www.php.net/releases/index.php?json&version=$1" | jq -r '.version // empty')
	echo "${LATEST[$1]}"
}

hub_pushed() { # last-push time of docker hub tag: $1 = image (php | dunglas/frankenphp), $2 = tag
	local img="$1"; [[ "$img" == */* ]] || img="library/$img"
	curl -fsS "https://hub.docker.com/v2/repositories/$img/tags/$2" | jq -r '.tag_last_pushed // empty'
}

TODO=()
while read -r repo; do
	file() { gh api "repos/$repo/contents/$1" -q .content 2>/dev/null | base64 -d 2>/dev/null; }
	for df in Dockerfile docker/production/Dockerfile; do
		from=$(file $df | grep -i '^FROM.*php' | tail -1 | awk '{print $2}')
		[ -n "$from" ] && break
	done
	[ -z "$from" ] && continue
	gh api "repos/$repo/contents/.github/workflows/release.yml" >/dev/null 2>&1 || { echo "SKIP $repo: no release.yml"; continue; }

	if [[ "$from" == *@sha256:* ]]; then echo "SKIP $repo: base image pinned by digest ($from), bump it first"; continue; fi
	if [[ "$from" == *'${PHP_VERSION}'* ]]; then
		pv=$(file .php-version | tr -d '[:space:]')
		[[ "$pv" =~ ^[0-9]+\.[0-9]+$ ]] || { echo "SKIP $repo: .php-version '$pv' is not a floating minor"; continue; }
		from=${from//'${PHP_VERSION}'/$pv}
	fi

	img=${from%%:*}; tag=${from#*:}
	minor=$(grep -oE 'php:?[0-9]+\.[0-9]+' <<<"$from" | grep -oE '[0-9]+\.[0-9]+' | head -1)
	[ -z "$minor" ] && { echo "SKIP $repo: can't find PHP minor in '$from'"; continue; }
	target=$(latest_for "$minor")
	[ -z "$target" ] && { echo "SKIP $repo: couldn't get latest PHP $minor from php.net"; continue; }
	if [ -n "$MIN" ] && [ "${MIN%.*}" = "$minor" ] && ! version_ge "$target" "$MIN"; then
		echo "SKIP $repo: latest PHP $minor is $target, below requested $MIN"; continue
	fi

	# exact-version tag exists, and the floating tag was pushed at/after it (so it includes it).
	# ISO timestamps compare lexically. Digests can't be compared: floating tags rebuild more often.
	want=$(hub_pushed "$img" "${tag/$minor/$target}")
	have=$(hub_pushed "$img" "$tag")
	if [ -z "$want" ] || [[ "$have" < "$want" ]]; then
		echo "WAIT $repo: $from not yet rebuilt for PHP $target on Docker Hub"; continue
	fi
	# idempotent: a release published after the exact-version base tag already has this PHP
	rel=$(gh release view -R "$repo" --json publishedAt -q .publishedAt 2>/dev/null)
	if [ -n "$rel" ] && [[ "$rel" > "$want" ]]; then
		echo "DONE $repo: already released ($rel) after PHP $target"; continue
	fi
	echo "OK   $repo: $from == PHP $target"
	TODO+=("$repo")
done < <(for o in $ORGS; do gh repo list "$o" --no-archived --source -L 300 --json nameWithOwner -q '.[].nameWithOwner'; done)

[ ${#TODO[@]} -eq 0 ] && { echo "Nothing to redeploy."; exit 0; }
[ $DRY -eq 1 ] && { echo "Dry run: would release ${TODO[*]}"; exit 0; }
if [ $YES -ne 1 ]; then
	read -r -p "Run patch release for ${TODO[*]}? [y/N] " ans
	[[ "$ans" =~ ^[Yy]$ ]] || exit 1
fi
for repo in "${TODO[@]}"; do
	if out=$(gh workflow run release.yml -R "$repo" -f version_bump=patch 2>&1); then
		echo "Released $repo: $(grep -o 'https://[^ ]*/runs/[0-9]*' <<<"$out" || echo "https://github.com/$repo/actions/workflows/release.yml")"
	else
		echo "FAILED $repo: $out"
	fi
done
