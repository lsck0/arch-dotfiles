#!/usr/bin/env -S setpriv --pdeathsig TERM nu --no-config-file
# The drives widget's lsblk list and udisksctl actions; a refusal prints only udisks' reason on stderr.

use std/assert

const LSBLK_COLUMNS = "NAME,PATH,TYPE,RM,HOTPLUG,SIZE,LABEL,FSTYPE,MOUNTPOINTS,FSUSED,FSSIZE,MODEL,VENDOR,TRAN,RO"
const DRIVE_TYPES = [disk rom]
const VERBS = [mount unmount lock unlock power-off]
const LOCKED_FSTYPE = "crypto_LUKS"
# udisksctl wraps a refusal in its own prefixes: "Error mounting /dev/sdb1: GDBus.Error:org.freedesktop...: <reason>"
const ERROR_PREFIXES = ['^Error [a-z ]+ \S+: ' '^GDBus\.Error:[\w.]+: ']

def lsblk-load [...devices: string]: nothing -> record {
    assert ($devices | all { str starts-with "/dev/" }) $"lsblk-load: ($devices | to nuon) are no devices"
    let tree = ^lsblk -J -b -o $LSBLK_COLUMNS ...$devices | from json
    assert ("blockdevices" in $tree) $"lsblk-load: no blockdevices in ($tree | columns | to nuon)"
    assert (($devices | is-empty) or ($tree.blockdevices | length) == ($devices | length)) $"lsblk-load: asked for ($devices | to nuon)"
    $tree
}

def node-mountpoint [node: record]: nothing -> string {
    let mountpoint = $node.mountpoints? | default [] | compact | get 0? | default ""
    assert ($mountpoint =~ '^(/.*|\[SWAP\])?$') $"node-mountpoint: ($node.path) on '($mountpoint)'"
    $mountpoint
}

def nodes-flatten [node: record]: nothing -> list<record> {
    let nodes = [$node] | append ($node.children? | default [] | each {|child| nodes-flatten $child } | flatten)
    assert ($nodes.0.path == $node.path) $"nodes-flatten: ($nodes.0.path) before its parent ($node.path), eject locks in reverse"
    $nodes
}

# every filesystem node under a drive, outermost first; an open LUKS container is replaced by its contents
def volumes-from [node: record]: nothing -> list<record> {
    let children = $node.children? | default []
    let inner = $children | each {|child| volumes-from $child } | flatten
    if $node.fstype == null or ($node.fstype == $LOCKED_FSTYPE and ($children | is-not-empty)) { return $inner }
    let mountpoint = node-mountpoint $node
    assert ($node.fstype != $LOCKED_FSTYPE or $mountpoint == "") $"volumes-from: ($node.path) is locked and mounted on ($mountpoint)"
    assert (($node.size | describe) == int) $"volumes-from: ($node.path) of ($node.size | to nuon), want bytes"
    assert (($node.ro | describe) == bool) $"volumes-from: ($node.path) read only: ($node.ro | to nuon)"
    assert ($node.name != "") $"volumes-from: ($node.path) has no name"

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
    let drives = $tree.blockdevices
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
    assert ($drives | all {|d| $d.path | str starts-with "/dev/" }) $"drives-from: ($drives | get path | to nuon) are no devices"
    assert ($drives | all {|d| $d.name != "" }) $"drives-from: a drive without a name: ($drives | get path | to nuon)"
    assert ($drives | all {|d| ($d.sizeBytes | describe) == int }) $"drives-from: a size that is no byte count: ($drives | get sizeBytes | to nuon)"
    assert (($drives | get path | uniq | length) == ($drives | length)) $"drives-from: a drive twice: ($drives | get path | to nuon)"
    $drives
}

export def error-from [stderr: string]: nothing -> string {
    assert ($ERROR_PREFIXES | all { str starts-with "^" }) "error-from: a prefix that could cut into the reason"
    mut text = $stderr | str trim

    loop {
        let stripped = $ERROR_PREFIXES | reduce --fold $text {|prefix, acc| $acc | str replace -r $prefix "" }
        if $stripped == $text { break }
        assert (($stripped | str length) < ($text | str length)) $"error-from: no progress on ($text)"
        $text = $stripped
    }

    $text
}

# input: udisksctl's stdin, unlock's passphrase as its key file
def udisks-run [verb: string, device: string, args: list<string> = []]: any -> nothing {
    let input = $in
    assert ($verb in $VERBS) $"udisks-run: no verb ($verb)"
    assert ($verb == unlock or ($args | is-empty)) $"udisks-run: ($verb) with ($args | to nuon)"
    assert ($device =~ '^/dev/\S+$') $"udisks-run: ($device) is no device"
    assert (($verb == unlock) == ("/dev/stdin" in $args)) $"udisks-run: ($verb) with ($args | to nuon), the passphrase comes by stdin alone"
    let run = $input | ^udisksctl $verb -b $device ...$args | complete
    if $run.exit_code != 0 {
        print --stderr (error-from $run.stderr)
        exit 1
    }
}

def main [] {}

def "main list" [] {
    let line = drives-from (lsblk-load) | to json -r
    assert (($line | lines | length) == 1) $"list: the widget reads one line, got ($line)"
    print $line
}

def "main mount" [device: string] { udisks-run mount $device }

def "main unmount" [device: string] { udisks-run unmount $device }

# the passphrase is stdin's first line, never an argument other processes could read; udisks asks polkit
def "main unlock" [device: string] {
    # read by an external: a script's main gets no $in without nu's --stdin
    let passphrase = ^head -n 1 | lines | get 0? | default ""
    assert (not ($passphrase | str contains "\n")) "unlock: the passphrase ends at its line"
    $passphrase | udisks-run unlock $device [--key-file /dev/stdin]
}

# unmounts every mounted volume of the drive, innermost first, locks the open LUKS containers, then powers it off
def "main eject" [drive: string] {
    assert ($drive =~ '^/dev/[^/]+$') $"eject: ($drive) is no drive"
    let tree = lsblk-load $drive
    assert ($tree.blockdevices.0.path == $drive) $"eject: asked for ($drive), got ($tree.blockdevices.0.path)"
    assert ($tree.blockdevices.0.type in $DRIVE_TYPES) $"eject: ($drive) is a ($tree.blockdevices.0.type), not a whole drive"
    let nodes = $tree.blockdevices | each {|d| nodes-flatten $d } | flatten
    let mounted = drives-from $tree | get 0?.volumes | default [] | where mountpoint != "" | reverse
    let foreign = $mounted | get path | where $it not-in $nodes.path
    assert ($foreign | is-empty) $"eject: would unmount another drive's ($foreign | to nuon)"
    for volume in $mounted { udisks-run unmount $volume.path }
    let open_containers = $nodes | where {|n| $n.fstype == $LOCKED_FSTYPE and ($n.children? | default [] | is-not-empty) } | reverse
    let locked = $open_containers | get path
    assert (($locked | uniq | length) == ($locked | length)) $"eject: a container twice: ($locked | to nuon)"
    for container in $open_containers { udisks-run lock $container.path }

    udisks-run power-off $drive
}
