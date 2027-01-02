#!/usr/bin/env -S nu --no-config-file

use std/assert
use ../../../../scripts/lib/state.nu [env-file-load xdg]
use ../../../../scripts/lib/usage.nu [die]

const ENV_FILE = path self ../../../secrets/keys/trmnl-claude.env
const PLUGIN_URL = "https://trmnl.com/api/custom_plugins"
const MESSAGES_URL = "https://api.anthropic.com/v1/messages"
const HTTP_TIMEOUT = 15sec
const PROBE_MODELS = [claude-haiku-4-5 claude-haiku-5-5 claude-sonnet-5-5]
const POST_TIMEOUT = 30sec
# a sync or a link change can drop dns for a moment: a post that fails to connect or gets a server error tries again
const POST_TRIES = 3
const POST_RETRY_DELAY = 10sec
# a TRMNL outage (5xx, or 404 "Private Plugin not found" for hours) fails the unit only once this many posts in a row failed
const POST_FAILS_TOLERATED = 4
const PUSH_STALE = 300min
const DAYS_SCANNED = 7
const SPARK_BLOCKS = [" " "\u{2581}" "\u{2582}" "\u{2583}" "\u{2584}" "\u{2585}" "\u{2586}" "\u{2587}" "\u{2588}"]
const MODEL_SLOTS = 3
# today against yesterday: within a tenth either way the trend is flat
const TREND_UP_RATIO = 1.1
const TREND_DOWN_RATIO = 0.9
const NONE = "\u{2014}"
const PROJECT_MARKERS = [github gitlab bitbucket repos projects]

const PRICING = {
    claude-fable-5-2: {input: 8.0, output: 40.0, cache_read: 0.20}
    claude-fable-5-1: {input: 10.0, output: 50.0, cache_read: 0.25}
    claude-fable-5: {input: 10.0, output: 50.0, cache_read: 1.00}
    claude-opus-5-6: {input: 4.0, output: 20.0, cache_read: 0.20}
    claude-opus-5-5: {input: 4.0, output: 20.0, cache_read: 0.20}
    claude-opus-5: {input: 5.0, output: 25.0, cache_read: 0.50}
    claude-opus-4-8: {input: 5.0, output: 25.0, cache_read: 0.50}
    claude-opus-4-7: {input: 5.0, output: 25.0, cache_read: 0.50}
    claude-opus-4-6: {input: 5.0, output: 25.0, cache_read: 0.50}
    claude-sonnet-5-6: {input: 2.0, output: 10.0, cache_read: 0.10}
    claude-sonnet-5-5: {input: 2.0, output: 10.0, cache_read: 0.10}
    claude-sonnet-5: {input: 2.0, output: 10.0, cache_read: 0.20}
    claude-sonnet-4-6: {input: 3.0, output: 15.0, cache_read: 0.30}
    # a prompt over 100K tokens (input plus cache reads and writes) bills the whole message at the long rate
    claude-haiku-5-5: {
        input: 0.10, output: 0.50, cache_read: 0.01
        long: {above: 100_000, input: 0.50, output: 2.50, cache_read: 0.05}
    }
    claude-haiku-4-5: {input: 1.0, output: 5.0, cache_read: 0.10}
}

const PRICE_DEFAULT = {input: 3.0, output: 15.0, cache_read: 0.30}
const CACHE_WRITE_5M = 1.25
const CACHE_WRITE_1H = 2.0
# what a family's unlisted versions bill at
const FAMILY_PRICE = {fable: claude-fable-5, opus: claude-opus-5, sonnet: claude-sonnet-4-6, haiku: claude-haiku-4-5}
# letter boundaries only: "phi" must not hit claude-delphi, while versions run into names ("qwen3.8-max")
const ANTHROPIC = '(?<![a-z])(?:fable|opus|sonnet|haiku)(?![a-z])'
const FOREIGN = '(?<![a-z])(?:gpt|qwen|llama|gemini|mistral|deepseek|grok|kimi|glm|command-r|phi)(?![a-z])'
# a minor is one or two digits, so a date suffix is not one ("opus-5-20260101")
const FAMILY_VERSION = '(?<family>fable|opus|sonnet|haiku)(?:-?(?<major>\d{1,2})(?!\d)(?:[.-](?<minor>\d{1,2})\b)?)?'

# A day with any activity gets at least the lowest block, so only an idle day reads blank.
def spark-index [value: number, max: number]: nothing -> int {
    let top = ($SPARK_BLOCKS | length) - 1
    assert ($max > 0) $"spark-index: a scale up to ($max)"
    assert ($value <= $max) $"spark-index: ($value) is above the scale's ($max)"
    if $value <= 0 { return 0 }
    let index = [1 ([$top ($value / $max * $top | math ceil)] | math min)] | math max
    assert ($index in 1..$top) $"spark-index: no block ($index)"
    $index
}

def sum []: list<number> -> number { reduce --fold 0 {|x, acc| $acc + $x } }

def claude-dir []: nothing -> path {
    [($nu.home-dir | path join .claude) ($nu.home-dir | path join .config claude)] | where ($it | path exists)
    | get 0? | default ($nu.home-dir | path join .claude)
}

# only its mtime is read, to tell whether usage changed since the last post
def push-stamp []: nothing -> path { xdg state trmnl-claude last-push }

def post-fails []: nothing -> path { xdg state trmnl-claude post-fails }

def limits-cache []: nothing -> path { xdg state trmnl-claude limits.nuon }

def tokens-format [n: int]: nothing -> string {
    assert ($n >= 0) $"tokens-format: ($n) tokens"
    if $n >= 1_000_000_000 { $"($n / 1_000_000_000 | into string --decimals 1)B" } else if $n >= 1_000_000 {
        $"($n / 1_000_000 | into string --decimals 1)M"
    } else if $n >= 1_000 {
        $"($n / 1_000 | into string --decimals 0)K"
    } else { $n | into string }
}

def cost-format [c: float]: nothing -> string {
    assert ($c >= 0) $"cost-format: a cost of ($c)"
    if $c >= 100 {
        $"$($c | into string --decimals 0 | str replace --all --regex '\B(?=(\d{3})+$)' ',')"
    } else { $"$($c | into string --decimals (if $c >= 10 { 1 } else { 2 }))" }
}

# versioned: usage groups by key, so two keys under one name would list that name twice
def model-key [name: string]: nothing -> any {
    let n = $name | str lowercase
    let found = $n | parse --regex $FAMILY_VERSION | get 0?

    if $found != null {
        [claude $found.family $found.major $found.minor] | compact --empty | str join "-"
    } else if $n == "" or $n =~ '^[<_]' { null } else {
        $name
    }
}

def model-price [key: any]: nothing -> record {
    let family = $key | default "" | parse --regex '^claude-(?<family>fable|opus|sonnet|haiku)' | get 0?.family
    let fallback = if $family == null { $PRICE_DEFAULT } else { $PRICING | get ($FAMILY_PRICE | get $family) }
    let price = $PRICING | get --optional ($key | default "") | default $fallback
    assert ($price.input > 0) $"model-price: ($key) counts as free"
    $price
}

def model-display [key: string]: nothing -> string {
    assert ($key | is-not-empty) "model-display: a model without a name, usage-rows drops those"
    let parts = $key | split row "-" | where $it not-in ["" claude]
    if ($parts | is-empty) { return ($key | str substring 0..9) }
    let name = $parts.0 | str capitalize

    if $key =~ '^claude-(?:fable|opus|sonnet|haiku)' and ($parts | length) > 1 {
        $"($name) ($parts | skip 1 | str join '.')"
    } else { $name | str substring 0..9 }
}

def is-anthropic [key: string]: nothing -> bool {
    assert ($key | is-not-empty) "is-anthropic: no model to ask about"
    let n = $key | str lowercase
    ($n =~ $ANTHROPIC) or (not ($n =~ $FOREIGN) and ($n | str starts-with claude))
}

def project-name [encoded: string]: nothing -> string {
    assert (not ($encoded | str contains "/")) $"project-name: ($encoded) is a path, not claude's encoded dir name"
    let trimmed = $encoded | split row "--claude-worktrees-" | first
    let segments = $trimmed | split row "--" | last | split row "-"

    let marker = $segments | enumerate | where {|s|
        ($s.item | str lowercase) in $PROJECT_MARKERS and $s.index + 1 < ($segments | length)
    } | get 0?.index

    if $marker != null { $segments | skip ($marker + 1) | str join "-" } else { $segments | last 2 | str join "-" }
}

def usage-row [e: record, session: string, project: string, since: datetime]: nothing -> any {
    let ts = try { $e.timestamp | into datetime } catch { return null }
    if $ts < $since { return null }
    let u = $e.message.usage
    let input = $u.input_tokens? | default 0
    let output = $u.output_tokens? | default 0
    let read = $u.cache_read_input_tokens? | default 0
    let write = $u.cache_creation_input_tokens? | default 0
    # a transcript is another program's file: a count below 0 would pull the totals down
    if ([$input $output $read $write] | math min) < 0 { return null }
    let ttl = $u.cache_creation? | default {}
    let write_1h = $ttl.ephemeral_1h_input_tokens? | default 0
    let write_5m = $ttl.ephemeral_5m_input_tokens? | default (if ($ttl | is-empty) { $write } else { 0 })
    let model = model-key ($e.message.model? | default "")
    let base = model-price $model
    let p = if $base.long? != null and ($input + $read + $write) > $base.long.above { $base.long } else { $base }

    let cost = ($input * $p.input + $output * $p.output + $write_5m * $p.input * $CACHE_WRITE_5M
        + $write_1h * $p.input * $CACHE_WRITE_1H + $read * $p.cache_read)

    {
        id: (if $e.message.id? == null { $"uuid ($e.uuid?)" } else { $"($e.message.id) ($e.requestId?)" })
        day: ($ts | date to-timezone local | format date "%Y-%m-%d"), session: $session, project: $project
        model: $model, anthropic: ($model != null and (is-anthropic $model))
        input: $input, output: $output, cache_read: $read, cache_write: $write
        total: ($input + $output + $read + $write), cost: ($cost / 1_000_000)
    }
}

# The price table against itself: a slip in it bills wrong without an error.
def pricing-check []: nothing -> nothing {
    let family_unlisted = $FAMILY_PRICE | columns | each { $"claude-($in)-99" }
    let prices = $PRICING | values
    let rates = $prices ++ ($prices | get --optional long | compact)
    assert ($PRICING | columns | all {|key| (model-key $key) == $key }) "PRICING: a key model-key never gives, its row is dead"
    assert ($FAMILY_PRICE | values | all { $in in $PRICING }) "FAMILY_PRICE: a family falls back to a model without a price"
    assert ($FAMILY_PRICE | columns | all { is-anthropic $"claude-($in)" }) "FAMILY_PRICE: a family ANTHROPIC does not know"
    assert ($rates | all { $in.cache_read < $in.input }) "PRICING: a cache read costs more than the input it saves"
    assert ($rates | all { $in.input < $in.output }) "PRICING: input and output are swapped"
    assert ($prices | get --optional long | compact | all { $in.above > 0 }) "PRICING: a long rate that always applies"
    assert ($prices | where long? != null | all { $in.long.input > $in.input }) "PRICING: a long prompt bills less than a short one"
    assert ($CACHE_WRITE_5M < $CACHE_WRITE_1H) "PRICING: the short cache write costs more than the long one"
    assert ($family_unlisted | all { (model-key $in) == $in }) "FAMILY_VERSION: a family of FAMILY_PRICE loses its version"
    assert equal (model-key opus-5-20260101) claude-opus-5 "FAMILY_VERSION: a date suffix reads as a minor version"
    assert (is-anthropic claude-delphi) "FOREIGN: phi hits claude-delphi"
    assert (not (is-anthropic "qwen3.8-max")) "FOREIGN: a version run into the name hides it"
}

# Tokens and cost per value of a column of the usage rows.
def usage-by [column: string]: table -> table {
    let rows = $in
    let groups = $rows | group-by { get $column } --to-table | rename name rows
        | each {|g| {name: $g.name, tokens: ($g.rows.total | sum), cost: ($g.rows.cost | sum)} }

    assert equal ($groups.tokens | sum) ($rows.total | sum) $"usage-by: the tokens by ($column) do not add up to the usage"
    $groups | sort-by tokens --reverse
}

# Rows deduped by message and request id: every content block repeats its reply's usage, resumed sessions copy history.
export def usage-rows [since: datetime]: nothing -> table {
    pricing-check
    assert ($since < (date now)) $"usage-rows: no usage since ($since) yet"
    let bases = [(claude-dir | path join projects) ($nu.home-dir | path join .config claude projects)] | uniq
        | where ($it | path exists)

    # <project>/<session>.jsonl, its subagents and workflow agents at any depth below <project>/<session>/
    let files = $bases | each {|b|
        glob ($b | path join "*" "**" "*.jsonl") | each {|f|
            let parts = $f | path relative-to $b | path split
            {file: $f, project: $parts.0, session: ($parts.1 | str replace --regex '\.jsonl$' "")}
        }
    } | flatten

    if ($files | is-empty) { return [] }

    let rows = $files | where {|f| (ls --directory $f.file | get 0.modified) >= ($since - 1hr) }
    | each {|f|
        let project = project-name $f.project
        open --raw $f.file | lines | where ($it | str contains '"assistant"')
        | each {|line| try { $line | from json } catch { null } }
        | where {|e| $e.type? == assistant and $e.timestamp? != null and $e.message?.usage? != null }
        | each {|e| usage-row $e $f.session $project $since }
    } | flatten | uniq-by id | where model != null

    let first_day = $since | date to-timezone local | format date "%Y-%m-%d"
    assert ($rows | all { $in.day >= $first_day }) $"usage-rows: usage from before ($first_day)"
    $rows
}

def credentials-read [claude: path]: nothing -> record {
    try {
        let oauth = open ($claude | path join .credentials.json) | get claudeAiOauth
        let tier = $oauth.rateLimitTier? | default "" | split row "_" | reverse | where $it =~ '^\d+x$' | get 0?
        let sub = $oauth.subscriptionType? | default unknown | str lowercase | str capitalize
        {sub: $sub, tier: ($tier | default standard)}
    } catch { {sub: Unknown, tier: $NONE} }
}

def sessions-active [claude: path]: nothing -> int {
    glob ($claude | path join sessions *.json)
    | where {|f|
        let pid = try { open $f | get pid } catch { null }
        $pid != null and ($"/proc/($pid)" | path exists)
    }
    | length
}

def reset-format [epoch: any]: nothing -> any {
    let t = try { $epoch | into int | $in * 1_000_000_000 | into datetime | date to-timezone local } catch {
        return null
    }

    let clock = $t | format date "%-I:%M%p" | str lowercase

    if ($t | format date "%F") == (date now | format date "%F") { $clock } else {
        $"($t | format date '%b %-d, ')($clock)"
    }
}

def usage-limits [claude: path]: nothing -> record {
    assert ($MESSAGES_URL | str starts-with "https://api.anthropic.com/") $"usage-limits: the login would go to ($MESSAGES_URL)"
    assert ($PROBE_MODELS | all { is-anthropic $in }) $"usage-limits: the api serves none of ($PROBE_MODELS | str join ' ')"
    assert equal ($PROBE_MODELS | uniq) $PROBE_MODELS "usage-limits: a model is asked twice"
    let oauth = try { open ($claude | path join .credentials.json) | get claudeAiOauth } catch { null }
    let token = $oauth.accessToken?

    if $token == null { return {} }
    # only a running Claude Code refreshes the token, so after a boot or a long idle it is expired: an expected state,
    # skipped quietly instead of a 401, and the last known limits stand in
    let expires_ms = try { $oauth.expiresAt? | into int } catch { null }
    if $expires_ms != null and $expires_ms * 1_000_000 <= ((date now) | into int) { return {} }

    let headers = {
        authorization: $"Bearer ($token)", anthropic-version: "2023-06-01", anthropic-beta: "oauth-2025-04-20"
    }

    # the first model whose reply carries the unified headers wins; the newer ones stand in once haiku 4.5 retires
    let unified = {|found| $found | columns | any { $in | str starts-with anthropic-ratelimit-unified- } }
    mut probe: any = null

    for model in $PROBE_MODELS {
        let body = {model: $model, max_tokens: 1, messages: [{role: user, content: "."}]} | to json --raw

        let reply = try {
            http post --full --allow-errors --max-time $HTTP_TIMEOUT --headers $headers --content-type application/json (
                $MESSAGES_URL
            ) $body
        } catch {|e| print --stderr $"usage probe ($model): ($e.msg)"; continue }

        let found = $reply.headers.response | reduce --fold {} {|h, f| $f | upsert ($h.name | str lowercase) $h.value }

        $probe = {reply: $reply, found: $found}

        if (do $unified $found) { break }
    }

    if $probe == null { return {} }
    let found = $probe.found

    # a retired probe model or a dead login answers without the unified headers: said here, not shown as an idle window
    if $probe.reply.status not-in 200..299 or not (do $unified $found) {
        let kind = try { $probe.reply.body | get error.type } catch { "no unified ratelimit headers" }
        print --stderr $"usage probe HTTP ($probe.reply.status): ($kind)"
    }

    [[key prefix]; [session 5h] [week_all 7d]] | reduce --fold {} {|w, acc|
        let header = {|field| $found | get --optional $"anthropic-ratelimit-unified-($w.prefix)-($field)" }
        let pct = try { do $header utilization | into float | $in * 100 | math round | into int } catch { null }
        let reset = do $header reset
        let at = try { $reset | default 0 | into int } catch { 0 }

        if $pct == null { $acc } else { $acc | insert $w.key {pct: $pct, resets: (reset-format $reset), at: $at} }
    }
}

# A probe that got no limits (expired token, offline, rate limited) keeps the last ones whose window has not reset yet.
def limits-remember [limits: record]: nothing -> record {
    let cache = limits-cache
    # open parses it by its extension
    assert ($cache | str ends-with ".nuon") $"limits-remember: ($cache) is never read back as limits"
    assert ($limits | columns | all { $in in [session week_all] }) $"limits-remember: no layout shows one of ($limits | columns | str join ' ')"
    assert ($limits | values | all { $in.at? != null }) "limits-remember: a window without its reset never expires from the cache"

    if ($limits | is-not-empty) {
        mkdir ($cache | path dirname)
        $limits | to nuon | save --force $cache
        return $limits
    }

    let last = try { open $cache } catch { return {} }
    let now = (date now | into int) // 1_000_000_000

    $last | items {|key, w| {key: $key, w: $w} } | where { $in.w.at > $now }
    | reduce --fold {} {|e, acc| $acc | insert $e.key ($e.w | update resets (reset-format $e.w.at)) }
}

def payload-build [include_other: bool, strict_activity: bool, scrape: bool]: nothing -> record {
    assert ($DAYS_SCANNED >= 7) $"payload-build: ($DAYS_SCANNED) days do not reach back to Monday"
    assert ($TREND_DOWN_RATIO < 1) $"payload-build: a day like yesterday counts as down at ($TREND_DOWN_RATIO)"
    assert ($TREND_UP_RATIO > 1) $"payload-build: a day like yesterday counts as up at ($TREND_UP_RATIO)"
    let claude = claude-dir
    let now = date now
    let today = $now | format date "%Y-%m-%d"
    let today_start = $now | format date "%Y-%m-%dT00:00:00%:z" | into datetime
    let rows = usage-rows ($today_start - ($DAYS_SCANNED * 1day))
    let counted = $rows | where { $include_other or $in.anthropic }
    let other = $rows | where { not $include_other and not $in.anthropic }
    # from noon: a day the clock changes on has 23 or 25 hours, which from midnight repeats or skips a date
    let noon = ($today | into datetime) + 12hr
    let day_key = {|offset| $noon - ($offset * 1day) | format date "%Y-%m-%d" }

    let day_total = {|day, wide|
        let mine = $counted | where day == $day | get total | sum
        if $wide { $mine + ($other | where day == $day | get total | sum) } else { $mine }
    }

    let wide = not $strict_activity
    let today_rows = $counted | where day == $today
    let today_total = $today_rows.total | sum
    let yesterday_total = do $day_total (do $day_key 1) false

    let trend = if $yesterday_total == 0 { "new" } else if $today_total > $yesterday_total * $TREND_UP_RATIO { "up" } else if (
        $today_total < $yesterday_total * $TREND_DOWN_RATIO
    ) { "down" } else { "flat" }

    let week_start = $today_start - (($now | format date "%u" | into int) - 1) * 1day | format date "%Y-%m-%d"
    let week_rows = $counted | where day >= $week_start
    let spark_values = 0..<$DAYS_SCANNED | reverse | each {|i| do $day_total (do $day_key $i) $wide }
    let spark_max = if ($spark_values | any { $in > 0 }) { $spark_values | math max } else { 1 }
    let streak_from = if (do $day_total $today $wide) == 0 { 1 } else { 0 }

    let streak = $streak_from..$DAYS_SCANNED | each { $in }
        | take while {|i| (do $day_total (do $day_key $i) $wide) > 0 } | length

    let models = $counted | where day >= (do $day_key ($DAYS_SCANNED - 1)) | usage-by model
    let model_tokens = $models.tokens | sum
    let projects = $counted | usage-by project

    assert ((do $day_key 1) < $today) $"payload-build: yesterday is (do $day_key 1), today ($today)"
    assert ($week_start >= (do $day_key ($DAYS_SCANNED - 1))) $"payload-build: the week from ($week_start) is not scanned whole"
    assert equal ($spark_values | length) $DAYS_SCANNED "payload-build: the sparkline skips a day"
    assert (($spark_values | last) >= $today_total) "payload-build: the sparkline does not end today"
    assert ($week_start <= $today) $"payload-build: the week starts on ($week_start), after ($today)"
    assert (($week_rows.total | sum) >= $today_total) "payload-build: today is not part of this week"


    let credentials = credentials-read $claude
    let limits = if $scrape { limits-remember (usage-limits $claude) } else { {} }
    # the api leaves the 5h window out at times; the week's reset stands in
    let reset = $limits.session? | default $limits.week_all?

    let slots = 0..<$MODEL_SLOTS | each {|i|
        let m = $models | get --optional $i
        let n = $i + 1

        if $m == null { {$"m($n)_name": "", $"m($n)_tokens": "", $"m($n)_pct": 0, $"m($n)_cost": ""} } else {
            {
                $"m($n)_name": (model-display $m.name), $"m($n)_tokens": (tokens-format $m.tokens)
                $"m($n)_pct": (if $model_tokens > 0 { $m.tokens / $model_tokens * 100 | into int } else { 0 })
                $"m($n)_cost": (cost-format $m.cost)
            }
        }
    }

    let shares = $slots | enumerate | each {|slot| $slot.item | get $"m($slot.index + 1)_pct" } | math sum
    assert ($shares <= 100) $"payload-build: the models' shares add up to ($shares)%"

    let payload = {
        sub: $credentials.sub, tier: $credentials.tier, active: (sessions-active $claude)
        t_input: (tokens-format ($today_rows.input | sum)), t_output: (tokens-format ($today_rows.output | sum))
        t_cache_r: (tokens-format ($today_rows.cache_read | sum))
        t_cache_w: (tokens-format ($today_rows.cache_write | sum))
        t_total: (tokens-format $today_total), t_cost: (cost-format ($today_rows.cost | sum | into float))
        t_sessions: ($today_rows.session | uniq | length), t_messages: ($today_rows | length), trend: $trend
        w_tokens: (tokens-format ($week_rows.total | sum)), w_cost: (cost-format ($week_rows.cost | sum | into float))
        w_sessions: ($week_rows.session | uniq | length), w_messages: ($week_rows | length)
        spark: ($spark_values | each {|v| $SPARK_BLOCKS | get (spark-index $v $spark_max) } | str join)
        streak: $streak
        top_project: ($projects | get --optional 0.name | default $NONE)
        u_session: ($limits.session?.pct? | default $NONE), u_week: ($limits.week_all?.pct? | default $NONE)
        u_reset: ($reset.resets? | default "")
        # epoch seconds: the bar formats the reset in the shell's own clock format
        u_reset_at: ($reset.at? | default 0)
        updated: ($now | format date "%b %-d, %H:%M")
    } | merge ($slots | reduce --fold {} {|s, acc| $acc | merge $s })
    assert equal ($payload.spark | str length --grapheme-clusters) $DAYS_SCANNED "payload-build: the sparkline is not one block a day"
    # the layouts are drawn against the sample
    assert (payload-sample | columns | all { $in in $payload }) "payload-build: a field the layouts show is missing"
    $payload
}

def payload-sample []: nothing -> record {
    let sample = {
        sub: Max, tier: 20x, active: 2, t_input: 1.2M, t_output: 245K, t_cache_r: 3.4M, t_cache_w: 890K
        t_total: 5.7M, t_cost: "$18.50", t_sessions: 4, t_messages: 142, trend: up, w_tokens: 28.3M, w_cost: "$67.89"
        w_sessions: 12, w_messages: 847, spark: ([1 3 5 7 4 6 8 5] | each {|i| $SPARK_BLOCKS | get $i } | str join)
        streak: 7, top_project: trmnl-claude, updated: "Apr 4, 11:22"
        m1_name: "Opus 5.5", m1_tokens: 18.2M, m1_pct: 64, m1_cost: "$312", m2_name: "Sonnet 5", m2_tokens: 8.1M
        m2_pct: 29, m2_cost: "$24.30", m3_name: "Haiku 4.5", m3_tokens: 2.0M, m3_pct: 7, m3_cost: "$1.60"
        u_session: 42, u_week: 18, u_reset: "3:00pm"
    }
    assert equal ($SPARK_BLOCKS | first) " " "SPARK_BLOCKS: an idle day does not read blank"
    assert equal ($SPARK_BLOCKS | uniq) $SPARK_BLOCKS "SPARK_BLOCKS: two heights look the same"
    assert ($"m($MODEL_SLOTS)_name" in $sample) $"payload-sample: no sample for model ($MODEL_SLOTS)"
    assert ($"m($MODEL_SLOTS + 1)_name" not-in $sample) $"payload-sample: more models than the ($MODEL_SLOTS) that are posted"
    $sample
}

# The uuid is the plugin's write credential: it stays in this process, never in an argv.
def plugin-post [payload: record]: nothing -> nothing {
    let uuid = $env.TRMNL_PLUGIN_UUID? | default (env-file-load $ENV_FILE | get --optional TRMNL_PLUGIN_UUID)
    if $uuid == null { error make {msg: $"missing ($ENV_FILE) \(TRMNL_PLUGIN_UUID=...\)"} }
    let body = {merge_variables: $payload} | to json --raw
    assert ($PLUGIN_URL | str starts-with "https://") $"plugin-post: the uuid would go unencrypted to ($PLUGIN_URL)"

    assert ($POST_TRIES > 0) "plugin-post: nothing would be posted"
    assert (($POST_TIMEOUT + $POST_RETRY_DELAY) * $POST_TRIES < $PUSH_STALE) "plugin-post: a post is due again before its tries end"
    assert ($POST_FAILS_TOLERATED > 1) "plugin-post: the first failure already fails the unit"
    assert ((push-stamp) != (post-fails)) "plugin-post: a failure would count as a post"
    mut reply: any = null

    for attempt in 1..$POST_TRIES {
        if $attempt > 1 { sleep $POST_RETRY_DELAY }

        $reply = try {
            http post --full --allow-errors --raw --max-time $POST_TIMEOUT --content-type application/json (
                $"($PLUGIN_URL)/($uuid)"
            ) $body
        } catch {|e|
            print --stderr $"post ($attempt)/($POST_TRIES): ($e.msg)"
            null
        }

        if $reply != null and $reply.status < 500 { break }
    }

    mkdir (push-stamp | path dirname)
    # the server echoes the uuid in its errors ("PluginSetting ID: ..."), and stderr goes to the journal
    let answer = $reply.body? | default "" | into string | str trim | str replace --all $uuid "<uuid>"

    if $reply != null and $reply.status >= 200 and $reply.status < 300 {
        print $"OK \(($reply.status)\): ($answer)"
        rm --force (post-fails)
        touch (push-stamp)
        return
    }

    if $reply != null {
        print --stderr $"HTTP ($reply.status): ($answer)"
        if $reply.status != 404 and $reply.status < 500 { exit 1 }
    }

    let fails_before = if (post-fails | path exists) { open --raw (post-fails) | str trim | into int } else { 0 }
    let fails = $fails_before + 1
    $fails | into string | save --force (post-fails)
    if $fails >= $POST_FAILS_TOLERATED { exit 1 }
    print --stderr $"TRMNL unreachable, failing after ($POST_FAILS_TOLERATED) posts in a row \(($fails) so far\)"
}

# Post this machine's Claude Code usage to the TRMNL plugin (--dry-run prints the payload instead).
def main [
    --dry-run                # print the payload json, post nothing
    --test                   # sample data, to preview the layouts
    --no-scrape              # leave out the rate-limit bars (no api call)
    --include-other-models   # count gateway models in the totals, cost and breakdown
    --strict-activity        # only anthropic models in the streak and sparkline
]: nothing -> nothing {
    if $include_other_models and $strict_activity {
        die --misuse "--include-other-models and --strict-activity exclude each other"
    }
    $env.LC_TIME = "C"
    let payload = if $test { payload-sample } else {
        payload-build $include_other_models $strict_activity (not $no_scrape)
    }
    if $dry_run { print ($payload | to json --indent 2) } else { plugin-post $payload }
}

# The timer's ExecCondition: 0 posts, 1 skips; a failure exits 255, as systemd reads 1-254 as a clean skip.
def "main changed" []: nothing -> nothing {
    assert ($PUSH_STALE < 1day) $"trmnl-claude changed: ($PUSH_STALE) leaves a day without a post"
    let code = try {
        let claude = claude-dir
        let pushed = push-stamp

        if not ($pushed | path exists) { 0 } else {
            let at = ls $pushed | get 0.modified

            if $at < ((date now) - $PUSH_STALE) or ($at | format date "%F") != (date now | format date "%F") {
                0
            } else {
                let dirs = [projects sessions] | each {|d| $claude | path join $d } | where ($it | path exists)
                let newer = if ($dirs | is-empty) { "" } else { ^find ...$dirs -newer $pushed -print -quit | str trim }
                if $newer != "" { 0 } else { 1 }
            }
        }
    } catch {|e|
        print --stderr $"trmnl-claude changed: ($e.msg)"
        255
    }

    exit $code
}
