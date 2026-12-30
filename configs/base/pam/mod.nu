use std/assert
use module.nu *
use system.nu [ENTRY]
use ../fprintd/mod.nu [validity-sensor-ids]

export const meta = {packages: {pacman: [pam-u2f pamtester sudo]}, volatile: true}

export const options = {
    fido_origin: {
        type: string
        # base/yubikey enrolls every key for this origin (it reads this option), so one mapping works on every machine
        default: "pam://lsck0"
        doc: "FIDO2 origin and appid every enrolled key's mapping was made for (pamu2fcfg -o)"
        label: "U2F origin"
    }
}

const U2F_MODULE = "/usr/lib/security/pam_u2f.so"
const FPRINT_MODULE = "/usr/lib/security/pam_fprintd.so"
const FAILLOCK_PACNEW = "/etc/security/faillock.conf.pacnew"
const POLKIT_VENDOR = "/usr/lib/pam.d/polkit-1"
const SUDO = "/etc/pam.d/sudo"
const SYSTEM_AUTH = "/etc/pam.d/system-auth"
# pambase's lines for systemd-homed, each a D-Bus activation of org.freedesktop.home1 that fails where homed is off
const HOMED_LINE = 'pam_systemd_home[.]so'
const SYSTEM_POLICY = "dev.lsck0.dotfiles.system.policy"
const POLKIT_ACTIONS = "/usr/share/polkit-1/actions"
const FPRINT_LINE = "auth       sufficient pam_fprintd.so"
# PAM_TTY is "" without a terminal: no factor, so an agent's shell cannot raise an unseen touch or pipe a password
const TTY_LINE = "auth       requisite  pam_succeed_if.so quiet_success tty =~ ?*"
const HUMAN_UIDS = 1000..59999
const PASSWD = "/etc/passwd"
const NO_LOGIN_SHELL = '(nologin|false)$'
const SYSTEM_AUTH_INCLUDE = '^auth\s.*include.*system-auth'
const AUTH_ANY = '^-?auth\s'
const SUDOERS_DROPINS = [05-timestamp 10-wheel]

# u2f against /etc/u2f_mappings, touch only; no nouserok: a user without a key falls through to the password.
export def u2f-line [origin: string]: nothing -> string {
    # a second word is an option of its own, and nouserok would let a login without a key through
    if $origin !~ '^[^\s\[\]]+$' { error make {msg: $"pam: fido_origin ($origin | to nuon) is not one word"} }
    let options = $"cue pinverification=0 authfile=/etc/u2f_mappings origin=($origin) appid=($origin)"
    $"auth       sufficient pam_u2f.so ($options)"
}

# Inserts line before the first line matching before, by default the first system-auth include.
def auth-insert [lines: list<string>, line: string, before: string = $SYSTEM_AUTH_INCLUDE]: nothing -> list<string> {
    assert ($line =~ $AUTH_ANY) $"auth-insert: ($line) is no auth rule"
    assert ($line !~ "\n") $"auth-insert: more than one rule in ($line | to nuon)"
    let at = $lines | enumerate | where {|l| $l.item =~ $before } | get --optional 0.index
    if $at == null { $lines } else { ($lines | first $at) ++ [$line] ++ ($lines | skip $at) }
}

export def system [cfg: record] {
    # sudo skips a drop-in with a dot in its name, or a trailing tilde
    assert ($SUDOERS_DROPINS | all { $in !~ '[.~]' }) $"pam: sudo ignores one of ($SUDOERS_DROPINS | str join ' ')"
    let tally = open --raw config/faillock.conf
    assert ($tally =~ '(?m)^deny = [1-9]\d*$') "pam: faillock.conf never locks a guesser out"
    assert ($tally =~ '(?m)^unlock_time = [1-9]\d*$') "pam: faillock.conf locks a login for good"
    let lock = open --raw config/quickshell-lock
    assert ($lock =~ '(?m)^auth\s+include\s+system-auth$') "pam: the lock screen takes no password, a lost key locks me out"

    let sudoers = $SUDOERS_DROPINS | each {|dropin| sudoers-dropin $"config/($dropin)" $dropin }

    # WSLg is graphical too, so dot's root-runner can pick pkexec there
    let entry = $SYSTEM_REPO | path join $ENTRY
    let policy = file-render $"config/($SYSTEM_POLICY)" ($POLKIT_ACTIONS | path join $SYSTEM_POLICY) {ENTRY: $entry}

    if $env.FORM_FACTOR? == "wsl" { return [$sudoers $policy] }

    let line = u2f-line $cfg.fido_origin
    let u2f = $U2F_MODULE | path exists
    let homed = (^systemctl is-enabled systemd-homed.service | complete | get stdout | str trim) == "enabled"
    let fprint = has-fprint

    [
        $sudoers
        $policy
        # copies, pam follows no symlinks
        (file-copy config/quickshell-lock /etc/pam.d/quickshell-lock)
        (file-render config/quickshell-lock-u2f /etc/pam.d/quickshell-lock-u2f {ORIGIN: $cfg.fido_origin})
        # the lock screen offers the finger only where this service exists
        (if $fprint { file-copy config/quickshell-lock-fprint /etc/pam.d/quickshell-lock-fprint })
        (file-copy config/faillock.conf /etc/security/faillock.conf)
        (step faillock-pacnew ($FAILLOCK_PACNEW | path exists | into string))
        (step sudo-stack ($u2f | into string) $line ($fprint | into string))
        (step system-auth-homed ($homed | into string))
        # pkexec takes the same factors as sudo: the key, then an enrolled finger, then the password
        (if $u2f and ($POLKIT_VENDOR | path exists) {
            let vendor = open --raw $POLKIT_VENDOR | lines
            let with_u2f = auth-insert $vendor $line
            let lines = if $fprint { auth-insert $with_u2f $FPRINT_LINE } else { $with_u2f }
            let own = [$line $FPRINT_LINE]
            assert equal ($lines | where $it not-in $own) ($vendor | where $it not-in $own) "pam: a rule of polkit's own stack is gone"
            file-text /etc/pam.d/polkit-1 ($lines | to text)
        })
    ]
}

# Drops the stock file pacman leaves beside mine: every setting is declared in config/, there is nothing to merge.
export def faillock-pacnew [found: string]: nothing -> nothing {
    assert ($found in ["true" "false"]) $"faillock-pacnew: found is ($found)"
    assert ($FAILLOCK_PACNEW | str ends-with ".pacnew") $"faillock-pacnew: ($FAILLOCK_PACNEW) is a live file"
    if $found == "true" { rm --force $FAILLOCK_PACNEW }
}

# The names of the human logins in passwd text: a uid in HUMAN_UIDS and a shell that logs in.
export def passwd-human-logins [passwd: string]: nothing -> list<string> {
    assert ($passwd !~ '^/\S*$') $"passwd-human-logins: a path instead of the file's text: ($passwd)"
    assert (0 not-in $HUMAN_UIDS) "passwd-human-logins: root would count as a human"
    $passwd | lines | where $it != "" | split column ":" name x uid gid gecos home shell
    | where {|u| ($u.uid | into int) in $HUMAN_UIDS and $u.shell !~ $NO_LOGIN_SHELL } | get name
}

# The human logins of this machine; desktop/ly seeds its greeter from the same list.
export def human-logins []: nothing -> list<string> {
    passwd-human-logins (open --raw $PASSWD)
}

# Whether pam_fprintd can take a finger: a validity sensor, or a login with one enrolled.
def has-fprint []: nothing -> bool {
    if not ($FPRINT_MODULE | path exists) { return false }
    if (unit-installed python3-validity.service) and (validity-sensor-ids | is-not-empty) { return true }
    if not (command-exists fprintd-list) { return false }

    human-logins | any {|name| ^fprintd-list $name | complete | get stdout | str contains "Fingerprints for user" }
}

# Drops homed's lines while homed is off (each a failing home1 activation); enabling homed restores the backup.
export def system-auth-homed [homed: string]: nothing -> nothing {
    assert ($homed in ["true" "false"]) $"system-auth-homed: ($homed) is no bool, it reads as off"
    let backup = $"($SYSTEM_AUTH).pre-homed.bak"

    if $homed == "true" {
        if ($backup | path exists) { ^mv -f $backup $SYSTEM_AUTH }
        return
    }

    if not ($SYSTEM_AUTH | path exists) { return }
    let before = open --raw $SYSTEM_AUTH | lines
    let after = system-auth-lines $before

    if $after == $before {
        if ($before | any { $in =~ $HOMED_LINE }) {
            print $"note: pam: a jump in ($SYSTEM_AUTH) crosses a homed line, left as it is"
        }
        return
    }

    let others = $before | where not ($it =~ $HOMED_LINE)
    assert equal $after $others $"system-auth-homed: ($SYSTEM_AUTH) would lose more than homed's lines"
    if not ($others | any { $in =~ '^auth\s' }) { error make {msg: $"pam: ($SYSTEM_AUTH) has no auth rule but homed's, left as it is"} }

    if not ($backup | path exists) { ^cp -a $SYSTEM_AUTH $backup }
    $after | to text | save --force $SYSTEM_AUTH
}

# system-auth without homed's lines, unchanged when a success=n jump crosses one: it could then skip the password.
export def system-auth-lines [before: list<string>]: nothing -> list<string> {
    assert ($before | all { $in !~ "\n" }) "system-auth-lines: the text is not split, a rule below the first is not seen"
    let rules = $before | enumerate | where {|l| $l.item =~ '^-?[a-z]+\s' } | each {|l|
        let jump = $l.item | parse --regex 'success=(?<n>\d+)' | get --optional 0.n
        let type = $l.item | parse --regex '^-?(?<t>[a-z]+)' | get 0.t
        {at: $l.index, type: $type, homed: ($l.item =~ $HOMED_LINE), jump: $jump}
    }

    let crossed = $rules | where {|r| not $r.homed and $r.jump != null } | any {|r|
        $rules | where {|o| $o.type == $r.type and $o.at > $r.at } | first ($r.jump | into int) | any { $in.homed }
    }

    if $crossed { $before } else { $before | where not ($it =~ $HOMED_LINE) }
}

# The terminal gate first, then the yubikey line, so a changed one also drops the fprintd line, reinserted under it.
export def sudo-stack [u2f: string, line: string, fprint: string]: nothing -> nothing {
    assert ($u2f in ["true" "false"]) $"sudo-stack: u2f is ($u2f), which reads as no key"
    assert ($fprint in ["true" "false"]) $"sudo-stack: fprint is ($fprint), which reads as no finger"
    assert ($line =~ '^auth\s+sufficient\s+pam_u2f[.]so\s') $"sudo-stack: ($line) is not the key's rule"
    # without a mapping it reports success, sudo without any factor
    assert ($line !~ 'nouserok') "sudo-stack: a login without a key would pass"
    if not ($SUDO | path exists) { return }

    let before = open --raw $SUDO | lines
    let after = sudo-lines $before ($u2f == "true") $line ($fprint == "true")
    if $after == $before or not ($after | any { $in =~ system-auth }) { return }

    preserve-once $SUDO
    $after | to text | save --force $SUDO
}

# sudo's stack: terminal gate, u2f line, fprintd line where a finger can be taken, then the system-auth include.
export def sudo-lines [before: list<string>, u2f: bool, line: string, fprint: bool]: nothing -> list<string> {
    let with_u2f = if not $u2f { $before | where not ($it =~ 'pam_u2f[.]so') } else if $line in $before { $before } else {
        auth-insert ($before | where not ($it =~ 'pam_(u2f|fprintd)[.]so')) $line
    }

    let after = if $fprint and $FPRINT_LINE not-in $with_u2f {
        auth-insert ($with_u2f | where not ($it =~ 'pam_fprintd[.]so')) $FPRINT_LINE
    } else if not $fprint {
        $with_u2f | where not ($it =~ '^auth\s+sufficient\s+pam_fprintd\.so')
    } else { $with_u2f }

    let stack = auth-insert ($after | where $it != $TTY_LINE) $TTY_LINE $AUTH_ANY
    let auth = $stack | where $it =~ $AUTH_ANY
    assert (($auth | is-empty) or ($auth | first) == $TTY_LINE) $"sudo-lines: a factor ahead of the terminal gate: ($auth | first)"
    let others = {|lines: list<string>| $lines | where $it !~ 'pam_(u2f|fprintd)[.]so' and $it != $TTY_LINE }
    assert equal (do $others $stack) (do $others $before) "sudo-lines: a rule that is none of the factors changed"
    $stack
}
