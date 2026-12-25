#!/usr/bin/env -S setpriv --pdeathsig TERM nu --no-config-file

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join ../../../scripts/lib/shell.nu) [xdg-path]

# a desktop's draw at the wall: cpu and gpu plus the rest of the board, through the psu
const OVERHEAD_W = 40
const PSU_EFFICIENCY = 0.9
const FIRST_SAMPLE = 300ms
# base/hardware's root unit: the cpu package's draw in whole watts, energy_uj itself stays root-only
const CPU_WATTS = "/run/powercap/watts"
const DMI_DEVICE = "/devices/virtual/dmi/id"
const CPU_TEMP_DRIVERS = [k10temp coretemp zenpower]
const CPU_TEMP_LABEL = '^(Tctl|Tdie|Package.*|CPU Temperature)$'
const CPU_FREQ = "/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq"
const GPU_CLASSES = '^\S+ (0300|0302): '
const TOP_COUNT = 2
# fields 1, 2, 14, 15 and 24 of /proc/<pid>/stat; rss is in pages
const PROC_STAT = '(?m)^(?<pid>\d+) \((?<name>.*)\) \S+(?: \S+){10} (?<utime>\d+) (?<stime>\d+)(?: \S+){8} (?<rss>\d+) '
const GPU_TEMP_LABEL = "edge"
const MS_PER_HOUR = 3_600_000
const UW_PER_W = 1_000_000
const KIB_PER_GIB = 1048576
const PAGE_KIB = 4
const BYTES_PER_MIB = 1048576
# TASK_COMM_LEN 16 less its NUL: a comm this long is likely cut
const COMM_LENGTH_MAX = 15

# Unreadable or absent reads as missing: a throw here respawns the script forever.
def line-read [path?: string]: nothing -> string {
    if $path == null { return "" }
    assert ($path | str starts-with "/") $"line-read: ($path) is not absolute, it would read as missing"
    try { open --raw $path | lines | get 0? | default "" } catch { "" }
}

def int-read [path?: string]: nothing -> int {
    line-read $path | default -e "0" | into int
}

def number-or-null [value: string, divisor: number]: nothing -> any {
    assert ($divisor > 0) $"number-or-null: divided by ($divisor)"
    if $value =~ '^[0-9]+$' { ($value | into int) / $divisor }
}

def round-or-null [precision: int]: any -> any {
    let value = $in
    assert ($precision in 0..4) $"round-or-null: ($precision) digits"
    if $value != null { $value | math round -p $precision }
}

def meminfo-kib [key: string]: nothing -> int {
    assert ($key =~ '^\w+$') $"meminfo-kib: key ($key) is a pattern"
    open --raw /proc/meminfo | parse -r ('(?m)^' + $key + ':\s+(?<kb>\d+) kB') | get 0?.kb | default "0" | into int
}

# user nice system idle iowait irq softirq steal; guest and guest_nice are already folded into user and nice.
def stat-read []: nothing -> list<int> {
    let ticks = open --raw /proc/stat | lines | first | split row -r '\s+' | slice 1..8 | into int
    assert (($ticks | length) == 8) $"stat-read: ($ticks | length) fields, main reads idle and iowait by place"
    assert ($ticks.3 > 0) $"stat-read: never idle since boot, the fields have moved: ($ticks | to nuon)"
    $ticks
}

# The kernel cuts comm at COMM_LENGTH_MAX; argv[0]'s basename gives the whole name when it is the same program.
def proc-name-full [pid: string, comm: string]: nothing -> string {
    assert ($pid =~ '^\d+$') $"proc-name-full: pid ($pid)"
    if ($comm | str length) < $COMM_LENGTH_MAX { return $comm }
    let argv0 = try { open --raw $"/proc/($pid)/cmdline" | split row (char nul) | first | path basename } catch { "" }
    if ($argv0 | str starts-with $comm) { $argv0 } else { $comm }
}

def top-by-name []: table -> list {
    let top = group-by name | items {|name, rows| {name: $name, pct: ($rows.pct | math sum)} }
        | sort-by pct -r | first $TOP_COUNT | update pct { math round -p 1 }
    assert (($top | length) <= $TOP_COUNT) $"top-by-name: ($top | length) rows, the panel holds ($TOP_COUNT)"
    assert ($top | all {|p| $p.pct >= 0 }) $"top-by-name: a negative share: ($top | to nuon)"
    $top
}

# One cat reads every stat (9ms vs 45 for nu's glob and open); it skips pids gone since the glob, exit code ignored.
def proc-ticks []: nothing -> table {
    let self = $nu.pid | into string
    let procs = ^sh -c 'exec cat /proc/[0-9]*/stat 2>/dev/null' | complete | get stdout | parse -r $PROC_STAT
        | where pid != $self
        | into int utime stime rss | insert ticks {|p| $p.utime + $p.stime } | select pid name ticks rss
    assert ($procs | is-not-empty) "proc-ticks: no process read, PROC_STAT matches nothing"
    assert ($self not-in $procs.pid) "proc-ticks: the sampler counts itself"
    $procs
}

# A share of one core since the last sample, like top; ps %cpu is the lifetime average.
def top-cpu [now: table, before: table, dt_ms: number, tck: int]: nothing -> list {
    assert ($tck > 0) $"top-cpu: ($tck) ticks a second"
    if $dt_ms <= 0 { return [] }
    assert ("ticks" in ($before | columns) or ($before | is-empty)) $"top-cpu: the last sample holds ($before | columns | to nuon)"
    # the idle majority is dropped before the per-row closure
    $now | join --left $before pid | where ticks > ($it.ticks_? | default 0) | each {|p|
        {pid: $p.pid, name: (proc-name-full $p.pid $p.name), pct: (($p.ticks - ($p.ticks_? | default 0)) * 100_000 / $tck / $dt_ms)}
    } | top-by-name
}

# Resident memory from the same /proc/<pid>/stat walk as top-cpu, so a tick reads /proc once. A full name only splits
# its comm's group, so groups resolve largest first until none left can outrank the TOP_COUNT-th resolved one.
def top-mem [procs: table, total_kib: int]: nothing -> list {
    if $total_kib <= 0 { return [] }
    let groups = $procs | where rss > 0 | group-by name | items {|name, rows| {rows: $rows, rss: ($rows.rss | math sum)} }
        | sort-by rss -r
    assert (($groups | get rss) == ($groups | get rss | sort --reverse)) "top-mem: groups out of order, the search would stop too early"
    mut named = []

    for group in $groups {
        let bar = $named | get -o ($TOP_COUNT - 1) | get -o rss | default 0
        if ($named | length) >= $TOP_COUNT and $bar >= $group.rss { break }
        $named = $named ++ ($group.rows | each {|p| {name: (proc-name-full $p.pid $p.name), rss: $p.rss} })
            | group-by name | items {|name, rows| {name: $name, rss: ($rows.rss | math sum)} } | sort-by rss -r
    }

    let rss_all = $groups | get rss | append 0 | math sum
    assert (($named | get rss | append 0 | math sum) <= $rss_all) $"top-mem: a process counted twice, ($rss_all) pages in all"
    $named | each {|p| {name: $p.name, pct: ($p.rss * $PAGE_KIB * 100 / $total_kib)} } | top-by-name
}

def vram-mb [device: string, kind: string]: nothing -> any {
    assert ($kind in [used total]) $"vram-mb: no counter ($kind)"
    number-or-null (line-read $"($device)/mem_info_vram_($kind)") $BYTES_PER_MIB | if $in != null { math round }
}

def hardware-detect []: nothing -> record {
    let gpu = ^lspci -mm | lines | where $it =~ 'VGA compatible controller|3D controller' | get 0? | default "" | split row '"'
    let gpu_vendor_raw = $gpu | get 3? | default unknown
    # match the drm card by pci address, card numbering is not stable
    let gpu_pci = ^lspci -Dn | lines | where $it =~ $GPU_CLASSES | get 0? | default "" | split row " " | first
    assert ($gpu_pci == "" or $gpu_pci =~ '^[0-9a-f]{4,}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]$') $"hardware-detect: pci address ($gpu_pci)"
    let gpu_card = glob /sys/class/drm/card[0-9]* | sort | where {|c|
        let device = $"($c)/device"
        $gpu_pci != "" and ($device | path exists) and ($device | path expand | str ends-with $gpu_pci)
    } | get 0?
    let gpu_vendor = match $gpu_vendor_raw {
        $v if $v =~ Intel => "intel"
        $v if $v =~ 'AMD|ATI|Advanced Micro' => "amd"
        $v if $v =~ NVIDIA => "nvidia"
        _ => "unknown"
    }
    let amdgpu_hwmon = if $gpu_vendor == amd {
        glob $"($gpu_card)/device/hwmon/hwmon*" | sort | where { line-read $"($in)/name" | $in == amdgpu } | get 0?
    }
    let gpu_temp = if $amdgpu_hwmon == null { null } else {
        glob $"($amdgpu_hwmon)/temp*_label" | sort | where { line-read $in | $in == $GPU_TEMP_LABEL }
            | each { str replace -r '_label$' '_input' } | where { path exists } | get 0?
    }
    let cpu_temp = glob /sys/class/hwmon/hwmon* | sort | where { line-read $"($in)/name" | $in in $CPU_TEMP_DRIVERS } | each {|h|
        glob $"($h)/temp*_label" | sort | where { line-read $in | $in =~ $CPU_TEMP_LABEL }
            | each { str replace -r '_label$' '_input' } | append $"($h)/temp1_input"
    } | flatten | where { path exists } | get 0?

    # udev's dmi_memory_id import (70-memory.rules) is readable without root, unlike dmidecode
    let dmi = ^udevadm info --query=property $"--path=($DMI_DEVICE)" | complete | get stdout | lines | parse 'MEMORY_DEVICE_{slot}_{key}={value}'
    let field = {|key| $dmi | where key == $key }
    let populated = do $field SIZE | where ($it.value | into int) > 0 | get slot
    let banks = do $field BANK_LOCATOR | where slot in $populated
    let hardware = {
        static: {
            cpuName: (open /proc/cpuinfo | lines | where $it starts-with "model name" | get 0? | default ""
                | str replace -r '^[^:]*:' '' | str trim | default -e unknown)
            cpuCores: (^nproc | into int)
            gpuName: ($gpu | get 5? | default unknown)
            gpuVendor: $gpu_vendor
            memType: (do $field TYPE | where value != Unknown | get value.0? | default "")
            memSpeedMts: (do $field CONFIGURED_SPEED_MTS | where ($it.value | into int) > 0 | get value.0? | default 0 | into int)
            memChannels: (if ($banks | length) == ($populated | length) { $banks | get value | uniq | length } else { $populated | length })
        }
        gpu_card: $gpu_card
        gpu_power: (if $amdgpu_hwmon == null { null } else {
            [power1_average power1_input] | each { [$amdgpu_hwmon $in] | path join } | where { $in | path exists } | get 0?
        })
        cpu_temp: $cpu_temp
        gpu_temp: $gpu_temp
        mem_total_kb: (meminfo-kib MemTotal)
    }
    assert ($hardware.static.cpuCores > 0) $"hardware-detect: ($hardware.static.cpuCores) cores"
    assert ($hardware.mem_total_kb > 0) "hardware-detect: no memory, every share would divide by 0"
    let channels = $hardware.static.memChannels
    assert ($channels <= ($populated | length)) $"hardware-detect: ($channels) channels on ($populated | length) modules"
    $hardware
}

# --top adds the top processes by cpu and memory, the costliest part of a tick: only the open panel shows them
# screen: the bar's screen; each System widget integrates the draw into its own file, a shared one would count it N times
def main [interval_s: number = 5, --top, --screen: string = ""] {
    assert ($interval_s > 0) $"system-stats: an interval of ($interval_s)s never sleeps"
    assert (not ($screen | str contains "/")) $"system-stats: screen ($screen) names a file"
    assert ($PSU_EFFICIENCY > 0) "system-stats: a psu that delivers nothing"
    assert ($PSU_EFFICIENCY <= 1) $"system-stats: a psu that delivers ($PSU_EFFICIENCY) of its draw"
    let hw = hardware-detect
    let amd = $hw.static.gpuVendor == amd
    let device = $"($hw.gpu_card)/device"
    let rc6_path = $"($hw.gpu_card)/gt/gt0/rc6_residency_ms"
    let has_rc6 = (line-read $rc6_path) != ""
    let energy_file = xdg-path runtime $"quickshell-energy-wh(if $screen == '' { '' } else { $'-($screen)' })"
    assert (($energy_file | path dirname | path type) == dir) $"system-stats: no runtime dir for ($energy_file)"

    let tck = ^getconf CLK_TCK | into int
    assert ($tck > 0) $"system-stats: ($tck) ticks a second"
    assert ($FIRST_SAMPLE / 1sec * $tck > 1) $"system-stats: the first sample ($FIRST_SAMPLE) is under one tick"
    let batteries = glob /sys/class/power_supply/BAT*
    mut prev = {
        stat: (stat-read), rc6: (int-read $rc6_path), procs: (if $top { proc-ticks } else { [] }), time: (date now)
    }
    mut temp_c = 0
    mut delay = $FIRST_SAMPLE

    loop {
        sleep $delay
        $delay = $interval_s * 1sec

        let stat = stat-read
        let procs = if $top { proc-ticks } else { [] }
        let time = date now
        let dt_ms = ($time - $prev.time) / 1ms
        let rc6 = if $amd { $prev.rc6 } else { int-read $rc6_path }
        let temp_raw = line-read $hw.cpu_temp
        if $temp_raw =~ '^-?[0-9]+$' { $temp_c = ($temp_raw | into int) // 1000 }

        let total = ($stat | math sum) - ($prev.stat | math sum)
        # idle and iowait, like top
        let idle = ($stat.3 + $stat.4) - ($prev.stat.3 + $prev.stat.4)
        let gpu_pct = if $amd {
            number-or-null (line-read $"($device)/gpu_busy_percent") 1
        } else if $has_rc6 and $dt_ms > 0 {
            100 - ($rc6 - $prev.rc6) * 100 / $dt_ms | [$in 0] | math max | [$in 100] | math min
        }
        let gpu_freq = if $amd {
            try { open --raw $"($device)/pp_dpm_sclk" } catch { "" } | parse -r '(?<mhz>\d+)Mhz \*' | get mhz.0? | default 0 | into int
        } else { int-read $"($hw.gpu_card)/gt_act_freq_mhz" }
        let gpu_w = if $amd { number-or-null (line-read $hw.gpu_power) $UW_PER_W }
        let gpu_temp_c = number-or-null (line-read $hw.gpu_temp) 1000 | if $in != null { math round }
        let cpu_w = number-or-null (line-read $CPU_WATTS) 1
        # a laptop on battery reports its real draw; on ac it has no psu or desktop board, so cpu and gpu alone
        let battery_w = $batteries
            | where { (line-read ($in | path join status)) == "Discharging" }
            | each { number-or-null (line-read ($in | path join power_now)) $UW_PER_W } | compact | get --optional 0
        let power_w = if $battery_w != null {
            $battery_w
        } else if $cpu_w != null or $gpu_w != null {
            let parts = ($cpu_w | default 0) + ($gpu_w | default 0)
            if ($batteries | is-not-empty) { $parts } else { ($parts + $OVERHEAD_W) / $PSU_EFFICIENCY }
        }

        let energy_wh = (line-read $energy_file | default -e "0" | into float) + ($power_w | default 0) * $dt_ms / $MS_PER_HOUR
        if $power_w != null { $"($energy_wh | math round -p 4)\n" | save -f $energy_file }
        let vram_used_mb = if $amd { vram-mb $device used }
        let vram_total_mb = if $amd { vram-mb $device total }
        let mem_available_kb = meminfo-kib MemAvailable
        assert ($mem_available_kb <= $hw.mem_total_kb) $"system-stats: ($mem_available_kb) of ($hw.mem_total_kb) KiB available"

        $hw.static | merge {
            cpu: (if $total > 0 { ($total - $idle) * 100 / $total } else { 0 } | math round)
            freqMhz: ((int-read $CPU_FREQ) // 1000)
            tempC: $temp_c
            memUsedGb: (($hw.mem_total_kb - $mem_available_kb) / $KIB_PER_GIB | math round -p 2)
            memTotalGb: ($hw.mem_total_kb / $KIB_PER_GIB | math round -p 2)
            gpuPct: ($gpu_pct | if $in != null { math round })
            gpuFreqMhz: $gpu_freq
            gpuTempC: $gpu_temp_c
            powerW: ($power_w | round-or-null 1)
            cpuPowerW: ($cpu_w | round-or-null 1)
            gpuPowerW: ($gpu_w | round-or-null 1)
            energyKwh: ($energy_wh / 1000 | math round -p 4)
            vramUsedMb: $vram_used_mb
            vramTotalMb: $vram_total_mb
            top: (if $top { {cpu: (top-cpu $procs $prev.procs $dt_ms $tck), mem: (top-mem $procs $hw.mem_total_kb)} })
        } | to json -r | print

        $prev = {stat: $stat, rc6: $rc6, procs: $procs, time: $time}
    }
}
