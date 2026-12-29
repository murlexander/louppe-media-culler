#!/bin/zsh
# Launch, observe and clean up one background Louppe instance on disposable media.
# Never activates apps, posts global input or touches the user's folders.
# Usage: see `verify.sh help` and the verify-louppe SKILL.md.
set -euo pipefail
zmodload zsh/datetime

skill_dir="${0:A:h:h}"
repo="${skill_dir:h:h:h}/mac"
state="/private/tmp/louppe-verify"
fail() { print -u2 -- "verify: $1"; exit "${2:-2}"; }
note() { print -- "verify: $*"; }

usage() {
    cat <<'EOF'
verify.sh doctor                         read-only: repo, desktop, running Louppe, our instance
verify.sh launch [--topic T] [--count N] [--video] [--app PATH] [--reuse]
                                         disposable media + background launch; waits until usable
verify.sh shot <name>                    screenshot of our Louppe window (no activation)
verify.sh record <name>                  sidecar copy + media, export and Trash listings into evidence
verify.sh press <key> [--command]        desktop handover only (LOUPPE_FOREGROUND_UI=1)
verify.sh quit                           quit our instance; media stays for --reuse
verify.sh cleanup                        quit, delete scratch media, list surviving evidence
verify.sh selftest                       main-window selection regression cases (no app needed)
EOF
}

tool() {
    # Compile a Swift helper once per source hash, outside iCloud, like doctor.sh.
    local source="$1" name="$2"
    local dir="/private/tmp/louppe-tools-$(shasum -a 256 "$source" | awk '{print $1}')"
    if [[ ! -x "$dir/$name" ]]; then
        mkdir -p "$dir"
        local tmp="$(mktemp "$dir/$name.XXXXXX")"
        cd "$repo" && source "$repo/Scripts/lib/xcode_env.sh" >/dev/null 2>&1 || true   # subshell: $(tool …)
        xcrun swiftc "$source" -o "$tmp" >/dev/null || { rm -f "$tmp"; fail "could not compile $name" 1; }
        mv -f "$tmp" "$dir/$name"
    fi
    print -r -- "$dir/$name"
}
control() { "$(tool "$repo/Scripts/lib/app_control.swift" app_control)" "$@"; }
probe() { "$(tool "$skill_dir/scripts/louppe_probe.swift" louppe_probe)" "$@"; }

read_state() { [[ -f "$state/$1" ]] && cat "$state/$1" || true; }
our_pid() {
    # Our instance only: recorded pid, still alive, still running the recorded executable.
    local pid="$(read_state pid)" exe="$(read_state executable)"
    [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null || return 1
    [[ "$(ps -ww -p "$pid" -o comm= 2>/dev/null)" == "$exe" ]] || return 1
    print -r -- "$pid"
}
louppe_pids() {
    # Every Louppe-family process, whoever started it.
    ps -axww -o pid=,comm= | awk '$2 ~ /\/Louppe$/ || $2 ~ /louppe - to review$/ || $2 ~ /\/Louppe\.app\// {print $1}' | sort -u
}
check_frontmost() {
    # $1: frontmost line recorded when this step started.
    local now="$(control frontmost 2>/dev/null || print unknown)"
    [[ -n "$1" && "${1%%$'\t'*}" != "${now%%$'\t'*}" ]] || return 0
    if [[ "$now" == com.alexandermarkin.louppe* ]]; then
        print -u2 -- "verify: FAIL Louppe became frontmost during this step ($1 -> $now); report it, don't refocus anything"
    else
        print -u2 -- "verify: note: frontmost changed during this step ($1 -> $now), most likely the user switching apps"
    fi
}
step_start() { control frontmost 2>/dev/null || true; }
start_log_query() {
    # The new PID's own readiness line (SessionOpeningMetrics) since this launch's second
    # (`log show` takes no fractions), so a recycled PID's older line can't match. Runs as a
    # tracked background child: a slow query must not hold up the sidecar check or the
    # deadline, and its exit status (not stderr) says whether the log could answer.
    # $1 pid, $2 launch time in whole epoch seconds.
    /usr/bin/log show --start "@$2" --style compact \
        --predicate "processIdentifier == $1 AND subsystem == \"com.alexandermarkin.louppe\" AND category == \"OpeningReadiness\"" \
        >"$state/log.out" 2>"$state/log.err" &
}
stop_log_query() {
    # $1: the query's pid, or empty. Kills it if it still runs (SIGKILL if it
    # ignores SIGTERM for a second), then reaps it.
    [[ -n "$1" ]] || return 0
    kill "$1" 2>/dev/null || true
    local i
    for i in {1..10}; do kill -0 "$1" 2>/dev/null || break; sleep 0.1; done
    kill -KILL "$1" 2>/dev/null || true
    wait "$1" 2>/dev/null || true
}
stage_manager() { [[ "$(defaults read com.apple.WindowManager GloballyEnabled 2>/dev/null)" == 1 ]] && print on || print off; }

cmd_doctor() {
    print -- "Repo: $repo"
    print -- "HEAD: $(git -C "$repo" log -1 --format='%h %s')"
    print -- "Dirty files: $(git -C "$repo" status --porcelain | wc -l | tr -d ' ')"
    print -- "Frontmost: $(control frontmost 2>/dev/null || print unknown)"
    print -- "Stage Manager: $(stage_manager)"
    local all="$(louppe_pids | tr '\n' ' ')"
    print -- "Louppe-family pids: ${all:-none}"
    if pid="$(our_pid)"; then
        print -- "Our instance: pid $pid, $(read_state executable)"
        print -- "Media: $(read_state media_dir)"
        print -- "Windows, all layers (id onscreen layer x y w h title):"
        probe windows "$pid" | sed 's/^/  /'
        print -- "Main window (id w h match): $(probe main "$pid" 2>&1 | tr '\t' ' ')"
        [[ -f "$(read_state media_dir)/.louppe_session.json" ]] && print -- 'Sidecar: present' || print -- 'Sidecar: missing'
    else
        print -- 'Our instance: none'
        [[ -z "$all" ]] || print -- 'WARN: a Louppe we did not start is running; do not drive or quit it.'
    fi
    local app="$(read_state app)"
    [[ -n "$app" ]] || app=/Applications/Louppe.app
    print -- "App: $app $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null) ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist" 2>/dev/null)); checkout VERSION: $(tr '\n' ' ' < "$repo/VERSION")"
    print -- "Evidence: $(read_state evidence_dir)"
}

cmd_launch() {
    local topic=verify count=8 video=0 app=/Applications/Louppe.app reuse=0
    while (( $# )); do
        case "$1" in
            --topic) topic="$2"; shift 2 ;;
            --count) count="$2"; shift 2 ;;
            --video) video=1; shift ;;
            --app) app="${2:A}"; shift 2 ;;
            --reuse) reuse=1; shift ;;
            *) fail "unknown launch option: $1" ;;
        esac
    done
    [[ "$topic" != *[^a-zA-Z0-9_-]* ]] || fail '--topic accepts letters, numbers, underscores and hyphens'
    [[ -z "$(louppe_pids)" ]] || fail 'a Louppe is already running; this skill drives only an instance it starts (see doctor)'
    local executable="$app/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist")"
    [[ -x "$executable" ]] || fail "no executable in $app"
    local media evidence
    if (( reuse )); then
        media="$(read_state media_dir)"; evidence="$(read_state evidence_dir)"
        [[ -d "$media" ]] || fail 'nothing to reuse; launch without --reuse'
    else
        [[ ! -d "$state" ]] || fail "scratch from an earlier run exists; run cleanup first ($state)"
        media="$state/media"
        evidence="$HOME/Documents/tmp/louppe-shots/$(date +%F)-$topic"
        mkdir -p "$media" "$state/export" "$evidence"
        probe fixtures "$media" "$count" >/dev/null
        (( ! video )) || cp "$repo/Tests/Fixtures/AccessibilityMedia/captioned-described.mov" "$media/verify-video.mov"
        print -r -- "$media" > "$state/media_dir"
        print -r -- "$evidence" > "$state/evidence_dir"
    fi
    print -r -- "$app" > "$state/app"
    print -r -- "$executable" > "$state/executable"
    local before="$(step_start)" started=$EPOCHREALTIME sidecar="$media/.louppe_session.json"
    LOUPPE_BACKGROUND_LAUNCH=1 nohup "$executable" -openFolder "$media" >>"$state/launch.log" 2>&1 &!
    local pid=$!
    print -r -- "$pid" > "$state/pid"
    # Ready means this PID published the session (its own Opening ready line, or a sidecar
    # written after launch when `log show` fails; an old sidecar or the Welcome window proves
    # nothing) and the main window,
    # matched by its Accessibility frame, has a capturable surface.
    local deadline=$(( SECONDS + 40 )) window='' opened='' next_log=0 main_status=0 strip_since=0
    local log_pid='' log_since=0 log_problem='' log_status=0
    while (( SECONDS < deadline )); do
        kill -0 "$pid" 2>/dev/null || { stop_log_query "$log_pid"; fail "Louppe exited during launch (log: $state/launch.log)" 1; }
        if [[ "$(ps -ww -p "$pid" -o comm= 2>/dev/null)" == "$executable" ]]; then
            if [[ -z "$opened" ]]; then
                if [[ -n "$log_pid" ]]; then
                    if ! kill -0 "$log_pid" 2>/dev/null; then
                        wait "$log_pid" && log_status=0 || log_status=$?
                        grep -q 'Opening ready:' "$state/log.out" && opened='Opening ready logged'
                        log_problem=''
                        if (( log_status != 0 )); then
                            log_problem="log show exited $log_status"
                            [[ ! -s "$state/log.err" ]] || log_problem+=": $(head -n 1 "$state/log.err")"
                        fi
                        log_pid=''; next_log=$(( SECONDS + 2 ))
                    elif (( SECONDS - log_since >= 10 )); then
                        stop_log_query "$log_pid"
                        log_problem='log show gave no answer within 10 seconds'
                        log_pid=''; next_log=$(( SECONDS + 2 ))
                    fi
                elif (( SECONDS >= next_log )); then
                    start_log_query "$pid" "${started%.*}"
                    log_pid=$!; log_since=$SECONDS
                fi
                # The opening worker writes the sidecar before the session is published (the
                # window may still be at its scanning size), so it counts only when the log
                # can't answer.
                if [[ -z "$opened" && -n "$log_problem" && -f "$sidecar" ]] && (( $(stat -f %Fm "$sidecar") > started )); then
                    opened="sidecar written; $log_problem"
                fi
            fi
            if [[ -n "$opened" ]]; then
                window="$(probe main "$pid" 2>"$state/main.err")" && break
                main_status=$?
                if (( main_status == 4 )); then
                    (( strip_since )) || strip_since=$SECONDS
                    (( SECONDS - strip_since < 5 )) || break   # Stage Manager won't put it back on stage by itself
                else
                    strip_since=0
                fi
            fi
        fi
        sleep 0.3
    done
    stop_log_query "$log_pid"
    check_frontmost "$before"
    [[ -n "$opened" ]] || fail "pid $pid neither logged Opening ready nor wrote the sidecar within 40 seconds${log_problem:+ ($log_problem)}; run doctor, then cleanup" 1
    if [[ -z "$window" ]]; then
        print -u2 -r -- "verify: $(sed 's/^louppe_probe: //' "$state/main.err")"
        (( main_status == 4 )) && fail "pid $pid opened the folder but Stage Manager holds its window in the strip: record works, shot doesn't; see SKILL.md Gotchas" 4
        fail "pid $pid opened the folder ($opened) but its main window has no capturable surface; run doctor" 1
    fi
    sleep 2   # first thumbnails and Info settle after the sidecar appears
    note "ready: pid $pid ($opened), window ${window//$'\t'/ }, media $media"
    note "evidence: $evidence"
}

cmd_shot() {
    local name="${1:-}" pid window out tmp before="$(step_start)"
    [[ -n "$name" && "$name" != *[^a-zA-Z0-9_-]* ]] || fail 'shot needs a name (letters, numbers, - and _)'
    pid="$(our_pid)" || fail 'no instance started by this skill is running'
    window="$(probe main "$pid")" || fail 'no capturable main window (reason above)' $?
    window="${window%%$'\t'*}"
    out="$(read_state evidence_dir)/$name.png"; tmp="$state/shot.png"
    # Wait for two identical captures so loading thumbnails don't end up in the proof.
    screencapture -x -o -l "$window" "$out"
    for _ in {1..20}; do
        sleep 0.5
        screencapture -x -o -l "$window" "$tmp"
        if cmp -s "$out" "$tmp"; then break; fi
        mv -f "$tmp" "$out"
    done
    rm -f "$tmp"
    check_frontmost "$before"
    print -r -- "$out"
}

cmd_record() {
    local name="${1:-}" media evidence
    [[ -n "$name" && "$name" != *[^a-zA-Z0-9_-]* ]] || fail 'record needs a name'
    media="$(read_state media_dir)"; evidence="$(read_state evidence_dir)"
    [[ -d "$media" ]] || fail 'no media; launch first'
    [[ ! -f "$media/.louppe_session.json" ]] || /usr/bin/python3 -m json.tool "$media/.louppe_session.json" > "$evidence/$name-sidecar.json"
    { print -- "# $media"; ls -la "$media"
      print -- "\n# $state/export (disposable Export destination)"; ls -laR "$state/export"
      print -- "\n# verify-* items in the user's Trash (Clean Up proof)"; if trash="$(ls -la "$HOME/.Trash" 2>/dev/null)"; then print -r -- "$trash" | grep ' verify-' || print -- none; else print -- 'unreadable (no Full Disk Access): check Finder > Trash during a handover'; fi
    } > "$evidence/$name-files.txt"
    print -r -- "$evidence/$name-files.txt"
    [[ ! -f "$evidence/$name-sidecar.json" ]] || print -r -- "$evidence/$name-sidecar.json"
}

cmd_press() {
    local pid
    pid="$(our_pid)" || fail 'no instance started by this skill is running'
    probe press "$pid" "$@"
}

cmd_quit() {
    local pid before="$(step_start)"
    if pid="$(our_pid)"; then
        control quit "$pid" 20 || fail "pid $pid did not quit within 20 seconds; never force-kill it" 3
        note "quit pid $pid"
    else
        note 'no instance of ours is running'
    fi
    rm -f "$state/pid"
    check_frontmost "$before"
}

cmd_cleanup() {
    local evidence="$(read_state evidence_dir)"
    cmd_quit
    if our_pid >/dev/null; then fail 'our instance is still running; scratch kept' 3; fi
    rm -rf -- "$state"
    note "removed $state"
    if [[ -n "$evidence" && -d "$evidence" ]]; then
        note "evidence kept in $evidence:"
        ls -1 "$evidence" | sed 's/^/  /'
    fi
}

case "${1:-help}" in
    doctor) shift; cmd_doctor "$@" ;;
    launch) shift; cmd_launch "$@" ;;
    shot) shift; cmd_shot "$@" ;;
    record) shift; cmd_record "$@" ;;
    press) shift; cmd_press "$@" ;;
    quit) shift; cmd_quit "$@" ;;
    cleanup) shift; cmd_cleanup "$@" ;;
    selftest) shift; probe selftest ;;
    help|-h|--help) usage ;;
    *) usage >&2; exit 2 ;;
esac
