#!/usr/bin/env -S nu --no-config-file
# The D-Bus activation file and the unit it hands the start to agree on bus name, unit and binary, and the unit
# refuses a start outside a graphical session.

use std/assert

const UNIT = path self services/kdeconnectd.service
const ACTIVATION = path self config/org.kde.kdeconnect.service

def keys [file: path]: nothing -> record {
    open --raw $file | lines | parse --regex '^(?<key>\w+)=(?<value>.*)$' | transpose --header-row --as-record
}

def main [] {
    let unit = keys $UNIT
    let activation = keys $ACTIVATION
    assert equal $activation.SystemdService ($UNIT | path basename) "daemon.test: SystemdService names another unit"
    assert equal $activation.Name $unit.BusName "daemon.test: the unit waits for another bus name"
    assert equal $activation.Exec $unit.ExecStart "daemon.test: activation and unit run different binaries"
    assert equal $unit.Requisite graphical-session.target "daemon.test: the unit starts without a graphical session"
    let run = ^systemd-analyze --user verify $UNIT | complete
    assert equal $run.exit_code 0 $"daemon.test: systemd-analyze: ($run.stderr)"
}
