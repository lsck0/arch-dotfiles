#!/usr/bin/env -S nu --no-config-file

const HERE = path self | path expand | path dirname
use ($HERE | path join network-wifi-profiles.nu) [wifi-profiles]

const RESCAN_SETTLE = 1.5sec

def main [mode?: string] {
    if $mode == rescan {
        ^nmcli dev wifi rescan | complete
        sleep $RESCAN_SETTLE
    }
    # a profile's ssid connects with the saved secret, no password asked
    let known = wifi-profiles | get ssid
    # ssid last and unescaped, so colons in it stay part of it
    ^nmcli -t -e no -f ACTIVE,SIGNAL,SECURITY,SSID dev wifi list
        | lines
        | parse -r '^(?<active>[^:]*):(?<signal>[^:]*):(?<security>[^:]*):(?<ssid>.*)$'
        | where ssid != ""
        | each {|n| {
            active: ($n.active == yes)
            ssid: $n.ssid
            signal: ($n.signal | into int)
            secure: ($n.security not-in ["" "--"])
            # wpa-eap (eduroam): asks for an identity next to the password
            enterprise: ($n.security =~ "802\\.1X")
            known: ($n.ssid in $known)
        } }
        | sort-by --reverse active signal
        | uniq-by ssid
        | to json -r
        | print
}
