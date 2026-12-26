#!/usr/bin/env bash
# Host tests for fork/battery/tetris-battery-state.sh with mock power_supply trees.
#   bash fork/battery/tests/run-tests.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
S=$HERE/tetris-battery-state.sh
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); echo "PASS $*"; }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

NOW=1798300000
FULL=5000000

reset() {
    rm -rf "$T/sys" "$T/state"
    mkdir -p "$T/sys" "$T/state"
}

psy73() { # psy73 <capacity> <charge_now> <charge_counter> [charge_full]
    local d=$T/sys/mt6375-battery
    mkdir -p "$d"
    echo "$1" > "$d/capacity"
    echo "$2" > "$d/charge_now"
    echo "$3" > "$d/charge_counter"
    echo "${4:-$FULL}" > "$d/charge_full"
    echo "$FULL" > "$d/charge_full_design"
}

psy61() { # psy61 <capacity> [charge_now]
    local d=$T/sys/battery
    mkdir -p "$d"
    echo "$1" > "$d/capacity"
    echo "$FULL" > "$d/charge_full"
    echo "$FULL" > "$d/charge_full_design"
    [[ -n ${2:-} ]] && echo "$2" > "$d/charge_now"
    return 0
}

state() { # state key=value...
    mkdir -p "$T/state"
    printf '%s\n' "$@" > "$T/state/state"
}

run() { # run <save|restore> [now]
    TETRIS_BATTERY_SYS=$T/sys TETRIS_BATTERY_DIR=$T/state TETRIS_BATTERY_NOW=${2:-$NOW} \
        TETRIS_BATTERY_WAIT=1 bash "$S" "$1" > "$T/out" 2>&1
}

val() { tr -d ' \n' < "$1"; }

echo "== syntax"
bash -n "$S" && ok "tetris-battery-state.sh syntax" || bad "syntax"
bash -n "$HERE/install.sh" && ok "install.sh syntax" || bad "install.sh syntax"

echo "== save"
reset; psy61 25 1250000
run save
check "6.1 save records kernel" "grep -qx kernel=6.1 $T/state/state"
check "6.1 save records capacity" "grep -qx capacity=25 $T/state/state"
check "6.1 save records charge_now" "grep -qx charge_now=1250000 $T/state/state"
check "6.1 save records timestamp" "grep -qx timestamp=$NOW $T/state/state"
check "6.1 save omits missing charge_counter" "! grep -q charge_counter $T/state/state"

reset; psy73 38 1900000 -42000
run save
check "7.3 save records kernel" "grep -qx kernel=7.3 $T/state/state"
check "7.3 save records charge_counter" "grep -qx charge_counter=-42000 $T/state/state"
check "7.3 save records charge_full" "grep -qx charge_full=$FULL $T/state/state"
check "atomic write leaves no temp file" "[[ -z \$(find $T/state -name '.state.*') ]]"
check "state file is a regular file" "[[ -f $T/state/state && ! -L $T/state/state ]]"

echo "== 6.1 -> 7.3 seed"
reset; psy73 38 1900000 1000
state kernel=6.1 timestamp=$((NOW - 120)) capacity=25 charge_now=1250000 charge_full=$FULL
run restore
check "6.1 seed uses saved charge_now" "[[ \$(val $T/sys/mt6375-battery/charge_now) == 1250000 ]]"

reset; psy73 38 1900000 1000
state kernel=6.1 timestamp=$((NOW - 60)) capacity=25 charge_full=$FULL
run restore
check "6.1 seed falls back to capacity * full / 100" "[[ \$(val $T/sys/mt6375-battery/charge_now) == 1250000 ]]"

reset; psy73 38 1900000 1000
state kernel=6.1 timestamp=$((NOW - 3600)) capacity=25 charge_now=1250000
run restore
check "6.1 seed older than 30 min is ignored" "[[ \$(val $T/sys/mt6375-battery/charge_now) == 1900000 ]]"

echo "== 7.3 -> 7.3 coulomb counter delta"
reset; psy73 40 2000000 90000
state kernel=7.3 timestamp=$((NOW - 600)) capacity=30 charge_now=1500000 charge_counter=100000 charge_full=$FULL
run restore
check "CAR delta is applied (1500000 + (90000-100000))" "[[ \$(val $T/sys/mt6375-battery/charge_now) == 1490000 ]]"

reset; psy73 40 2000000 130000
state kernel=7.3 timestamp=$((NOW - 600)) capacity=30 charge_now=1500000 charge_counter=100000 charge_full=$FULL
run restore
check "charging delta is applied" "[[ \$(val $T/sys/mt6375-battery/charge_now) == 1530000 ]]"

reset; psy73 40 2000000 20000
state kernel=7.3 timestamp=$((NOW - 600)) capacity=2 charge_now=50000 charge_counter=100000
run restore
check "result is clamped at 0" "[[ \$(val $T/sys/mt6375-battery/charge_now) == 0 ]]"

reset; psy73 40 2000000 0
state kernel=7.3 timestamp=$((NOW - 600)) capacity=30 charge_now=1500000 charge_counter=7000000
run restore
check "CAR reset guard keeps the OCV estimate" "[[ \$(val $T/sys/mt6375-battery/charge_now) == 2000000 ]] && grep -q 'probably reset' $T/out"

reset; psy73 40 2000000 90000 4800000
state kernel=7.3 timestamp=$((NOW - 600)) capacity=30 charge_now=1500000 charge_counter=100000 charge_full=4800000
run restore
check "saved learnt charge_full is kept" "[[ \$(val $T/sys/mt6375-battery/charge_full) == 4800000 ]]"

reset; psy73 40 2000000 90000
state kernel=7.3 timestamp=$((NOW - 600)) capacity=30 charge_now=1500000 charge_counter=100000 charge_full=1000000
run restore
check "charge_full outside 70..110 % is not restored" "[[ \$(val $T/sys/mt6375-battery/charge_full) == $FULL ]]"

echo "== stale / missing state"
reset; psy73 40 2000000 90000
state kernel=7.3 timestamp=$((NOW - 90000)) capacity=30 charge_now=1500000 charge_counter=100000
run restore
check "7.3 state older than 24 h is ignored" "[[ \$(val $T/sys/mt6375-battery/charge_now) == 2000000 ]]"

reset; psy73 40 2000000 90000
run restore
check "missing state keeps the OCV estimate" "[[ \$(val $T/sys/mt6375-battery/charge_now) == 2000000 ]] && grep -q 'no saved state' $T/out"

reset; psy73 40 2000000 90000
state kernel=7.3 timestamp=garbage capacity=30 charge_now=1500000 charge_counter=100000
run restore
check "invalid timestamp keeps the OCV estimate" "[[ \$(val $T/sys/mt6375-battery/charge_now) == 2000000 ]]"

echo "== 6.1 restore is a no-op"
reset; psy61 25 1250000
state kernel=7.3 timestamp=$((NOW - 60)) capacity=40 charge_now=2000000 charge_counter=1
run restore
check "restore on 6.1 changes nothing" "[[ \$(val $T/sys/battery/charge_now) == 1250000 ]] && grep -q 'running 6.1' $T/out"

echo
echo "battery tests: $pass passed, $fail failed"
[[ $fail == 0 ]]
