#!/usr/bin/env -S setpriv --pdeathsig TERM nu --no-config-file
# Every device this one talks to: KDE Connect's reachable paired ones (its D-Bus API, never starting it) and the
# Syncthing peers with the folders each shares; one JSON record.

const SERVICE = "org.kde.kdeconnect"
const DAEMON_PATH = "/modules/kdeconnect"
const DAEMON_INTERFACE = "org.kde.kdeconnect.daemon"
const DEVICES_PATH = "/modules/kdeconnect/devices"
const DEVICE_INTERFACE = "org.kde.kdeconnect.device"
const PHONE_TYPE = "phone"
# syncthing's short device id: its first block, what its own gui shows
const SYNCTHING_ID_LENGTH = 7
# connectivity_report's strength while the phone has no cellular signal to report
const SIGNAL_NONE = -1
# the panel's actions, each the plugin it needs
const ACTION_PLUGINS = {
    ring: kdeconnect_findmyphone
    ping: kdeconnect_ping
    share: kdeconnect_share
    clipboard: kdeconnect_clipboard
    browse: kdeconnect_sftp
}

# busctl's short JSON lines, each one's data; a call's data is the list of its outputs. Empty when the call fails.
def busctl-data [...args: string]: nothing -> list<any> {
    let out = ^busctl --user --auto-start=no --json=short ...$args | complete
    if $out.exit_code != 0 { return [] }
    $out.stdout | lines | each { from json | get data }
}

def properties-get [path: string, interface: string, ...names: string]: nothing -> record {
    let values = busctl-data get-property $SERVICE $path $interface ...$names
    if ($values | length) != ($names | length) { return {} }
    $names | zip $values | into record
}

def method-call [path: string, interface: string, method: string, ...args: string]: nothing -> any {
    busctl-data call $SERVICE $path $interface $method ...$args | get 0?.0?
}

# The paired, reachable devices phones first: the bar shows the first one's battery.
export def devices-order [devices: list<record>]: nothing -> list<record> {
    ($devices | where type == $PHONE_TYPE) ++ ($devices | where type != $PHONE_TYPE)
}

# The widget's record from the device and its plugins' D-Bus properties; a plugin not loaded gives an empty record.
export def status-from [
    device: record<id: string, name: string, type: string>
    plugins: list<string>
    battery: record
    connectivity: record
    mounted: bool
]: nothing -> record {
    let has_battery = ($battery.hasBattery? | default false)
    let strength = ($connectivity.cellularNetworkStrength? | default $SIGNAL_NONE)
    {
        available: true
        id: $device.id
        name: $device.name
        type: $device.type
        battery: (if $has_battery { $battery.charge } else { null })
        charging: ($has_battery and ($battery.isCharging? | default false))
        signal: (if $strength > $SIGNAL_NONE { $strength } else { null })
        network: ($connectivity.cellularNetworkType? | default "")
        mounted: $mounted
        actions: ($ACTION_PLUGINS | transpose action plugin | each {|a| {$a.action: ($a.plugin in $plugins)} } | into record)
    }
}

# The panel's syncthing record from `cli show connections` and `cli config dump-json`; this device left out.
export def syncthing-from [connections: record, config: record, own_id: string]: nothing -> record {
    let peers = $config.devices | where deviceID != $own_id
    let devices = $peers | each {|d|
        let c = $connections | get --optional $d.deviceID | default {}
        {
            id: ($d.deviceID | str substring 0..<$SYNCTHING_ID_LENGTH)
            name: $d.name
            connected: ($c.connected? | default false)
            paused: ($d.paused or ($c.paused? | default false))
            address: ($c.address? | default "")
            local: ($c.isLocal? | default false)
            since: (if ($c.connected? | default false) { $c.startedAt } else { "" })
            in: ($c.inBytesTotal? | default 0)
            out: ($c.outBytesTotal? | default 0)
        }
    }
    let names = $peers | each {|d| {$d.deviceID: $d.name} } | into record
    let folders = $config.folders | each {|f|
        {
            id: $f.id
            label: (if ($f.label | is-empty) { $f.id } else { $f.label })
            path: $f.path
            type: $f.type
            paused: $f.paused
            devices: ($f.devices.deviceID | where $it != $own_id | each {|id| $names | get --optional $id | default $id })
        }
    }
    {available: true, devices: $devices, folders: $folders}
}

def device-read [id: string]: nothing -> record {
    let path = $"($DEVICES_PATH)/($id)"
    {id: $id} | merge (properties-get $path $DEVICE_INTERFACE name type)
}

def kdeconnect-status [device: record<id: string, name: string, type: string>]: nothing -> record {
    let path = $"($DEVICES_PATH)/($device.id)"
    let plugins = method-call $path $DEVICE_INTERFACE loadedPlugins | default []
    let battery = if "kdeconnect_battery" in $plugins {
        properties-get $"($path)/battery" $"($DEVICE_INTERFACE).battery" charge isCharging hasBattery
    } else { {} }
    let connectivity = if "kdeconnect_connectivity_report" in $plugins {
        properties-get $"($path)/connectivity_report" $"($DEVICE_INTERFACE).connectivity_report" cellularNetworkStrength cellularNetworkType
    } else { {} }
    let mounted = "kdeconnect_sftp" in $plugins and (method-call $"($path)/sftp" $"($DEVICE_INTERFACE).sftp" isMounted | default false)
    status-from $device $plugins $battery $connectivity $mounted
}

# syncthing's own cli reads its api key; a stopped syncthing gives {available: false}
def syncthing-status []: nothing -> record {
    let system = ^syncthing cli show system | complete
    if $system.exit_code != 0 { return {available: false} }
    let connections = ^syncthing cli show connections | from json | get connections
    # devices and folders only: the dump also holds the gui's api key
    let config = ^syncthing cli config dump-json | from json | select devices folders
    syncthing-from $connections $config ($system.stdout | from json | get myID)
}

def main []: nothing -> nothing {
    let ids = method-call $DAEMON_PATH $DAEMON_INTERFACE devices bb "true" "true" | default []
    # read once: a device that drops between two reads would come back without its name and type
    let devices = $ids | each { device-read $in } | where name? != null and type? != null
    let kdeconnect = devices-order $devices | each { kdeconnect-status $in }
    let syncthing = if (which syncthing | is-empty) { {available: false} } else { syncthing-status }

    print ({kdeconnect: $kdeconnect, syncthing: $syncthing} | to json --raw)
}
