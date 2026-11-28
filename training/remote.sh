#!/bin/sh
# Runs training on another machine over SSH. Reads training/remote.env (gitignored; copy
# training/remote.example.env), or training/remote.<name>.env with CURSIVE_REMOTE=<name> for another
# machine (e.g. CURSIVE_REMOTE=<name> training/remote.sh status). See training/README.md.
#
#   training/remote.sh sync             copy the git-tracked files of training/ over
#   training/remote.sh setup            sync, create the uv environment, fetch and cache the data
#   training/remote.sh train <config>   sync, then train in a detached tmux session
#   training/remote.sh queue <configs…> train them one after another, after any running run
#   training/remote.sh job <name> <cmd> any command, queued after running sessions (log: runs/<name>.log)
#   training/remote.sh status           tmux sessions and the tail of each running log
#   training/remote.sh pull             copy runs/ back (checkpoints included)
#   training/remote.sh ssh              open a shell in the remote training/ folder
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
ENV_FILE="remote${CURSIVE_REMOTE:+.$CURSIVE_REMOTE}.env"
[ "${CURSIVE_REMOTE:-}" != example ] && [ -f "$HERE/$ENV_FILE" ] || {
	echo "training/$ENV_FILE missing: copy training/remote.example.env and fill it in" >&2
	exit 1
}
# shellcheck disable=SC1090
. "$HERE/$ENV_FILE"
: "${REMOTE_HOST:?set in $ENV_FILE}" "${REMOTE_DIR:?set in $ENV_FILE}" "${REMOTE_BACKEND:?set in $ENV_FILE}"
REMOTE_TRAINING="$REMOTE_DIR/training"

# Remote shells may not have uv on PATH when not interactive. A leading ~/ in REMOTE_VENV
# becomes the remote's $HOME/: sourcing remote.env here already turned an unquoted ~ into
# this machine's home, so map that back too (not every remote shell expands ~ either).
REMOTE_ENV='export PATH="$HOME/.local/bin:$PATH";'
if [ -n "${REMOTE_VENV:-}" ]; then
	case "$REMOTE_VENV" in
	"~/"*) REMOTE_VENV="\$HOME/${REMOTE_VENV#"~/"}" ;;
	"$HOME/"*) REMOTE_VENV="\$HOME/${REMOTE_VENV#"$HOME/"}" ;;
	esac
	REMOTE_ENV="$REMOTE_ENV export UV_PROJECT_ENVIRONMENT=\"$REMOTE_VENV\";"
fi
REMOTE_SHARED=${REMOTE_SHARED:-0}

# Commands go to the remote's sh on stdin, so they work whatever the login shell is (not POSIX on
# the Linux machine). The folder sync drops the executable bit: run scripts with sh.
remote() { printf '%s\n' "$REMOTE_ENV cd $REMOTE_TRAINING && $1" | ssh "$REMOTE_HOST" sh; }

sync() {
	if [ "$REMOTE_SHARED" = 1 ]; then
		echo "shared folder: the folder sync moves the files (check it has caught up before training)"
		return
	fi
	ssh "$REMOTE_HOST" "mkdir -p $REMOTE_TRAINING"
	(cd "$REPO" && git ls-files training) | rsync -az --files-from=- "$REPO/" "$REMOTE_HOST:$REMOTE_DIR/"
	echo "synced to $REMOTE_HOST:$REMOTE_TRAINING"
}

# Logs: Python unbuffered (lines appear as they're printed) and without the line ROCm's libdrm
# prints at every start when it can't find its GPU name list ("(null): No such file or
# directory", harmless). The pattern has no quotes so it survives the nested shells.
log_env="export PYTHONUNBUFFERED=1;"
clean="grep --line-buffered -v ^.null.:.No.such.file.or.directory"
# Other cursive-* sessions still running (session names only; no tmux format string).

case "${1:-}" in
sync) sync ;;
setup)
	sync
	remote "uv sync && sh ./fetch-training-data.sh && uv run python -m cursive_train.data --missing && uv run python -c '
import torch; ok = torch.cuda.is_available() or torch.backends.mps.is_available()
print(\"torch\", torch.__version__, \"accelerator:\", torch.cuda.get_device_name() if torch.cuda.is_available() else (\"mps\" if ok else \"NONE\"))'"
	;;
train)
	config=${2:?usage: remote.sh train configs/<name>.json}
	name=$(basename "$config" .json)
	sync
	wrap=""
	[ "$REMOTE_BACKEND" = mps ] && wrap="caffeinate -i"
	remote "mkdir -p runs && tmux new-session -d -s cursive-$name sh -c '$REMOTE_ENV $log_env $wrap uv run python -m cursive_train.train $config 2>&1 | $clean | tee runs/$name.log'"
	echo "started tmux session cursive-$name on $REMOTE_HOST (log: runs/$name.log)"
	;;
queue)
	# Runs the configs one after another in one tmux session, once no other cursive-* session
	# (a run started with `train`) is left.
	shift
	[ $# -gt 0 ] || { echo "usage: remote.sh queue configs/<a>.json configs/<b>.json ..."; exit 2; }
	sync
	wrap=""
	[ "$REMOTE_BACKEND" = mps ] && wrap="caffeinate -i"
	steps="sh wait-turn.sh cursive-queue"
	for config in "$@"; do
		name=$(basename "$config" .json)
		steps="$steps; $wrap uv run python -m cursive_train.train $config 2>&1 | $clean > runs/$name.log"
	done
	remote "mkdir -p runs && tmux new-session -d -s cursive-queue sh -c '$REMOTE_ENV $log_env $steps'"
	echo "queued on $REMOTE_HOST in tmux session cursive-queue: $*"
	;;
job)
	# Any training-folder command, queued like `queue` (after other cursive-* sessions).
	name=${2:?usage: remote.sh job <name> <command...>}
	shift 2
	[ $# -gt 0 ] || { echo "usage: remote.sh job <name> <command...>"; exit 2; }
	sync
	wrap=""
	[ "$REMOTE_BACKEND" = mps ] && wrap="caffeinate -i"
	wait="sh wait-turn.sh cursive-$name"
	remote "mkdir -p runs && tmux new-session -d -s cursive-$name sh -c '$REMOTE_ENV $log_env $wait; $wrap $* 2>&1 | $clean > runs/$name.log'"
	echo "queued on $REMOTE_HOST in tmux session cursive-$name: $*"
	;;
status) remote 'tmux ls 2>/dev/null || echo "no tmux sessions"; for f in runs/*.log; do [ -f "$f" ] && { echo "== $f"; tail -n 3 "$f"; }; done; true' ;;
pull)
	[ "$REMOTE_SHARED" = 1 ] && {
		echo "shared folder: runs/ arrives through the folder sync"
		exit 0
	}
	mkdir -p "$HERE/runs"
	rsync -az "$REMOTE_HOST:$REMOTE_TRAINING/runs/" "$HERE/runs/"
	echo "pulled into training/runs/"
	;;
ssh) ssh -t "$REMOTE_HOST" "sh -c '$REMOTE_ENV cd $REMOTE_TRAINING && exec \"\$SHELL\" -l'" ;;
*)
	sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
	exit 2
	;;
esac
