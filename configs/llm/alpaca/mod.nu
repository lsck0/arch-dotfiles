use module.nu *
use std/assert
use ../vllm/mod.nu [served SOCKET_UNIT VLLM_PORT]
use ../ollama/mod.nu [models-pulled BACKEND_INPUTS]
use ../ollama/scripts/ollama-ensure-models.nu [LONG_CONTEXT LONG_CONTEXT_TOKENS OLLAMA_PORT]

export const meta = {
    deps: [llm/vllm llm/ollama]
    # vllm's socket appearing after this module ran (its system part, ROCm arriving) re-plans the vLLM instance, an ollama
    # gpu backend arriving the ollama instance's model
    inputs: [$SOCKET_UNIT ...$BACKEND_INPUTS]
    packages: {
        pacman: [sqlite]
        flatpak: {com.jeffser.Alpaca: ced59ceb84b2a8824c270305f413e76720ebf0b1d4fcfe224c19b4cd25ae42eb} # built 2026-08-03
    }
}

const APP = "com.jeffser.Alpaca"
# whisper runs on the cpu: base garbles speech, medium takes ~3 s a sentence; index is into Alpaca's STT_MODELS
const WHISPER = {name: medium, index: 3, sha256: "345ae4da62f9b3d59415adc60127b97c714f32e89e936602e85993674d08dcb1"} # published 2022-09-20
const WHISPER_URL = $"https://openaipublic.azureedge.net/main/whisper/models/($WHISPER.sha256)/($WHISPER.name).pt"
const SCHEMA = "CREATE TABLE IF NOT EXISTS instance (id TEXT NOT NULL PRIMARY KEY, pinned INTEGER NOT NULL,
    type TEXT NOT NULL, properties TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS online_instance_model_list (id TEXT NOT NULL PRIMARY KEY, list TEXT NOT NULL);"

def db []: nothing -> path {
    assert ($APP in $meta.packages.flatpak) $"db: ($APP) is not the app this module installs"
    $nu.home-dir | path join .var app $APP data alpaca.db
}

# sqlite escapes a literal single quote by doubling it
def sql-escape [s: string]: nothing -> string {
    let escaped = $s | str replace --all "'" "''"
    assert (($escaped | split row "'" | length) mod 2 == 1) $"sql-escape: ($escaped) ends its literal early"
    assert equal ($escaped | str replace --all "''" "'") $s $"sql-escape: sqlite would read ($escaped) as another text"
    $escaped
}

export def link [cfg: record] {
    if (^flatpak info $APP | complete).exit_code != 0 { return [] }
    # llm/vllm may install nothing (no rocm gpu, no share): its socket unit tells, so no instance hits a dead port
    let vllm = $cfg.deps."llm/vllm"
    let vllm_model = if (served $vllm) { $vllm.model | default "" } else { "" }
    # the ollama instance while ollama serves, models pulled by hand included; its default the long-context model only
    # where llm/ollama pulls it, so it never defaults to a missing one
    let ollama = $cfg.deps."llm/ollama"
    let ollama_on = $ollama.enable? == true
    let ollama_model = if $ollama_on and (models-pulled $ollama) { $LONG_CONTEXT } else { "" }
    let keep_alive_s = $ollama.keep_alive_min * 1min / 1sec | into int

    assert ($ollama_on or $ollama_model == "") $"link: ($ollama_model) without the ollama that has it"
    assert ($WHISPER.sha256 =~ '^[0-9a-f]{64}$') $"link: ($WHISPER.sha256) is no sha256"
    [
        (step seed ($ollama_on | into string) $ollama_model $vllm_model ($keep_alive_s | into string)
            --done=(seeded $ollama_on $ollama_model $vllm_model $keep_alive_s))
        (fetch-file $WHISPER_URL $WHISPER.sha256 (db | path dirname | path join whisper $"($WHISPER.name).pt"))
        (ini-merge ($nu.home-dir | path join .var app $APP config glib-2.0 settings keyfile)
            {"com/jeffser/Alpaca": {stt-model: ($WHISPER.index | into string)}})
    ]
}

def ollama-instance [model: string, keep_alive_s: int]: nothing -> record {
    assert ($model in ["" $LONG_CONTEXT]) $"ollama-instance: num_ctx is ($LONG_CONTEXT)'s, not ($model)'s"
    assert ($keep_alive_s > 0) $"ollama-instance: keep_alive ($keep_alive_s) would unload the model after every answer"
    {
        name: "System Ollama", url: $"http://127.0.0.1:($OLLAMA_PORT)", api: EMPTY, temperature: 0.7
        num_ctx: $LONG_CONTEXT_TOKENS, keep_alive: $keep_alive_s, default_model: $model
    }
}

# Whether the database holds every value the seed forces; read only, Alpaca may hold it open.
def seeded [ollama_on: bool, ollama_model: string, vllm_model: string, keep_alive_s: int]: nothing -> bool {
    let query = "SELECT i.id, i.properties, l.list FROM instance i LEFT JOIN online_instance_model_list l ON l.id = i.id WHERE i.id LIKE 'dotfiles-%'"

    let found = if not (db | path exists) { null } else {
        try { ^sqlite3 -readonly -json (db) $query | from json | default [] } catch { null }
    }

    if $found == null { return false }
    let rows = $found | each {|r| $r | update properties { from json } }
    assert ($rows | all { $in.id | str starts-with "dotfiles-" }) "seeded: another instance of the user's was read"
    let ollama = $rows | where id == dotfiles-ollama | get --optional 0.properties

    let ollama_set = if not $ollama_on { $ollama == null } else {
        let wanted = ollama-instance $ollama_model $keep_alive_s | select url api num_ctx keep_alive default_model
        $ollama != null and ($ollama | select --optional url api num_ctx keep_alive default_model) == $wanted
    }

    let vllm = $rows | where id == dotfiles-vllm | get --optional 0

    let vllm_set = if $vllm_model == "" { $vllm == null } else {
        let listed = $vllm.list? | default "[]" | from json
        $vllm != null and $vllm.properties.default_model? == $vllm_model and $vllm.properties.title_model? == $vllm_model and $vllm_model in $listed
    }

    $ollama_set and $vllm_set
}

export def seed [ollama_on: string, ollama_model: string, vllm_model: string, keep_alive_s: string]: nothing -> nothing {
    assert ($ollama_on in ["true" "false"]) $"seed: ollama_on ($ollama_on)"
    assert ($ollama_on == "true" or $ollama_model == "") $"seed: ($ollama_model) without the ollama that has it"
    assert ($keep_alive_s =~ '^\d+$') $"seed: keep_alive ($keep_alive_s) is no number of seconds"
    let ollama_on = $ollama_on == "true"
    mkdir (db | path dirname)
    let ollama = ollama-instance $ollama_model ($keep_alive_s | into int)
    let vllm = {
        name: vLLM, url: $"http://127.0.0.1:($VLLM_PORT)/v1", api: EMPTY, max_tokens: 2048, override_parameters: true
        temperature: 0.7, seed: 0, default_model: $vllm_model, title_model: $vllm_model
    }

    let rows = [["dotfiles-ollama" ollama $ollama] ["dotfiles-vllm" "openai:generic" $vllm]]
        | where {|r| ($r.0 != "dotfiles-ollama" or $ollama_on) and ($r.0 != "dotfiles-vllm" or $vllm_model != "") }
        | each {|r| $"\('($r.0)', 1, '($r.1)', json\('(sql-escape ($r.2 | to json --raw))'\)\)" } | str join ", "

    # Alpaca sends "Bearer <api>" unconditionally; an empty key makes "Bearer ", which httpx rejects
    let ollama_follow = if not $ollama_on { " DELETE FROM instance WHERE id = 'dotfiles-ollama';" } else {
        ($" UPDATE instance SET properties = json_set\(properties, '$.url', '(sql-escape $ollama.url)',"
            + $" '$.api', '($ollama.api)', '$.num_ctx', ($ollama.num_ctx), '$.keep_alive', ($ollama.keep_alive),"
            + $" '$.default_model', '(sql-escape $ollama.default_model)'\) WHERE id = 'dotfiles-ollama';")
    }

    let vllm_follow = if $vllm_model == "" { " DELETE FROM instance WHERE id = 'dotfiles-vllm';" } else {
        let model = sql-escape $vllm_model
        # an openai instance offers only the models in its added list (its "add" button), empty until one is added
        ($" UPDATE instance SET properties = json_set\(properties, '$.default_model', '($model)',"
            + $" '$.title_model', '($model)'\) WHERE id = 'dotfiles-vllm';"
            + " INSERT OR IGNORE INTO online_instance_model_list (id, list) VALUES ('dotfiles-vllm', '[]');"
            + $" UPDATE online_instance_model_list SET list = json_insert\(list, '$[#]', '($model)'\) WHERE id = 'dotfiles-vllm'"
            + $" AND NOT EXISTS \(SELECT 1 FROM json_each\(list\) WHERE value = '($model)'\);")
    }

    let insert = if $rows == "" { "" } else { $"INSERT OR IGNORE INTO instance \(id, pinned, type, properties\) VALUES ($rows);" }

    ^sqlite3 (db) $"($SCHEMA) ($insert)($ollama_follow)($vllm_follow)"
    assert (seeded $ollama_on $ollama_model $vllm_model ($keep_alive_s | into int)) $"seed: (db) does not read back, the step would run again"
}
