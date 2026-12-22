#!/usr/bin/env -S nu --no-config-file
# launcher ids to hide beyond NoDisplay: Hidden=true, OnlyShowIn/NotShowIn against the desktops in $1 (a:b), or a
# TryExec that names no installed program (the spec's rule: a group off this machine keeps its entries)

const HERE = path self | path expand | path dirname
use ($HERE | path join ../scripts/lib/shell.nu) [xdg-path]

const DATA_DIRS_DEFAULT = "/usr/local/share:/usr/share"
const SECTION = "[Desktop Entry]"

def entry-hidden [file: string, desktops: list<string>]: nothing -> bool {
    let keys = open --raw $file
        | lines
        | str trim -r -c "\r"
        | skip until { $in == $SECTION }
        | skip 1
        | take until { $in =~ '^\[.*\]$' }
        | parse "{key}={value}"

    let value = {|key| $keys | where key == $key | get value | last 1 | get 0? | default "" }
    let listed = {|key| do $value $key | split row ";" | any { $in != "" and $in in $desktops } }
    let only_shown = do $value OnlyShowIn
    let not_shown = do $value NotShowIn
    let try_exec = do $value TryExec

    (
        ($keys | any { $in.key == Hidden and $in.value == "true" })
        or ($try_exec != "" and (if ($try_exec | str starts-with "/") { not ($try_exec | path exists) } else { which $try_exec | is-empty }))
        or ($only_shown != "" and not (do $listed OnlyShowIn))
        or ($not_shown != "" and (do $listed NotShowIn))
    )
}

def main [desktops: string = ""] {
    let wanted = $desktops | split row ":"
    $env.XDG_DATA_DIRS? | default --empty $DATA_DIRS_DEFAULT | split row ":"
        | prepend (xdg-path data)
        | append (xdg-path state nix profile share)
        | each { path join applications }
        | where { ($in | path expand | path type) == dir }
        | each {|dir|
            glob --follow-symlinks $"($dir)/**/*.desktop" | sort | each {|file|
                {id: ($file | path relative-to $dir | str replace -r '\.desktop$' '' | str replace -a / -), file: $file}
            }
        }
        | flatten
        | uniq-by id
        | par-each -k {|e| if (try { entry-hidden $e.file $wanted } catch { false }) { $e.id } }
        | each { print } | ignore
}
