use std/assert
use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]

# wazuh-agent is the own pkgbuild at the manager's version: an agent never runs newer than its manager
export const meta = {
    secrets: [wazuh-enrollment-password]
    # the lab enrolls owners' desktops alone, and the package is on [lsck0] only
    owner_packages: {native: [wazuh-agent]}
}

const OSSEC = "/var/ossec"
const UNIT = "wazuh-agent.service"

def wanted []: nothing -> bool {
    assert ($HOMELAB.wazuh == null or $HOMELAB.wazuh.secret in $meta.secrets) "wazuh: root is never handed the enrollment password"
    $HOMELAB.wazuh != null and (sys host | get hostname) in $HOMELAB.push.desktops
}

export def system [cfg: record] {
    if not (wanted) or not ($OSSEC | path exists) { return [] }

    # the agent drops to its own user and cannot read what the unit does not hand over
    let handed = open --raw services/agent.conf
    for file in [ossec.conf authd.pass] {
        assert ($handed | str contains $"($OSSEC)/etc/($file)") $"wazuh: services/agent.conf leaves ($file) to root"
    }
    assert ($HOMELAB.wazuh.events != $HOMELAB.wazuh.enrollment) "wazuh: events and enrollment on one port"

    # the package's dir is the wazuh group's: a plan as the user sees neither the agent nor the password root wrote
    if not (is-admin) { return (root-decides $OSSEC) }
    if not ($OSSEC | path join bin wazuh-agentd | path exists) { return [] }

    let conf = $OSSEC | path join etc ossec.conf
    let pass = $OSSEC | path join etc authd.pass

    # a run with locked secrets is handed none: the password the last run wrote stays, so the agent is never undone
    let password = [(system-secret $HOMELAB.wazuh.secret) $pass] | where { path exists } | get --optional 0
    if $password == null { return [] }

    let host = sys host | get hostname
    assert ($host in $HOMELAB.push.desktops) $"wazuh: ($host) would enroll without being one of the lab's desktops"

    # services/agent.conf hands both to the wazuh group before every start; a change restarts a running agent
    let restart = unit-restart $UNIT --if-running

    [
        (file-text $pass (open --raw $password | str trim) --mode "640" --then $restart)
        (file-render config/ossec.conf $conf {
            MANAGER: $HOMELAB.wazuh.manager, EVENTS: $HOMELAB.wazuh.events, ENROLLMENT: $HOMELAB.wazuh.enrollment, HOST: $host
        } --mode "640" --then $restart)
        (dropin $UNIT services/agent.conf)
        (unit-enable $UNIT --now)
    ]
}
