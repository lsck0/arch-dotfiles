use std/assert
# before module.nu: a file imported after it parses its exec calls as module.nu's exec declaration
use scripts/offload.nu [OFFLOAD_ROLES OFFLOAD_ROLE_CLIENT OFFLOAD_ROLE_TARGET OFFLOAD_WORKER]
use scripts/worker.nu [ANSWER_DIR DEVICE GATE_DIR TRUST_DIR]
use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]
use ../../llm/ollama/scripts/ollama-ensure-models.nu [OLLAMA_PORT]
use ../../llm/vllm/mod.nu [VLLM_PORT]
use ../../llm/comfyui/scripts/comfy-gen.nu [COMFYUI_PORT]

export const meta = {
    deps: [base/ssh]
    inputs: [configs/base/boot/remote-unlock/services/tinysshd.conf]
}

export const options = {
    memory_cap_mib: {
        type: int?
        default: null
        doc: "MiB the offload jobs of one user may use together (offload.slice), a job's memoryMiB at most this; none: half the RAM"
        label: "Job memory cap (MiB)"
        min: 1024
    }
    cpus_cap: {
        type: int?
        default: null
        doc: "CPUs the offload jobs of one user may use together, a job's cpus at most this; none: half the cores"
        label: "Job CPU cap"
        min: 1
    }
}

const UNLOCK_CONF = path self ../../base/boot/remote-unlock/services/tinysshd.conf
const UNLOCK_PORT = '(?m)^Environment=SSHD_PORT=(?<port>\d+)\s*$'
const TMPFILES = "/etc/tmpfiles.d/offload.conf"
const PORT_MAX = 65535
const USER_UNITS = "/etc/systemd/user"
const ENFORCE = "offload-enforce.path"
const LABWORKER = "labworker"
const LAB_HOME = "/var/lib/labworker"
const LAB_DEVICE = "lab-builder"
const LAB_SYSUSERS = "/etc/sysusers.d/offload-labworker.conf"
const LAB_TMPFILES = "/etc/tmpfiles.d/offload-labworker.conf"
const LAB_AUTHORIZED = "/etc/ssh/offload_authorized_keys"
const LAB_SSHD = "/etc/ssh/sshd_config.d/20-offload.conf"
const LAB_MANAGER_CONF = "services/labworker-user.conf"
# under user@<uid>.service.d, a dir named by the uid sysusers picks, so a step resolves it once sysusers ran
const LAB_MANAGER_DROPIN = "50-offload-lab.conf"
# what one subuid range holds, a container's whole uid space
const SUBID_COUNT = 65536
# useradd's highest subuid, shadow's default
const SUB_UID_MAX = 600100000
# above SUB_UID_MAX, so useradd never hands this range to a login
const LAB_SUBIDS = "600200000-600265535"

# the loopback ports the llm sockets listen on, from the constants their units render with
def forwards-read []: nothing -> record {
    let forwards = {ollama: $OLLAMA_PORT, vllm: $VLLM_PORT, comfyui: $COMFYUI_PORT}
    let foreign = $forwards | values | where $it not-in 1..$PORT_MAX
    assert ($foreign | is-empty) $"offload: no tcp port is ($foreign)"
    assert equal ($forwards | values | uniq --repeated) [] $"offload: two services share a port in ($forwards | to nuon)"
    $forwards
}

export def packages [cfg: record]: nothing -> record {
    {pacman: (if $env.OFFLOAD? == $OFFLOAD_ROLE_TARGET { [podman crun] } else { [] })}
}

# The target's login half of the worker: the idle gate, the consent questions, the enforcement in this manager.
def target-session []: nothing -> list<any> {
    let values = {DOTFILES: $env.DOTFILES}
    assert ($values.DOTFILES | str starts-with "/") $"target-session: the units would run ($values.DOTFILES)/... relative"

    [
        (unit-file services/offload-gate.service --values $values --enable --now)
        (unit-file services/offload-consent.service --values $values)
        (unit-file services/offload-consent.path --enable --now)
        (if ($USER_UNITS | path join $ENFORCE | path exists) { unit-enable $ENFORCE --now })
    ]
}

# The platform fact offload names the role: the target runs the work, a client sends it there; no fact, no command.
export def link [cfg: record] {
    let role = $env.OFFLOAD? | default ""
    if $role == "" { return [] }

    if $role not-in $OFFLOAD_ROLES {
        error make {msg: $"offload: platform fact offload is '($role)', not one of ($OFFLOAD_ROLES | str join ', ')"}
    }

    let ssh = $cfg.deps."base/ssh"

    if $role == $OFFLOAD_ROLE_CLIENT and $ssh.wake_host == null {
        error make {msg: "offload: a client needs the target's address in base/ssh.wake_host"}
    }

    let homelab = platform-has homelab

    let unlock = open --raw $UNLOCK_CONF | parse --regex $UNLOCK_PORT
    assert equal ($unlock | length) 1 $"offload: ($UNLOCK_CONF) sets SSHD_PORT ($unlock | length) times"
    let config = {
        role: $role
        host: $ssh.wake_host
        port: $ssh.port
        knock: $ssh.knock
        router: (if $homelab { $ssh.wake_router })
        router_tunnel: (if $homelab { $ssh.wake_router_tunnel })
        forwards: (forwards-read)
        unlock_port: ($unlock.0.port | into int)
    }

    let user = $env.USER? | default (^id -un | str trim)
    assert ($user != "") "offload: linger for a user without a name"

    [
        (file-text (xdg config offload config.nuon) ($config | to nuon --indent 4) --generated)
        (link-commands scripts/offload.nu)
        # the target's user manager outlives the last login, so a job keeps running after a logout
        (if $role != $OFFLOAD_ROLE_CLIENT {
            let lingers = $"/var/lib/systemd/linger/($user)" | path exists
            exec offload-linger [loginctl enable-linger] --done=$lingers --undo [loginctl disable-linger]
        })
        (if $role == $OFFLOAD_ROLE_TARGET { target-session })
    ]
}

# offload.tmpfiles plus a per-member acl: a lingering login started before the group existed lacks it until its manager restarts
const GROUP_DIRS = [/run/offload/gate /run/offload/answers /var/lib/offload/trust]

def group-acls []: nothing -> string {
    let made = open --raw config/offload.tmpfiles | lines | parse --regex '^d (?<dir>\S+) ' | get dir
    let missing = $GROUP_DIRS | where $it not-in $made
    assert ($missing | is-empty) $"group-acls: offload.tmpfiles never makes ($missing)"
    assert equal ($GROUP_DIRS | sort) ([$GATE_DIR $ANSWER_DIR $TRUST_DIR] | sort) "group-acls: not the dirs the worker's desktop half writes"
    group-members wheel | each {|user| $GROUP_DIRS | each {|dir| $"a+ ($dir) - - - - u:($user):rwx\n" } } | flatten
    | str join
}

const KIB_PER_MIB = 1024

# In MiB.
def memory-half []: nothing -> int {
    let half = open /proc/meminfo | parse --regex '(?m)^MemTotal:\s+(?<kb>\d+) kB' | get 0.kb | into int | $in // $KIB_PER_MIB // 2
    assert ($half >= $options.memory_cap_mib.min) $"memory-half: ($half) MiB is under the option's own minimum"
    $half
}

def subids-done []: nothing -> bool {
    let range = $LAB_SUBIDS | split row "-" | into int
    let start = $range.0
    assert ($start > $SUB_UID_MAX) $"subids-done: useradd may hand ($start) to a login"
    assert equal ($range.1 - $start + 1) $SUBID_COUNT $"subids-done: ($LAB_SUBIDS) is not one whole range"
    ["/etc/subuid" "/etc/subgid"] | all {|f|
        ($f | path exists) and (open --raw $f | lines | any { $in | str starts-with $"($LABWORKER):($start):" })
    }
}

# The lab's builder as its own locked-down device, labworker; declared only once the lab published its key.
def labworker [builder: record, setup: list<string>]: nothing -> list<any> {
    assert ($LAB_DEVICE =~ $DEVICE) $"labworker: the worker refuses the device ($LAB_DEVICE)"
    # both stand inside the authorized_keys line, where a quote or a newline would end the restrictions
    assert ($builder.ip =~ '^[0-9a-fA-F.:/,]+$') $"labworker: lab.json's builder.ip is ($builder.ip)"
    assert ($builder.key =~ '^[A-Za-z0-9@.-]+ [A-Za-z0-9+/=]+( [^\n]*)?$') $"labworker: lab.json's builder.key is ($builder.key)"
    let entry = $"/usr/bin/nu --no-config-file ($OFFLOAD_WORKER) serve ($LAB_DEVICE)"
    let key = $"restrict,from=\"($builder.ip)\",command=\"($entry)\" ($builder.key)\n"
    let linger = $"/var/lib/systemd/linger/($LABWORKER)"
    let manager = [systemctl --user -M $"($LABWORKER)@"]

    [
        (file-text $LAB_SYSUSERS $"u ($LABWORKER) - \"offload lab worker\" ($LAB_HOME) /usr/bin/sh\n" --then $setup)
        (file-copy config/labworker.tmpfiles $LAB_TMPFILES --then $setup)
        # sshd's UsePAM is on (openssh's 99-archlinux.conf), so the key logs in to sysusers' locked ("!") account
        (file-text $LAB_AUTHORIZED $key)
        # sysusers gives the user a group of its own name
        (polkit-rules config/49-offload-labworker.rules --values {GROUP: $LABWORKER})
        (step sshd-dropin --key (open --raw config/labworker-sshd.conf | hash sha256)
            --undo [sh -c $"rm -f ($LAB_SSHD) && systemctl try-reload-or-restart sshd.service"])
        (exec $"offload labworker subids ($LAB_SUBIDS)"
            [usermod --add-subuids $LAB_SUBIDS --add-subgids $LAB_SUBIDS $LABWORKER] --done=(subids-done)
            --undo [usermod --del-subuids $LAB_SUBIDS --del-subgids $LAB_SUBIDS $LABWORKER] --requires $LAB_HOME)
        (exec "offload labworker linger" [loginctl enable-linger $LABWORKER] --done=($linger | path exists)
            --undo [loginctl disable-linger $LABWORKER] --requires $LAB_HOME)
        # linger starts the manager without waiting for it; starting its unit blocks until its bus is up
        (exec "offload labworker enforce"
            [sh -c $"systemctl start user@$\(id -u ($LABWORKER)\).service && exec \"$@\"" sh ...$manager enable --now $ENFORCE]
            --creates ($LAB_HOME | path join .config systemd user default.target.wants $ENFORCE)
            --undo [...$manager disable --now $ENFORCE] --requires $linger)
        # takes effect on the manager's next start (boot); a restart would kill a running job. --creates under the uid as
        # planned: a deleted drop-in, or labworker made again under a new uid, runs it again (no user yet: it waits)
        (step labworker-manager-dropin --key (open --raw $LAB_MANAGER_CONF | hash sha256) --requires $LAB_HOME
            --creates (labworker-dropin-path)
            --undo [sh -c $"rm -f \"/etc/systemd/system/user@$\(id -u ($LABWORKER)\).service.d/($LAB_MANAGER_DROPIN)\" && systemctl daemon-reload"])
    ]
}

# The target's worker: shared state, caps, the worker's entry, per-user slice and enforcement; labworker with a lab key.
export def system [cfg: record] {
    if $env.OFFLOAD? != $OFFLOAD_ROLE_TARGET { return [] }
    let memory = $cfg.memory_cap_mib | default (memory-half)
    let cpus = $cfg.cpus_cap | default ([((^nproc | into int) // 2) 1] | math max)
    let builder = if (platform-has homelab) { $HOMELAB.builder? }
    let lab = $builder != null and $builder.key? != null
    let setup = [sh -c $"systemd-sysusers && systemd-tmpfiles --create ($TMPFILES)(if $lab { $' ($LAB_TMPFILES)' } else { '' })"]
    let tmpfiles = open --raw config/offload.tmpfiles
    assert ($tmpfiles | str ends-with "\n") "offload: the acls would join offload.tmpfiles' last line"
    let enforce = open --raw services/offload-enforce.service
    assert ($enforce | str contains $"($OFFLOAD_WORKER) enforce") $"offload: offload-enforce.service does not run ($OFFLOAD_WORKER)"
    assert ($cpus >= 1) $"offload: a slice of ($cpus) CPUs runs nothing"

    [
        (group-admins offload)
        (file-text $TMPFILES ($tmpfiles + (group-acls)) --then $setup)
        (file-text /etc/offload/limits.nuon ({memoryMiB: $memory, cpus: $cpus} | to nuon))
        (file-copy scripts/worker.nu $OFFLOAD_WORKER)
        (file-render services/offload.slice ($USER_UNITS | path join offload.slice) {MEMORY: $memory, CPU_QUOTA: ($cpus * 100)})
        (files-into $USER_UNITS services/offload-enforce.path services/offload-enforce.service)
        (if $lab { labworker $builder $setup })
    ]
}

# labworker's manager drop-in under its current uid; before the user exists a path that never does, so the step waits
def labworker-dropin-path []: nothing -> path {
    assert ($LAB_MANAGER_DROPIN | str ends-with ".conf") $"offload: systemd reads no drop-in named ($LAB_MANAGER_DROPIN)"
    let uid = try { ^id -u $LABWORKER | str trim } catch { "unknown" }
    $"/etc/systemd/system/user@($uid).service.d/($LAB_MANAGER_DROPIN)"
}

# Installs labworker's manager drop-in under its uid's user@ unit.
export def labworker-manager-dropin []: nothing -> nothing {
    let dropin = labworker-dropin-path
    assert ($dropin =~ '/user@\d+\.service\.d/') $"labworker-manager-dropin: ($dropin) is under no uid"
    open --raw $LAB_MANAGER_CONF | ^install -Dm644 /dev/stdin $dropin
    ^systemctl daemon-reload
}

# Installs the labworker sshd drop-in beside base/ssh's, kept only when sshd accepts the whole config.
export def sshd-dropin []: nothing -> nothing {
    let config = open --raw config/labworker-sshd.conf
    assert ($config | str contains $"Match User ($LABWORKER)\n") $"sshd-dropin: labworker-sshd.conf does not confine ($LABWORKER)"
    assert ($config | str contains $"AuthorizedKeysFile ($LAB_AUTHORIZED)\n") $"sshd-dropin: sshd would not read ($LAB_AUTHORIZED)"
    assert ($LAB_SSHD | str ends-with ".conf") $"sshd-dropin: sshd includes no ($LAB_SSHD)"
    let before = if ($LAB_SSHD | path exists) { open --raw $LAB_SSHD }
    $config | ^install -Dm644 /dev/stdin $LAB_SSHD

    if (^sshd -t | complete).exit_code != 0 {
        if $before == null { rm $LAB_SSHD } else { $before | save --force $LAB_SSHD }
        error make {msg: "offload: sshd rejects 20-offload.conf, kept the previous config"}
    }

    ^systemctl try-reload-or-restart sshd.service
}
