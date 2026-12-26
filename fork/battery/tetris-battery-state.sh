#!/usr/bin/env bash
# tetris-battery-state: keep the battery percentage across reboots and kernel switches
# on the CMF Phone 1.
#
#   tetris-battery-state.sh save      save capacity, charge and coulomb counter
#   tetris-battery-state.sh restore   on 7.3, anchor mt6375-battery from the saved state
#
# The MT6375 coulomb counter (CAR, sysfs charge_counter) keeps counting across reboots.
# 7.3's mt6375-gauge starts from a voltage estimate, which reads high after boot; writing
# charge_now (fork/battery/mt6375-gauge-anchor.patch) replaces it with the saved charge.
#
# Overrides for tests: TETRIS_BATTERY_SYS, TETRIS_BATTERY_DIR, TETRIS_BATTERY_NOW,
# TETRIS_BATTERY_WAIT (tries, 0.5 s each).
set -euo pipefail

SYS=${TETRIS_BATTERY_SYS:-/sys/class/power_supply}
DIR=${TETRIS_BATTERY_DIR:-/var/lib/tetris-battery}
STATE=$DIR/state
WAIT=${TETRIS_BATTERY_WAIT:-60}
MAX_AGE_73=$((24 * 3600))
MAX_AGE_61=$((30 * 60))

log() { echo "tetris-battery-state: $*"; }

now() { echo "${TETRIS_BATTERY_NOW:-$(date +%s)}"; }

is_int() { [[ ${1:-} =~ ^-?[0-9]+$ ]]; }

read_attr() { # read_attr <supply dir> <attr>: prints the value, or nothing
    local f=$1/$2
    [[ -r $f ]] || return 0
    tr -d ' \n' < "$f" 2>/dev/null || true
}

running_kernel() {
    if [[ -d $SYS/mt6375-battery ]]; then
        echo 7.3
    elif [[ -d $SYS/battery ]]; then
        echo 6.1
    else
        case $(uname -r) in
            6.1*) echo 6.1 ;;
            7.*) echo 7.3 ;;
            *) echo unknown ;;
        esac
    fi
}

cmd_save() {
    local k psy cap full design now_uah car ts tmp
    k=$(running_kernel)
    case $k in
        7.3) psy=$SYS/mt6375-battery ;;
        6.1) psy=$SYS/battery ;;
        *) log "save: no battery power supply found; nothing saved"; return 0 ;;
    esac
    cap=$(read_attr "$psy" capacity)
    full=$(read_attr "$psy" charge_full)
    design=$(read_attr "$psy" charge_full_design)
    now_uah=$(read_attr "$psy" charge_now)
    car=$(read_attr "$psy" charge_counter)
    if ! is_int "$cap"; then
        log "save: $psy/capacity unreadable; keeping the previous state"
        return 0
    fi
    ts=$(now)
    mkdir -p "$DIR"
    tmp=$(mktemp "$DIR/.state.XXXXXX")
    {
        echo "kernel=$k"
        echo "timestamp=$ts"
        echo "capacity=$cap"
        is_int "$full" && echo "charge_full=$full"
        is_int "$design" && echo "charge_full_design=$design"
        is_int "$now_uah" && echo "charge_now=$now_uah"
        is_int "$car" && echo "charge_counter=$car"
        true
    } > "$tmp"
    chmod 644 "$tmp"
    mv -f "$tmp" "$STATE"
    log "saved: kernel $k, $cap %, charge_now ${now_uah:-n/a} uAh, charge_counter ${car:-n/a} uAh"
}

state_get() { # state_get <key>
    local line
    line=$(grep -E "^$1=" "$STATE" 2>/dev/null | tail -n 1) || true
    echo "${line#*=}"
}

write_attr() { # write_attr <file> <value>
    if [[ ! -w $1 ]]; then
        log "restore: $1 is not writable (kernel without the battery anchor patch?); leaving the OCV estimate"
        return 1
    fi
    if ! echo "$2" > "$1" 2>/dev/null; then
        log "restore: writing $2 to $1 failed; leaving the gauge as it is"
        return 1
    fi
}

cmd_restore() {
    local psy=$SYS/mt6375-battery i
    local sk st scap sfull snow scar ts age
    local full design cur_car delta target

    for ((i = 0; i < WAIT; i++)); do
        [[ -e $psy/charge_now ]] && break
        # booted 6.1: nothing to restore there
        [[ -d $SYS/battery && ! -d $psy ]] && break
        sleep 0.5
    done
    if [[ ! -e $psy/charge_now ]]; then
        if [[ -d $SYS/battery ]]; then
            log "restore: running 6.1 (vendor gauge); nothing to restore"
        else
            log "restore: $psy/charge_now did not appear; leaving the gauge as it is"
        fi
        return 0
    fi

    if [[ ! -r $STATE ]]; then
        log "restore: no saved state in $STATE; keeping the OCV estimate"
        return 0
    fi
    sk=$(state_get kernel)
    st=$(state_get timestamp)
    scap=$(state_get capacity)
    sfull=$(state_get charge_full)
    snow=$(state_get charge_now)
    scar=$(state_get charge_counter)
    if ! is_int "$st"; then
        log "restore: saved state has no valid timestamp; keeping the OCV estimate"
        return 0
    fi
    ts=$(now)
    age=$((ts - st))
    if (( age < -300 )); then
        log "restore: saved state is dated in the future (${age}s); keeping the OCV estimate"
        return 0
    fi

    full=$(read_attr "$psy" charge_full)
    design=$(read_attr "$psy" charge_full_design)
    is_int "$design" || design=$full
    if ! is_int "$full" || (( full <= 0 )); then
        log "restore: cannot read $psy/charge_full; keeping the OCV estimate"
        return 0
    fi

    # a learnt capacity saved on 7.3, only within 70..110 % of the design capacity
    if [[ $sk == 7.3 ]] && is_int "$sfull" && is_int "$design" &&
       (( sfull >= design * 7 / 10 && sfull <= design * 11 / 10 && sfull != full )); then
        if write_attr "$psy/charge_full" "$sfull"; then
            full=$sfull
            log "restore: charge_full set to $sfull uAh"
        fi
    fi

    case $sk in
        7.3)
            if (( age > MAX_AGE_73 )); then
                log "restore: state saved on 7.3 is ${age}s old (> 24 h); keeping the OCV estimate"
                return 0
            fi
            cur_car=$(read_attr "$psy" charge_counter)
            if ! is_int "$scar" || ! is_int "$cur_car" || ! is_int "$snow"; then
                log "restore: coulomb counter or saved charge missing; keeping the OCV estimate"
                return 0
            fi
            delta=$((cur_car - scar))
            if (( delta > full || delta < -full )); then
                log "restore: coulomb counter moved by $delta uAh (more than the capacity); it was probably reset, keeping the OCV estimate"
                return 0
            fi
            target=$((snow + delta))
            log "restore: 7.3 state ${age}s old: $snow uAh + coulomb counter delta $delta uAh"
            ;;
        6.1)
            if (( age > MAX_AGE_61 )); then
                log "restore: state saved on 6.1 is ${age}s old (> 30 min); keeping the OCV estimate"
                return 0
            fi
            if is_int "$snow" && (( snow >= 0 )); then
                target=$snow
                log "restore: seeding from 6.1 (${age}s old): charge_now $snow uAh"
            elif is_int "$scap" && (( scap >= 0 && scap <= 100 )); then
                target=$((scap * full / 100))
                log "restore: seeding from 6.1 (${age}s old): $scap % of $full uAh"
            else
                log "restore: saved 6.1 state has no usable charge; keeping the OCV estimate"
                return 0
            fi
            ;;
        *)
            log "restore: saved state is from unknown kernel '$sk'; keeping the OCV estimate"
            return 0
            ;;
    esac

    (( target < 0 )) && target=0
    (( target > full )) && target=full
    if write_attr "$psy/charge_now" "$target"; then
        log "restore: mt6375-battery charge_now set to $target uAh ($(( (target * 100 + full / 2) / full )) % of $full uAh), capacity now $(read_attr "$psy" capacity) %"
    fi
    return 0
}

case ${1:-} in
    save) cmd_save ;;
    restore) cmd_restore ;;
    *) echo "usage: $0 save|restore" >&2; exit 2 ;;
esac
