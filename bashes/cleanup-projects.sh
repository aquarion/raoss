#!/bin/bash
# Iterates over subdirectories of the current directory, switches each git repo to
# main, pulls the latest changes, then prunes merged branches and worktrees via
# git deadwood. Optional first argument is the directory search depth (default 1;
# use 2 or 3 for a workspace with repos grouped under category directories).
# Linked worktrees (where .git is a file) are skipped; deadwood handles those
# from their main checkout.

STARTING_DIRECTORY=$(realpath .)
MAXDEPTH=${1:-1}

echo "Starting cleanup of git projects in $STARTING_DIRECTORY with max depth of $MAXDEPTH"
find .  -maxdepth "$MAXDEPTH" -type d | while read -r DIR; do
	pushd "$DIR" || continue
	if [ -d .git ]; then
		git switch main &&
			git pull &&
			git deadwood
	fi
	popd || cd "$STARTING_DIRECTORY" || exit 5
done
