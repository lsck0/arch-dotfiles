#!/usr/bin/env -S nu --no-config-file
# The 802.1X half of the network panel's network-wifi.nu: which login server, ca and outer identity a realm gets, that
# a saved profile takes them over, and that the password stays off argv. nmcli is a stub, /etc/NetworkManager a fake and
# /run empty, so no bus reaches the real NetworkManager.

use std/assert
use checks.nu [check checks-exit stubs-save]

const SCRIPT = path self config/plugins/bar/widgets/network-wifi.nu
const CA_SOURCE = path self ../../base/networkmanager/config/gwdg-eduroam-ca.pem
const CA = "/etc/NetworkManager/certs/gwdg-eduroam-ca.pem"
const BUNDLE = "/etc/ssl/certs/ca-certificates.crt"
const PASSWORD = "password-of-the-test"
const UUID = "00000000-0000-0000-0000-000000000001"
const NMCLI = '
echo "$*" >> "$WORLD/calls"
case "$*" in
  "-g TYPE,UUID connection show") [ -f "$WORLD/saved" ] && echo "802-11-wireless:@UUID@" ;;
  "--escape no -g 802-11-wireless.ssid connection show uuid "*) echo eduroam ;;
  "connection add "*) echo "Connection (@UUID@) successfully added." ;;
  "connection modify uuid "*) ;;
  "connection up uuid "*) cat > "$WORLD/secret" ;;
  *) echo "nmcli stub: unhandled $*" >&2; exit 64 ;;
esac'

# Joins eduroam as identity in a world of its own: the exit code, the setting words nmcli got and the secret's stdin.
def join [root: path, identity: string, --saved, --bare]: nothing -> record {
    assert ($root | str starts-with "/") $"join: ($root) is relative"
    let w = ^mktemp -d ($root | path join world.XXXXXX) | str trim
    let nm = $w | path join nm
    ^mkdir -p ($nm | path join certs)
    if not $bare { ^cp $CA_SOURCE ($nm | path join certs) }
    if $saved { touch ($w | path join saved) }
    stubs-save ($w | path join bin) {nmcli: ($NMCLI | str replace --all "@UUID@" $UUID)} --shebang "#!/bin/sh"

    let r = $"($PASSWORD)\n($identity)\n" | (^bwrap --dev-bind / / --tmpfs /run --bind $nm /etc/NetworkManager --unshare-net --die-with-parent
        --setenv PATH $"($w | path join bin):/usr/bin" --setenv WORLD $w
        nu --no-config-file --stdin $SCRIPT connect -- eduroam) | complete
    let log = $w | path join calls
    let calls = if ($log | path exists) { open --raw $log | lines } else { [] }
    assert ($calls | all { $in !~ $PASSWORD }) "join: the password reached argv, every local user could read it"

    let set = $calls | where $it =~ '^connection (add|modify)' | get --optional 0 | default ""
    let word = {|key| $set | split row " " | skip until {|word| $word == $"802-1x.($key)" } | get --optional 1 }
    {
        code: $r.exit_code
        verb: ($set | split row " " | get --optional 1)
        login: [(do $word ca-cert) (do $word domain-suffix-match) (do $word anonymous-identity)]
        identity: (do $word identity)
        secret: (if ($w | path join secret | path exists) { open --raw ($w | path join secret) })
    }
}

def main []: nothing -> nothing {
    assert ($CA_SOURCE | path exists) "base/networkmanager ships no ca for the gwdg's login"
    let root = ^mktemp -d | str trim
    let gwdg = {|realm| [$CA "eduroam.gwdg.de" $"wifi@($realm)"] }
    let rows = try {
        let student = join $root "a.b@stud.uni-goettingen.de"
        let saved = join $root "a.b@uni-goettingen.de" --saved
        [
            (check "a student joins" 0 $student.code)
            (check "a student's login" (do $gwdg "uni-goettingen.de") $student.login)
            (check "the identity stays as typed" "a.b@stud.uni-goettingen.de" $student.identity)
            (check "the password goes over stdin" $"802-1x.password:($PASSWORD)\n" $student.secret)
            (check "a saved profile is corrected" [modify (do $gwdg "uni-goettingen.de")] [$saved.verb $saved.login])
            (check "the gwdg's login" (do $gwdg "gwdg.de") (join $root "a@GWDG.de").login)
            (check "another realm" [$BUNDLE "example.org" "anonymous@example.org"] (join $root "a@example.org").login)
            # a suffix without its dot is another owner's domain
            (check "a lookalike realm" [$BUNDLE "notgwdg.de" "anonymous@notgwdg.de"] (join $root "a@notgwdg.de").login)
            (check "no realm is refused" [1 null] (join $root "a" | [$in.code $in.secret]))
            (check "no ca is refused" [1 null] (join $root "a@gwdg.de" --bare | [$in.code $in.secret]))
        ]
    } catch {|e| ^rm -rf $root; error make {msg: ($e.rendered? | default $e.msg)} }
    ^rm -rf $root
    checks-exit network-wifi $rows
}
