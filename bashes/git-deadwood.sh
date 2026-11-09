#!/bin/bash
# Removes worktrees whose branch is already merged into main (or master),
# deletes local branches already merged, then prunes stale remote-tracking
# references with git fetch --prune.
#
# Worktree removal is deliberately conservative: it never touches the main
# worktree, the one you are standing in, locked worktrees, detached HEADs,
# worktrees with uncommitted/untracked changes (plain `git worktree remove`
# refuses those). A brand-new branch with no commits counts as merged, so a
# clean, empty worktree will go too; nothing is lost, as it has no commits or
# changes.

COLOR_RED='\033[0;31m'
COLOR_GREEN='\033[0;32m'
COLOR_RESET='\033[0m'

if ! git rev-parse --show-toplevel > /dev/null 2>&1; then
	echo -e "${COLOR_RED}You need to be in a git repo for this to have any hope of working${COLOR_RESET}"
	exit 1
fi

if [ "$(git rev-parse --verify main 2>/dev/null)" ]; then
	MAIN=main
elif [ "$(git rev-parse --verify master 2>/dev/null)" ]; then
	MAIN=master
else
	echo -e "${COLOR_RED}N\'eer main nor master branch here, I cannot help thee.${COLOR_RESET}"
	exit 5
fi

echo -e "${COLOR_GREEN}Removing worktrees whose branch has been merged into $MAIN${COLOR_RESET}"
HERE=$(git rev-parse --show-toplevel)
FOUND_WORKTREE=0

remove_worktree_if_merged() {
	local path="$1" branch="$2" locked="$3"
	[ -z "$branch" ] && return          # detached HEAD
	[ "$branch" = "$MAIN" ] && return
	[ "$path" = "$HERE" ] && return
	FOUND_WORKTREE=1
	if [ -n "$locked" ]; then
		echo " - Skipping $path ($branch): locked"
	elif ! git merge-base --is-ancestor "refs/heads/$branch" "$MAIN"; then
		echo " - Keeping $path ($branch): not merged"
	elif ! git merge-base --is-ancestor "refs/heads/$branch" "$(git rev-parse --abbrev-ref "$branch@{upstream}" 2>/dev/null || echo HEAD)"; then
		# Same test `git branch -d` applies: upstream if set, else HEAD.
		echo " - Keeping $path ($branch): not merged into its upstream (unpushed?)"
	elif git worktree remove "$path" 2>/dev/null; then
		echo " - Removed $path ($branch)"
	else
		echo -e " - ${COLOR_RED}Keeping $path ($branch): has uncommitted changes${COLOR_RESET}"
	fi
}

# --porcelain emits one block per worktree, separated by blank lines. The
# first block is the main worktree, which we never remove.
first=1 wt_path="" wt_branch="" wt_locked=""
while IFS= read -r line; do
	case "$line" in
	"worktree "*) wt_path="${line#worktree }" ;;
	"branch refs/heads/"*) wt_branch="${line#branch refs/heads/}" ;;
	"locked"*) wt_locked=1 ;;
	"")
		if [ -n "$wt_path" ]; then
			[ "$first" = 1 ] || remove_worktree_if_merged "$wt_path" "$wt_branch" "$wt_locked"
			first=0
		fi
		wt_path="" wt_branch="" wt_locked=""
		;;
	esac
done < <(git worktree list --porcelain; echo)
[ "$FOUND_WORKTREE" = 0 ] && echo " - No other worktrees"
git worktree prune

echo ""
echo -e "${COLOR_GREEN}Deleting local branches that have been merged into $MAIN${COLOR_RESET}"
# Lines starting with * or + are checked out here / in another worktree.
BRANCHES=$(git branch --merged="$MAIN" | grep -vE "^[*+]|^ +$MAIN\$")
[ -n "$BRANCHES" ] && echo "$BRANCHES" | xargs git branch -d

echo ""
echo -e "${COLOR_GREEN}Pruning locally tracked remote branches${COLOR_RESET}"
git fetch --prune

echo -e "${COLOR_GREEN}Pruning local branches tracking a deleted remote${COLOR_RESET}"
BRANCHES=$(git branch -vv | awk '/: gone]/ && $1 != "*" && $1 != "+" {print $1}')
[ -n "$BRANCHES" ] && echo "$BRANCHES" | xargs git branch -d