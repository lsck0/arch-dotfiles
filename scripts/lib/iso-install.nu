# The iso's second stage: answer file and lsck0.* params become BOOTSTRAP_* for the bootstrap.

use std/assert
use log.nu *
use proc.nu [succeeds]

const DOT = path self ../dot.nu
const QUESTIONS = path self bootstrap/questions.nuon
const ANSWERS_GLOB = "lsck0*.nuon"
const ANSWERS_EXAMPLE = "lsck0.example.nuon"
const ANSWERS_NONE = "none"
const ANSWERS_LABEL = "/dev/disk/by-label/LSCK0"
const BOOT_MEDIUM = "/run/archiso/bootmnt"
const STAGE_DIR = "/run/lsck0"
const ISO_GLOB = "archlinux-lsck0*.iso"
const ISO_SEARCH_DEPTH = 2
const CMDLINE_PARAM = '(?:^|\s)lsck0\.(?<key>[^\s=]+)=(?:"(?<quoted>[^"]*)"|(?<plain>\S*))'
const MEDIA_FSTYPES = [vfat exfat iso9660 udf ntfs ntfs3]
const FETCH_TIMEOUT_S = 5
const PASSWORD_ASK = "ask"
const PASSWORD_HASH = '^\$(1|2[aby]|5|6|y|gy|7)\$'
const LOG = "/tmp/lsck0-install.log"
const PLATFORM_DEFAULT = "custom"
# read by the stub alone (accepting an unsigned answers source), no answer
const STUB_PARAMS = [insecure]
const ANSWER_TYPES = [bool list<record> list<string> record string]
const KIND_TYPES = {
    text: string password: string flag: bool menu: string keymap: string profile: string platform: string
    groups: "list<string>" disk: string
}

# Answer-file keys from the questions: {type, env (the BOOTSTRAP_* it sets), keys (a record's own), password}.
def answers-spec [questions: record]: nothing -> record {
    let asked = $questions.questions | where {|e| $e.id? != null } | each {|e|
        {id: $e.id, type: ($KIND_TYPES | get $e.kind), env: $e.env, keys: null, password: ($e.kind == "password")}
    }

    let own = $questions.answers | each {|a| {id: $a.id, type: $a.type, env: ($a.env? | default ""), keys: $a.keys?, password: false} }
    let spec = $asked ++ $own | uniq-by id | each {|k| [$k.id ($k | reject id)] } | into record
    spec-check $questions $spec
    $spec
}

# What the parsing below relies on in the spec, checked before an answer is read.
def spec-check [questions: record, spec: record]: nothing -> nothing {
    let rows = $spec | items {|id, entry| {id: $id} | merge $entry }
    let envs = $rows | where env != "" | get env
    let nested = $rows | where type in [record list<record>]
    let platform = $questions.questions | where {|e| $e.id? == platform } | get 0

    assert ($rows | all {|r| $r.type in $ANSWER_TYPES }) $"spec-check: a type of ($rows.type | uniq | str join ' ') nothing checks"
    assert ($rows | all {|r| not ($r.id | str contains ".") }) "spec-check: a key with a dot, lsck0.a.b sets b within a"
    assert equal ($envs | uniq) $envs $"spec-check: two answers set ($envs | uniq --repeated | str join ' ')"
    assert ($envs | all { str starts-with "BOOTSTRAP_" }) $"spec-check: a variable of ($envs | str join ' ') is not BOOTSTRAP_*"
    assert ($nested | all {|r| $r.keys != null }) "spec-check: a record answer declares no keys, any would pass"
    assert ($rows | where type not-in [record list<record>] | all {|r| $r.keys == null }) "spec-check: keys on an answer that is no record"
    assert ($rows | where password | all {|r| $r.type == string }) "spec-check: a password that is no string"
    assert equal $spec.unattended.type bool "spec-check: iso-install-run branches on unattended"
    assert equal $spec.server.type bool "spec-check: answers-unused branches on server"
    assert ("ssid" in $spec.wifi.keys) "spec-check: a wifi network without an ssid"
    assert ("domain" in $spec.wifi.keys) "spec-check: an enterprise network could not name the server to trust"
    assert ("bundle" in $spec.source.keys) "spec-check: a source without its bundle"
    assert ("answers" not-in $spec) "spec-check: lsck0.answers names the answer file, it can be no answer"
    assert ($STUB_PARAMS | all {|p| $p not-in $spec }) $"spec-check: an answer named as one of the stub's ($STUB_PARAMS | str join ' ')"
    assert equal $platform.default $PLATFORM_DEFAULT (
        "spec-check: answers-unused takes another platform than the bootstrap for an absent answer")
    assert ($PASSWORD_ASK !~ $PASSWORD_HASH) $"spec-check: ($PASSWORD_ASK) would be refused as a crypt hash"
    let silent = $questions.questions | where {|e| $e.id? != null and ($e.env? | is-empty) } | get id
    assert ($silent | is-empty) $"spec-check: the answers ($silent | str join ' ') set no variable, the bootstrap would ask anyway"
}

def type-of [value: any]: nothing -> string {
    let t = $value | describe
    if ($t | str starts-with "record") { return record }

    if ($t | str starts-with "list") or ($t | str starts-with "table") {
        if ($value | all {|v| ($v | describe) == "string" }) { return "list<string>" }
        if ($value | all {|v| ($v | describe) | str starts-with "record" }) { return "list<record>" }
    }

    $t
}

def record-problems [r: record, spec: record, prefix: string]: nothing -> list<string> {
    assert ($prefix == "" or ($prefix | str ends-with ".")) $"record-problems: the prefix ($prefix) runs into the key"
    $r | items {|k, v|
        if $k not-in $spec {
            $"($prefix)($k): unknown key, one of ($spec | columns | str join ' ')"
        } else if (type-of $v) != ($spec | get $k) and not (($spec | get $k) == "list<string>" and ($v | is-empty)) {
            $"($prefix)($k): expected ($spec | get $k), got (type-of $v)"
        }
    } | compact
}

# Type errors in answers a against spec, plus missing wifi ssids and source bundles and crypt-hashed passwords.
def answers-problems [spec: record, a: record]: nothing -> list<string> {
    let top = record-problems $a ($spec | items {|k, v| [$k $v.type] } | into record) ""
    if ($top | is-not-empty) { return $top }

    let wifi = $a.wifi? | default [] | enumerate | each {|w|
        let p = record-problems $w.item $spec.wifi.keys $"wifi.($w.index)."
        if ($w.item.ssid? | is-empty) { $p | append $"wifi.($w.index).ssid: missing" } else { $p }
    } | flatten

    let source = if $a.source? == null { [] } else {
        let p = record-problems $a.source $spec.source.keys "source."
        if ($a.source.bundle? | is-empty) { $p | append "source.bundle: missing" } else { $p }
    }

    let hashed = $spec | items {|k, v| if $v.password { $k } } | compact | where {|k| ($a | get --optional $k | default "") =~ $PASSWORD_HASH }
        | each {|k| $"($k): a crypt hash, the bootstrap takes the password itself or \"ask\"" }

    $wifi ++ $source ++ $hashed
}

def cmdline-value [spec: record, key: string, raw: string]: nothing -> any {
    let leaf = $key | split row "." | last
    let type = if ($key | str starts-with "wifi.") {
        $spec.wifi.keys | get --optional $leaf
    } else if ($key | str starts-with "source.") {
        $spec.source.keys | get --optional $leaf
    } else {
        $spec | get --optional $key | get --optional type
    }

    match $type {
        "bool" => (match ($raw | str lowercase) { "1" | "true" | "yes" => true, "0" | "false" | "no" => false, _ => $raw })
        "list<string>" => ($raw | split row "," | where $it != "")
        _ => $raw
    }
}

# The lsck0.* kernel parameters: lsck0.answers=<url or path> and overrides, wifi.* setting the first network.
def answers-cmdline [spec: record, cmdline: string]: nothing -> record {
    $cmdline | parse --regex $CMDLINE_PARAM | reduce --fold {answers: null, overrides: {}} {|p, acc|
        let raw = if ($p.quoted | is-not-empty) { $p.quoted } else { $p.plain }
        if $p.key == "answers" { return ($acc | update answers $raw) }
        if $p.key in $STUB_PARAMS { return $acc }
        let path = if ($p.key | str starts-with "wifi.") { $p.key | str replace "wifi." "wifi.0." } else { $p.key }
        let cells = $path | split row "." | each {|c| if $c =~ '^\d+$' { $c | into int } else { $c } } | into cell-path
        let overrides = if ($p.key | str starts-with "wifi.") and ($acc.overrides.wifi? == null) {
            $acc.overrides | insert wifi [{}]
        } else {
            $acc.overrides
        }

        $acc | update overrides ($overrides | upsert $cells (cmdline-value $spec $p.key $raw))
    }
}

def answers-parse [text: string, origin: string]: nothing -> record {
    let a = try { $text | from nuon } catch {|e| error make {msg: $"($origin): not nuon: ($e.msg)"} }
    if ($a | describe | str starts-with "record") { $a } else { error make {msg: $"($origin): expected a record"} }
}

# lsck0.nuon and lsck0.<name>.nuon but the repo's example, at the medium's root and beside an iso on it.
def answers-in [dir: path]: nothing -> list<path> {
    assert ($dir | str starts-with "/") $"answers-in: ($dir) is not absolute, a later mount would change what it names"
    let beside = glob --depth $ISO_SEARCH_DEPTH ($dir | path join "**" $ISO_GLOB) | each { path dirname }
    [$dir] ++ $beside | uniq | each {|d| glob --depth 1 ($d | path join $ANSWERS_GLOB) | sort } | flatten | uniq
        | where ($it | path basename) != $ANSWERS_EXAMPLE
}

# The stub's pick: empty scans the media, none turns them down, a file that does not parse stops the install.
export def answers-handed [handed: string, origin: string, text: any]: nothing -> record<scan: bool, answers: any> {
    if $handed == "" { return {scan: true, answers: null} }
    if $handed == $ANSWERS_NONE { return {scan: false, answers: null} }
    if $text == null { error make {msg: $"($origin): not readable, nothing installed"} }
    let a = try { answers-parse $text $origin } catch {|e| error make {msg: $"($e.msg), nothing installed: fix it, or pick no answer file"} }
    {scan: false, answers: ($a | insert origin $origin)}
}

# The first of files that parses, with its origin; one that does not is logged and skipped.
def answers-first [files: list<path>, origin_of: closure]: nothing -> any {
    for f in $files {
        let origin = do $origin_of $f
        let parsed = try { answers-parse (open --raw $f) $origin | insert origin $origin } catch {|e| log-warn $"($e.msg), ignoring it"; null }
        if $parsed != null { return $parsed }
    }

    null
}

def answers-media []: nothing -> any {
    let handed = $env.LSCK0_ANSWERS? | default ""
    let text = if $handed in ["" $ANSWERS_NONE] { null } else { try { open --raw $handed | into binary | decode utf-8 } catch { null } }
    let pick = answers-handed $handed ($env.LSCK0_ANSWERS_ORIGIN? | default $handed) $text

    if not $pick.scan { return $pick.answers }
    assert ($pick.answers == null) "answers-media: a pick that has answers and still scans for others"
    let boot = answers-first (answers-in $BOOT_MEDIUM) {|f| $f }
    if $boot != null { return $boot }
    let devices = ^lsblk -J -l -pno NAME,FSTYPE,MOUNTPOINT | from json | get blockdevices | where fstype in $MEDIA_FSTYPES
    let label = if ($ANSWERS_LABEL | path exists) { $ANSWERS_LABEL | path expand } else { "" }

    for d in (($devices | where name == $label) ++ ($devices | where name != $label)) {
        let mounted = $d.mountpoint | is-not-empty
        let dir = if $mounted { $d.mountpoint } else { $STAGE_DIR | path join mnt ($d.name | path basename) }

        if not $mounted {
            mkdir $dir
            if not (succeeds mount -o ro $d.name $dir) { continue }
        }

        let a = answers-first (answers-in $dir) {|f| $"($d.name):($f | path relative-to $dir)" }
        if not $mounted { ^umount $dir | complete | ignore }
        if $a != null { return $a }
    }

    null
}

def answers-fetch [where: string]: nothing -> record {
    if $where =~ '^https?://' {
        let r = ^curl -fsS -m $FETCH_TIMEOUT_S $where | complete
        if $r.exit_code != 0 { error make {msg: $"($where): ($r.stderr | str trim)"} }
        return (answers-parse $r.stdout $where)
    }

    let file = if ($where | str starts-with "/") { $where } else { $BOOT_MEDIUM | path join $where }
    if not ($file | path exists) { error make {msg: $"($where): no such file"} }
    answers-parse (open --raw $file) $where
}

# The answers as BOOTSTRAP_* variables; an "ask" password is left for the bootstrap to prompt.
def answers-env [spec: record, a: record]: nothing -> record {
    let variables = $a | items {|k, v|
        let key = $spec | get --optional $k | default {env: "", password: false}
        if $key.env == "" or ($key.password and $v == $PASSWORD_ASK) { return null }
        let text = match (type-of $v) { "bool" => (if $v { "1" } else { "0" }), "list<string>" => ($v | str join " "), _ => $v }
        [$key.env $text]
    } | compact | into record

    assert ($variables | columns | all { str starts-with "BOOTSTRAP_" }) "answers-env: an answer would set a variable of the installer's own"
    assert ($variables | values | all {|v| ($v | describe) == string }) "answers-env: a value that is no string cannot reach the environment"
    $variables
}

# Whether c meets a questions.nuon `when`; a field c lacks fails, or holds with --lenient (a partial answer file).
export def when-holds [when: any, c: record, --lenient]: nothing -> bool {
    $when | default {} | items {|field, want|
        if $field not-in $c {
            if $lenient { return true }
            error make {msg: $"($QUESTIONS): `when` names ($field), no answer or fact by that name"}
        }

        let have = $c | get $field
        if ($want | describe | str starts-with "list") { $have in $want } else { $have == $want }
    } | all {|held| $held }
}

# Answered keys whose every question is skipped for this machine; passwords are left out, always read.
def answers-unused [questions: record, a: record]: nothing -> list<string> {
    let platform = $a.platform? | default $PLATFORM_DEFAULT | if $in == $PLATFORM_DEFAULT and ($a.server? | default false) { "server" } else { $in }

    let c = $a | merge {
        platform: $platform, encrypt: ($a.encrypt? | default true), host_wsl: false, machine_wsl: false
        password_given: ($a.password? | default "" | is-not-empty)
    }

    let asked = $questions.questions | where {|e| $e.id? != null and $e.kind != "password" }
    let unused = $a | columns | where $it in $asked.id | where {|k| not ($asked | where id == $k | any {|e| when-holds $e.when? $c --lenient }) }
    assert ($unused | all {|k| $k !~ "password" }) "answers-unused: a password counts as unused, the bootstrap always reads it"
    $unused
}

def answers-ask [questions: record, a: record]: nothing -> record {
    let asks = $questions.questions | where {|e| $e.kind? == "password" } | get id | uniq | where {|k| ($a | get --optional $k) == $PASSWORD_ASK }
    if ($asks | is-empty) { return $a }
    assert ($asks | all {|k| $k in $a }) $"answers-ask: one of ($asks | str join ' ') is asked for without an answer that says so"
    if not (is-terminal --stdin) {
        error make {msg: $"answers: ($asks | str join ', ') \"($PASSWORD_ASK)\" with unattended, and no console to ask on"}
    }

    # the keymap the bootstrap installs, so a disk password reads the same at the LUKS prompt as typed here
    let keymap = $a.keymap? | default $env.BOOTSTRAP_KEYMAP_DEFAULT? | default "" | if ($in | is-empty) {
        $questions.questions | where {|e| $e.id? == keymap } | first | get default
    } else { $in }

    if not (succeeds loadkeys $keymap) { error make {msg: $"answers: unknown keymap '($keymap)', nothing installed"} }

    assert ($asks | all {|k| $questions.questions | where {|e| $e.id? == $k } | all {|e| $e.title? != null and $e.text? != null } }) (
        $"answers-ask: one of ($asks | str join ' ') has no title or text to ask with")
    $asks | reduce --fold $a {|k, acc|
        let entries = $questions.questions | where {|e| $e.id? == $k }
        let e = $entries | first
        let fill = {|text| $text | str replace --all "{username}" ($acc.username? | default "user") | str replace --all "{keymap}" $keymap }
        let title = do $fill $e.title
        let empty_ok = $entries | any {|e| $e.empty_ok? | default false }
        mut typed = ""

        loop {
            print --stderr (do $fill $e.text)
            let first = input -s $"($title): "
            print --stderr ""
            if ($first | is-empty) and not $empty_ok { print --stderr $questions.messages.password_empty; continue }
            let second = input -s $questions.messages.password_again_plain
            print --stderr ""
            if $first == $second { $typed = $first; break }
            print --stderr $questions.messages.password_mismatch
        }

        $acc | upsert $k $typed
    }
}

def answers-or-die [spec: record, a: record]: nothing -> record {
    let problems = answers-problems $spec $a
    if ($problems | is-not-empty) { error make {msg: $"answers: ($problems | str join '; '), nothing installed"} }
    $a
}

export def iso-install-run []: nothing -> nothing {
    assert ($DOT | path exists) $"iso-install-run: no ($DOT), the stub left no checkout"
    $env.LOG_TAG = "install"
    let questions = open $QUESTIONS
    let spec = answers-spec $questions
    let cmdline = answers-cmdline $spec (open --raw /proc/cmdline)
    let media = answers-media
    let fetched = if $cmdline.answers == null { {} } else { answers-fetch $cmdline.answers }
    let answers = answers-or-die $spec (($media | default {} | reject --optional origin) | merge deep $fetched | merge deep $cmdline.overrides)
    let origins = [$media.origin? $cmdline.answers] | compact

    let revision = ^git -C ($DOT | path dirname | path dirname) rev-parse --short HEAD | str trim
    let answered = if ($origins | is-empty) { "nowhere, every question is asked" } else { $origins | str join " and " }
    log-info $"second stage from ($revision), answers from ($answered)"

    for k in (answers-unused $questions $answers) {
        log-warn $"answers: ($k) is not asked for this platform, its value is ignored"
    }

    let unattended = $answers.unattended? | default false
    assert equal ($unattended | describe) bool $"iso-install-run: unattended is ($unattended), answers-or-die let it through"
    let answers = if $unattended { answers-ask $questions $answers } else { $answers }

    let status = with-env (answers-env $spec $answers | insert LSCK0_LOG (if $unattended { $LOG } else { "" })) {
        let argv = [$nu.current-exe --no-config-file $DOT internal bootstrap]

        try {
            if $unattended { ^bash -o pipefail -c $'"$@" 2>&1 | tee ($LOG)' iso-install ...$argv } else { run-external ...$argv }
            0
        } catch {|e| $e.exit_code? | default 1 }
    }

    if $status != 0 { error make {msg: $"the bootstrap failed \(exit ($status)\)(if $unattended { $', log in ($LOG)' } else { '' })"} }
}
