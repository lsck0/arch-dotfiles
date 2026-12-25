use module.nu *
use std/assert

export const meta = {packages: {pacman: [polkit]}}

const HELPER = "/usr/local/bin/toggle-root"
const ACTION = "dev.lsck0.toggles.root"
const POLICY = "dev.lsck0.toggles.policy"
const RULES = "49-toggles.rules"
# the helper's stamp of an authenticated lowering, and how long the rule lets the next one pass on it
const APPROVAL_DIR = "/run/toggle-auth"
const APPROVAL_MINUTES = 5
const REAPPLY_UNIT = "toggles-reapply.service"

export def link [cfg: record] {
    let unit = open --raw $"services/($REAPPLY_UNIT)"
    assert ($unit | str contains "@DOTFILES@") "toggles: the unit reapplies from another checkout than this one"
    unit-file $"services/($REAPPLY_UNIT)" --values {DOTFILES: $env.DOTFILES} --enable
}

export def system [cfg: record] {
    let names = {ACTION: $ACTION, HELPER: $HELPER, APPROVAL_DIR: $APPROVAL_DIR, APPROVAL_MINUTES: $APPROVAL_MINUTES}
    let declared = [
        (file-render scripts/toggle-root.nu $HELPER $names --mode 755)
        (file-render $"config/($POLICY)" ("/usr/share/polkit-1/actions" | path join $POLICY) $names)
        (polkit-rules $"config/($RULES)" --values $names)
    ]
    # as root, an unfilled @APPROVAL_DIR@ would be a directory of that name
    let unfilled = $declared | where { $in.content =~ '@[A-Z_]+@' } | get target
    assert equal $unfilled [] "toggles: a placeholder without a value"
    let policy = $declared | where target ends-with $POLICY | get 0.content
    assert ($policy | str contains $"id=\"($ACTION)\"") $"toggles: the policy does not declare ($ACTION)"
    assert ($policy | str contains $HELPER) $"toggles: the policy is not for ($HELPER)"
    $declared
}
