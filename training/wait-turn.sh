#!/bin/sh
# Waits, inside the tmux session named $1, until no cursive-* session created before it is left.
# Queued jobs wait only for the ones ahead of them, so two queued jobs never wait for each other
# (2026-11-26: with "wait for every other session", two queued jobs waited forever).
self=${1:?usage: wait-turn.sh <session>}
me=$(tmux display-message -p -t "$self" '#{session_created}')
while tmux ls -F '#{session_created} #{session_name}' 2>/dev/null |
	awk -v me="$me" -v self="$self" '$2 ~ /^cursive-/ && $2 != self && $1 <= me' | grep -q .; do
	sleep 60
done
