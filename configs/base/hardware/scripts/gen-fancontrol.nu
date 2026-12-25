#!/usr/bin/nu --no-config-file
# regenerated every boot: it87 shuffles hwmonN across reboots

use std/assert

const SYS = "/sys"
const HWMON = $"($SYS)/class/hwmon"
export const BOARD_NAME_FILE = $"($SYS)/class/dmi/id/board_name"
export const CONFIG = "/etc/fancontrol"
export const BOARD = "X870E AORUS ELITE WIFI7"
const INTERVAL_S = 5
# Tctl jumps 15C within seconds on any burst; averaging 4 readings (20 s) keeps the fans from chasing it
const AVERAGE = 4
# the 9950X3D idles at 65-75C (Tjmax 95C): the ramp starts above that
const TJMAX_C = 95
const REACTION_S_MAX = 30
const TEMP_MIN_C = 72
const TEMP_MAX_C = 90
# 16%: near-silent, but every fan spins, so a mis-identified channel never stalls
const PWM_FLOOR = 40
const PWM_START = 90
const PWM_MAX = 255

def sysfs-read [file: path]: nothing -> string {
    assert ($file | str starts-with $"($SYS)/") $"sysfs-read: ($file) is outside sysfs, it would read as absent"
    try { open --raw $file | str trim } catch { "" }
}

def hwmon-find [pattern: string]: nothing -> any {
    assert ($pattern | str starts-with "^") $"hwmon-find: ($pattern) could match inside another chip's name"
    ls $HWMON | get name | where { (sysfs-read $"($in)/name") =~ $pattern } | path basename | get --optional 0
}

def bios [why: string]: nothing -> nothing {
    print --stderr $"fancontrol: ($why), leaving fans to the BIOS"
}

def main []: nothing -> nothing {
    # fancontrol refuses a config that breaks one of these and leaves every fan where it was
    assert ($TEMP_MIN_C < $TEMP_MAX_C) $"gen-fancontrol: the ramp ends at ($TEMP_MAX_C)C, before it starts"
    assert ($TEMP_MAX_C < $TJMAX_C) $"gen-fancontrol: full speed only at ($TEMP_MAX_C)C, where the cpu already throttles"
    assert ($PWM_FLOOR > 0) "gen-fancontrol: the fans would stop when idle"
    assert ($PWM_FLOOR <= $PWM_START) "gen-fancontrol: a fan starts below the speed it idles at"
    assert ($PWM_START <= $PWM_MAX) $"gen-fancontrol: a start of ($PWM_START) is past full speed"
    assert ($AVERAGE * $INTERVAL_S <= $REACTION_S_MAX) $"gen-fancontrol: averages ($AVERAGE * $INTERVAL_S) s, too slow for a real load"

    if (sysfs-read $BOARD_NAME_FILE) != $BOARD { return (bios $"not the ($BOARD)") }

    # its force_id and ignore_resource_conflict come from /etc/modprobe.d/it87.conf
    ^modprobe -q it87 | complete | ignore

    let it87 = hwmon-find '^it8'
    if $it87 == null { return (bios "it87 did not load (check dmesg for the force_id)") }
    let k10 = hwmon-find '^k10temp$'
    if $k10 == null { return (bios "no k10temp sensor") }

    let tctl = glob $"($HWMON)/($k10)/temp*_label" | where { (sysfs-read $in) == "Tctl" }
        | each { path basename | str replace "_label" "_input" } | get --optional 0 | default temp1_input

    let pwms = glob $"($HWMON)/($it87)/pwm[0-9]" | path basename | sort
    if ($pwms | is-empty) { return (bios "it87 exposes no pwm channels") }

    let every = {|value| $pwms | each { $"($it87)/($in)=($value)" } | str join " " }
    let devpath = {|h| $"($HWMON)/($h)/device" | path expand | str replace $"($SYS)/" "" }

    [
        "# managed by arch-dotfiles/hardware; regenerated each boot by fancontrol-gen.service"
        $"INTERVAL=($INTERVAL_S)"
        $"DEVPATH=($it87)=(do $devpath $it87) ($k10)=(do $devpath $k10)"
        $"DEVNAME=($it87)=(sysfs-read $'($HWMON)/($it87)/name') ($k10)=(sysfs-read $'($HWMON)/($k10)/name')"
        $"FCTEMPS=(do $every $'($k10)/($tctl)')"
        # no FCFANS: the forced it87 reads 0 or 10000 rpm at random, and fancontrol kicks a 0 rpm fan to MINSTART
        $"MINTEMP=(do $every $TEMP_MIN_C)"
        $"MAXTEMP=(do $every $TEMP_MAX_C)"
        $"MINSTART=(do $every $PWM_START)"
        $"MINSTOP=(do $every $PWM_FLOOR)"
        $"MINPWM=(do $every $PWM_FLOOR)"
        $"MAXPWM=(do $every $PWM_MAX)"
        $"AVERAGE=(do $every $AVERAGE)"
    ] | to text | save --force $CONFIG

    # no systemctl here: fancontrol.service must not be touched while it starts
    let curve = $"($PWM_FLOOR)/($PWM_MAX) floor to ($TEMP_MIN_C)C, full by ($TEMP_MAX_C)C"
    print --stderr $"fancontrol: ($pwms | length) fan channel\(s\) on ($it87) now follow Tctl \(($curve)\)"
}
