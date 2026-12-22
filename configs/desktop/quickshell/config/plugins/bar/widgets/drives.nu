#!/usr/bin/env -S setpriv --pdeathsig TERM nu --no-config-file
# The drives widget's lsblk list and udisksctl actions; a refusal prints only udisks' reason on stderr.

const LSBLK_COLUMNS = "NAME,PATH,TYPE,RM,HOTPLUG,SIZE,LABEL,FSTYPE,MOUNTPOINTS,FSUSED,FSSIZE,MODEL,VENDOR,TRAN,RO"
const DRIVE_TYPES = [disk rom]
const LOCKED_FSTYPE = "crypto_LUKS"
# udisksctl wraps a refusal in its own prefixes: "Error mounting /dev/sdb1: GDBus.Error:org.freedesktop...: <reason>"
const ERROR_PREFIXES = ['^Error [a-z ]+ \S+: ' '^GDBus\.Error:[\w.]+: ']

def lsblk-load [...devices: string]: nothing -> record {
    ^lsblk -J -b -o $LSBLK_COLUMNS ...$devices | from json
}

def node-mountpoint [node: record]: nothing -> string {
    $node.mountpoints? | default [] | compact | get 0? | default ""
}

def nodes-flatten [node: record]: nothing -> list<record> {
    [$node] | append ($node.children? | default [] | each {|child| nodes-flatten $child } | flatten)
}

# every filesystem node under a drive, outermost first; an open LUKS container is replaced by its contents
def volumes-from [node: record]: nothing -> list<record> {
    let children = $node.children? | default []
    let inner = $children | each {|child| volumes-from $child } | flatten
    if $node.fstype == null or ($node.fstype == $LOCKED_FSTYPE and ($children | is-not-empty)) { return $inner }
    let mountpoint = node-mountpoint $node

    [{
        path: $node.path
        name: $node.name
        label: ($node.label | default "")
        fstype: $node.fstype
        sizeBytes: $node.size
        mountpoint: $mountpoint
        usedBytes: (if $mountpoint == "" { null } else { $node.fsused })
        fsSizeBytes: (if $mountpoint == "" { null } else { $node.fssize })
        locked: ($node.fstype == $LOCKED_FSTYPE)
        readOnly: $node.ro
    }] | append $inner
}

# the top-level drives of an lsblk tree that are removable or hot-pluggable and hold media
export def drives-from [tree: record]: nothing -> list<record> {
    $tree.blockdevices
    | where {|d| $d.type in $DRIVE_TYPES and ($d.rm or $d.hotplug) and $d.size > 0 }
    | each {|d|
        let model = [$d.vendor $d.model] | compact | each { str trim } | where $it != "" | str join " "
        {
            path: $d.path
            name: (if $model == "" { $d.name } else { $model })
            sizeBytes: $d.size
            transport: ($d.tran | default "")
            canPowerOff: ($d.type == disk)
            volumes: (volumes-from $d)
        }
    }
}

export def error-from [stderr: string]: nothing -> string {
    mut text = $stderr | str trim

    loop {
        let stripped = $ERROR_PREFIXES | reduce --fold $text {|prefix, acc| $acc | str replace -r $prefix "" }
        if $stripped == $text { break }
        $text = $stripped
    }

    $text
}

# input: udisksctl's stdin, unlock's passphrase as its key file
def udisks-run [verb: string, device: string, args: list<string> = []]: any -> nothing {
    let run = $in | ^udisksctl $verb -b $device ...$args | complete
    if $run.exit_code != 0 {
        print -e (error-from $run.stderr)
        exit 1
    }
}

def main [] {}

def "main list" [] {
    drives-from (lsblk-load) | to json -r | print
}

def "main mount" [device: string] { udisks-run mount $device }

def "main unmount" [device: string] { udisks-run unmount $device }

# the passphrase is stdin's first line, never an argument other processes could read; udisks asks polkit
def "main unlock" [device: string] {
    # read by an external: a script's main gets no $in without nu's --stdin
    let passphrase = ^head -n 1 | lines | get 0? | default ""
    $passphrase | udisks-run unlock $device [--key-file /dev/stdin]
}

# unmounts every mounted volume of the drive, innermost first, locks the open LUKS containers, then powers it off
def "main eject" [drive: string] {
    let tree = lsblk-load $drive
    let mounted = drives-from $tree | get 0?.volumes | default [] | where mountpoint != "" | reverse
    for volume in $mounted { udisks-run unmount $volume.path }
    let open_containers = $tree.blockdevices | each {|d| nodes-flatten $d } | flatten
        | where {|n| $n.fstype == $LOCKED_FSTYPE and ($n.children? | default [] | is-not-empty) }
        | reverse
    for container in $open_containers { udisks-run lock $container.path }

    udisks-run power-off $drive
}
