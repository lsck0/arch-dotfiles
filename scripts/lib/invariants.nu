# invariants.txt as rows, for dot status (live), the chain's report (stage-report.nu) and the vm test's verdict.

use std/assert
use state.nu [file-lines]

const INVARIANTS = path self invariants.txt

# Each row: key, the value wanted, where it is checked (live or vm) and its bash probe.
export def invariants-load []: nothing -> table<key: string, want: string, where: string, probe: string> {
    let lines = file-lines $INVARIANTS | where not ($it | str starts-with "#")
    let rows = $lines | parse --regex '^(?<key>\S+)\s+(?<want>\S+)\s+(?<where>\S+)\s+(?<probe>.*)$'

    assert ($rows | is-not-empty) $"invariants-load: ($INVARIANTS) holds no row"
    assert equal ($rows | length) ($lines | length) "invariants-load: a line is no row of key, want, where and probe"
    assert equal ($rows.key | uniq) $rows.key $"invariants-load: ($rows.key | uniq --repeated | str join ' ') is checked twice"
    assert ($rows | all {|r| $r.where in [live vm] }) $"invariants-load: a row runs in none of live and vm: ($rows.where | uniq | str join ' ')"
    $rows
}
