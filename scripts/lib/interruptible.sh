#!/usr/bin/env bash
# ctrl+c, a closed terminal or a TERM ends the whole run (nushell's try would swallow the first): SIGTERM to every nu and
# setsid'd child, exit 130.
set -euo pipefail

if [[ ${1-} == --lock ]]; then
    exec 9>> "$2"
    flock 9
    shift 2
fi

interrupted=
# shellcheck disable=SC2329 # the signal traps call it
stop() {
    interrupted=$1
    local victims
    victims=$(ps -e -o pid=,ppid=,sid=,comm= | awk -v root=$$ -v sid="$sid" '
		{ parent[$1] = $2; session[$1] = $3; name[$1] = $4 }
		END {
			for (p in parent) {
				q = parent[p]
				while (q != root && q in parent) q = parent[q]
				if (q == root && (name[p] == "nu" || session[p] != sid)) print p
			}
		}')
    if [[ -n $victims ]]; then
        # shellcheck disable=SC2086 # one pid per word
        kill -TERM $victims 2> /dev/null || true
    fi
}

# a caller's own DOT_RUN_POINTER (dot test bench, which removes the run logs it caused) gets the run file on exit
pointer_outer=${DOT_RUN_POINTER-}
# shellcheck disable=SC2329 # the EXIT trap calls it
pointer_release() {
    if [[ -n $pointer_outer && -f $pointer_outer && ! -s $pointer_outer ]]; then
        cat "$pointer" > "$pointer_outer" 2> /dev/null || true
    fi
    rm -f "$pointer"
}

sid=$(ps -o sid= -p $$ | tr -d ' ')
pointer=$(mktemp --tmpdir dot-run.XXXXXX)
trap pointer_release EXIT
trap 'stop ctrl+c' INT
trap 'stop "terminal closed"' HUP
trap 'stop terminated' TERM
# an asynchronous command starts with SIGINT ignored and stdin on /dev/null: undo both
exec 3<&0
(
    trap - INT TERM
    # a hangup reaches the whole process group: were nu to die of it first, its setsid'd steps would go on, orphaned, with
    # the lock free. The supervisor ends them all instead
    trap '' HUP
    exec env DOT_INTERRUPTIBLE="$sid" DOT_RUN_POINTER="$pointer" "$@" <&3 3<&- 9<&-
) &
child=$!
exec 3<&-

status=0
while :; do
    wait "$child" && status=0 || status=$?
    kill -0 "$child" 2> /dev/null || break
done

if [[ -n $interrupted ]]; then
    message="interrupted ($interrupted): the run stopped, its later phases did not run"
    # a closed terminal takes no message
    echo "dot: $message" >&2 || true
    logger -t dot -- "$message" 2> /dev/null || true
    run=$(cat "$pointer")
    if [[ -n $run && -f $run ]]; then
        id=$(basename "$run" .jsonl)
        printf '{"time":"%s","level":"ERROR","run":"%s","span":"","module":"","verb":"","msg":"%s","kind":"interrupted"}\n' \
            "$(date --iso-8601=seconds)" "$id" "$message" >> "$run"
    fi
    exit 130
fi
exit "$status"
