# dot's ledger: one '<kind> <name>' line per unit, package, migration or marker it recorded.

use log.nu *
use state.nu [dir-create state-dir save-atomic recorded-outputs]
use preserve.nu [tty-confirm]
use converge.nu [unit-states UNREADABLE]

export const PACKAGES_DENY = [
    '^(base|base-devel|linux.*|.*-firmware|.*-ucode|binutils|sbctl|cryptsetup|btrfs-progs|mkinitcpio|systemd.*'
    '|networkmanager|sudo|pacman|git|gnupg|yay|nix|nushell|libfido2|openssh|age|age-plugin-yubikey|git-crypt|pcsclite|zsh)$'
] | str join
const UNIT_NAME = '[A-Za-z0-9][A-Za-z0-9:_.-]*(@[A-Za-z0-9:_.-]*)?\.(service|socket|timer|path|mount|automount|target)'
# ledger kind: a declared name [lsck0] lacked, as "<name> <when this machine first asked for it>"
export const LEDGER_AWAITED = "awaited"
export const LSCK0_DB = "/var/lib/pacman/sync/lsck0.db"

export def ledger-file []: nothing -> path {
    state-dir | path join ledger
}

# The ledger's lines; a last line without a newline was cut off, so it is dropped (warned once), not read short.
def ledger-lines []: nothing -> list<string> {
    let file = ledger-file
    if not ($file | path exists) { return [] }
    let raw = open --raw $file | into binary | decode utf-8
    if ($raw | is-empty) or ($raw | str ends-with "\n") { return ($raw | lines) }
    let cut = $raw | lines | last
    let warning = $"($file): its last line '($cut)' is cut off, ignored"
    let run = $env.DOT_RUN_FILE? | default ""

    if $run == "" or not ($run | path exists) or not (open --raw $run | str contains ($warning | to json --raw)) { log-warn $warning }

    $raw | lines | drop
}

# The names of kind in the ledger, sorted.
export def ledger-get [kind: string]: nothing -> list<string> {
    ledger-lines | where ($it | str starts-with $"($kind) ") | each { str substring (($kind | str length) + 1).. } | sort
}

export def ledger-set [kind: string, names: list<string>]: nothing -> nothing {
    let file = ledger-file
    dir-create ($file | path dirname)
    let kept = ledger-lines | where not ($it | str starts-with $"($kind) ")
    $kept | append ($names | where $it != "" | each { $"($kind) ($in)" }) | uniq | sort | to text | save-atomic $file
}

# dropped: recorded, installed, undeclared; by_hand: installed, neither recorded nor declared; keep spares both.
export def ledger-diff [owned: list<string>, declared: list<string>, installed: list<string>, keep: list<string> = []]: nothing -> record {
    {
        dropped: ($owned | where {|n| $n in $installed and $n not-in $declared and $n not-in $keep })
        by_hand: ($installed | where {|n| $n not-in $owned and $n not-in $declared and $n not-in $keep })
    }
}

# Removes recorded, undeclared names of kind after a yes; --offer-by-hand also asks for by-hand ones, even with yes.
export def ledger-remove [
    kind: string
    declared: list<string>
    installed: list<string>
    keep: list<string>
    yes: bool
    remove: closure
    --offer-by-hand
    --incomplete
]: nothing -> nothing {
    # an incomplete run removes nothing but still records what it installed, so undeclaring it later counts as dropped
    if $incomplete { ledger-set $kind (ledger-get $kind | append ($declared | where $it in $installed)); return }

    let diff = ledger-diff (ledger-get $kind) $declared $installed $keep
    let dropped = if ($diff.dropped | is-not-empty) and ($yes or (tty-confirm $"ledger: remove ($kind) ($diff.dropped | str join ' ')?")) {
        $diff.dropped
    } else {
        []
    }

    let by_hand = if ($diff.by_hand | is-empty) { [] } else if not $offer_by_hand {
        log-info $"($kind) installed by hand, not managed: ($diff.by_hand | str join ' ')"
        []
    } else {
        print $"($kind), installed by hand, declared by no module: ($diff.by_hand | str join ' ')"
        if (tty-confirm $"remove these ($diff.by_hand | length)? \(($kind)_keep in the platform spares them\)") { $diff.by_hand } else { [] }
    }

    let removing = $dropped ++ $by_hand

    let removed = ($removing | is-not-empty) and (try {
        do $remove $removing
        true
    } catch {|e|
        fail $"ledger: removing ($kind) ($removing | str join ' '): ($e.msg)"
        false
    })

    ledger-set $kind ($declared | where $it in $installed | append ($diff.dropped | where {|n| not $removed or $n not-in $removing }))
}

# Disables dropped units after a yes; declared also counts units records hold enabled, for names built at eval.
export def ledger-units [repo: path, modules: table, scope: string]: nothing -> record {
    let paths = $modules.dir | append ($repo | path join scripts) | where ($it | path exists)
    let spelled = ^grep -rhoIE $UNIT_NAME --exclude=*.log -- ...$paths | lines
    let recorded = recorded-outputs $modules.id | where kind == unit and state? == enabled | get target
    let declared = $spelled | append $recorded | uniq
    let owned_before = ledger-get unit | where ($it | str starts-with $"($scope) ") | each { str substring (($scope | str length) + 1).. }
    let names = $declared | append $owned_before | uniq | sort
    let states = unit-states $scope $names

    # no answer is not "not enabled": the ledger would forget every unit it owns
    if $UNREADABLE in $states {
        log-warn $"ledger: systemctl --($scope) is-enabled gave no state, the units stay as recorded"
        return {owned: $owned_before, dropped: [], by_hand: []}
    }

    let enabled = $names | zip $states | where $it.1 == "enabled" | each { $in.0 }
    let dropped = $enabled | where $it not-in $declared
    let disable = ($dropped | is-not-empty) and (tty-confirm $"ledger: disable ($dropped | str join ' ')?")

    if $disable { ^systemctl $"--($scope)" disable --now ...$dropped }
    let left = if $disable { [] } else { $dropped }
    let owned = $enabled | where $it in $declared | append $left
    ledger-set unit ($owned | each { $"($scope) ($in)" } | append (ledger-get unit | where not ($it | str starts-with $"($scope) ")))

    let by_hand = ^systemctl $"--($scope)" list-unit-files --state=enabled --no-legend | lines
        | parse --regex '^(?<unit>\S+)\s+(?<state>\S+)\s+(?<preset>\S+)' | where preset != enabled and unit not-in $owned | get unit

    {owned: $owned, dropped: $left, by_hand: $by_hand}
}

# Installed packages the declared names and groups resolve to.
export def packages-resolve [declared: list<string>]: nothing -> list<string> {
    # pacman -Q without targets lists every installed package
    if ($declared | is-empty) { return [] }

    ^pacman -Qq ...$declared | complete | get stdout | lines
        | append (^pacman -Qqg ...$declared | complete | get stdout | lines | each { split row " " | last })
        | uniq
}

# Explicitly installed packages and orphaned dependencies that no module declares, keep lists or PACKAGES_DENY spares.
export def packages-convergence [declared: list<string>, keep: list<string>]: nothing -> record {
    # at once: the orphans alone take a second on 3400 packages (-tt: not even optionally required)
    let queries = [
        {|| packages-resolve $declared }
        {|| ^pacman -Qqe | lines }
        {|| ^pacman -Qdttq | complete | get stdout | lines }
    ]
    let answers = $queries | par-each --keep-order {|query| {names: (do $query)} } | get names
    let resolved = $answers.0
    let explicit = $answers.1
    # nothing resolved is no evidence: every explicit package would read as removable (ledger-packages refuses too)
    if ($resolved | is-empty) { return {declared: 0, explicit: ($explicit | length), remove: [], resolved: []} }
    # an orphan, a dependency an upgrade stopped requiring, is nobody's, and no removal would reach it
    let extra = $explicit ++ $answers.2 | where $it not-in $resolved and $it not-in $keep and not ($it =~ $PACKAGES_DENY)
    {declared: ($resolved | length), explicit: ($explicit | length), remove: $extra, resolved: $resolved}
}

# Removes what of remove is orphaned once marked as deps (resolved explicit, so -s keeps them); returns the rest.
export def packages-orphans-remove [resolved: list<string>, remove: list<string>]: nothing -> list<string> {
    if ($resolved | is-not-empty) { ^pacman -D --asexplicit ...$resolved out> /dev/null }
    ^pacman -D --asdeps ...$remove out> /dev/null
    let orphans = ^pacman -Qdttq | complete | get stdout | lines | where $it in $remove
    if ($orphans | is-not-empty) { ^pacman -Rns --noconfirm ...$orphans }

    $remove | where $it not-in $orphans
}

# Removes recorded packages no module declares after a yes; one another package needs stays as a dependency.
export def ledger-packages [declared: list<string>, yes: bool]: nothing -> nothing {
    let resolved = packages-resolve $declared | sort
    if ($resolved | is-empty) { error make {msg: $"none of the ($declared | length) declared packages is installed, refusing"} }
    let installed = ^pacman -Qq | lines
    let dropped = (ledger-diff (ledger-get pkg) $resolved $installed).dropped | where not ($it =~ $PACKAGES_DENY)
    let removing = ($dropped | is-not-empty) and ($yes or (tty-confirm $"ledger: remove ($dropped | str join ' ')?"))

    if $removing { packages-orphans-remove $resolved $dropped | ignore }
    let owned = $resolved ++ (if $removing { [] } else { $dropped })
    ledger-set pkg $owned
    # what the bootstrap's pacstrap installs (PACKAGES_DENY) is no one's by hand
    let by_hand = ^pacman -Qqe | lines | where $it not-in $owned and not ($it =~ $PACKAGES_DENY)
    if ($by_hand | is-not-empty) { log-info $"installed by hand, not managed: ($by_hand | str join ' ')" }
}

# The awaited names first asked for after [lsck0]'s database was built; built null means nothing waits.
export def awaited-names [recorded: list<string>, built: any]: nothing -> list<string> {
    $recorded | parse "{name} {asked}" | where {|r| $built != null and $built < ($r.asked | into datetime) } | get name
}

# When [lsck0]'s database was last synced, null without one.
export def lsck0-built []: nothing -> any {
    if ($LSCK0_DB | path exists) { ls $LSCK0_DB | get 0.modified }
}

# The packages only [lsck0]'s next build can bring: awaited names first asked for after its database was built.
export def mirror-awaits []: nothing -> list<string> {
    awaited-names (with-env {DOT_LAYER: system} { ledger-get $LEDGER_AWAITED }) (lsck0-built)
}
