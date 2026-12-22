#!/usr/bin/env -S nu --no-config-file
# pulls the pinned models; llm/ollama's link runs it once per pin set where a gpu has vram

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib proc.nu) [wait-until]

const REGISTRY = "https://registry.ollama.ai/v2"
const MANIFEST_TYPE = "application/vnd.docker.distribution.manifest.v2+json"
const MODEL_LAYER_TYPE = "application/vnd.ollama.image.model"
# the proxy socket's port (services/ollama.socket), the one every client uses
export const OLLAMA_PORT = 11434
const OLLAMA_URL = $"http://127.0.0.1:($OLLAMA_PORT)"
# a pin is the sha256sum of `curl -H 'Accept: <MANIFEST_TYPE>' <REGISTRY>/<namespace>/<name>/manifests/<tag>`
# SMALL's layer: the MODEL_LAYER_TYPE digest of its pinned manifest, the base of its context variants
export const SMALL = {
    model: "huihui_ai/qwen3-abliterated:8b"
    # pinned 2026-10-30
    pin: "543f9deff86d8347fd96ea1f3e54e73861ea70d52def71d31ccaeaf013de6ba6"
    layer: "sha256:6da140c19a3625dc4e98e57a2d87cab5b5613854402f1f389def4540037541ab"
}
# pinned 2026-10-30
export const LARGE = {model: "huihui_ai/qwen3-abliterated:30b-a3b", pin: "45838c4ad5680e5f653edbc60079f29a7ab370d0a5e46a67317945c65e80bd9f"}
# pinned 2026-11-05
export const EMBEDDING = {model: "qwen3-embedding:8b", pin: "64b933495768fbd3b87c20583d379728a07471e0c66733a9df87cd1901b3c44b"}
# pinned 2026-11-05
export const CODING = {model: "qwen3-coder:30b", pin: "06c1097efce0431c2045fe7b2e5108366e43bee1b4603a7aded8f21689e90bca"}
export const LONG_CONTEXT = "qwen3-abliterated-64k"
export const LONG_CONTEXT_TOKENS = 65536
# every parallel slot gets the full num_ctx, and the openai endpoint ignores a per-request one
export const SHORT_CONTEXT = "qwen3-abliterated-8k"
const SHORT_CONTEXT_TOKENS = 8192
# SMALL with its context fixed, under their own names; SMALL itself is removed once they exist
const CONTEXT_VARIANTS = [[name tokens]; [$LONG_CONTEXT $LONG_CONTEXT_TOKENS] [$SHORT_CONTEXT $SHORT_CONTEXT_TOKENS]]
const START_TIMEOUT = 30sec

def model-digest [model: string]: nothing -> string {
    http get $"($OLLAMA_URL)/api/tags" | get models | where name == $model | get --optional 0.digest | default ""
}

def manifest-get-pinned [entry: record]: nothing -> record {
    let name = $entry.model | split row ":"
    let repo = if ($name.0 | str contains "/") { $name.0 } else { $"library/($name.0)" }
    manifest-pinned $entry (http get --raw --headers [Accept $MANIFEST_TYPE] $"($REGISTRY)/($repo)/manifests/($name.1)")
}

# The manifest the registry served, parsed only when it is the pinned one.
export def manifest-pinned [entry: record, manifest: string]: nothing -> record {
    let served = $manifest | hash sha256

    if $served != $entry.pin {
        error make {msg: $"ollama: the registry serves ($entry.model) as ($served), pinned ($entry.pin); not pulling, bump the pin"}
    }

    $manifest | from json
}

def model-pull-pinned [entry: record]: nothing -> nothing {
    pull-pinned $entry {|model| model-digest $model } {|e| manifest-get-pinned $e | ignore }
}

# Pulls entry unless its local digest is the pin; manifest raises first on a foreign manifest, a wrong pull is removed.
export def pull-pinned [entry: record, digest: closure, manifest: closure]: nothing -> nothing {
    if (do $digest $entry.model) == $entry.pin { return }
    do $manifest $entry
    ^ollama pull $entry.model

    if (do $digest $entry.model) != $entry.pin {
        ^ollama rm $entry.model | ignore
        error make {msg: $"ollama: pulled ($entry.model) does not match its pin ($entry.pin), removed"}
    }
}

# Whether the variant exists with its num_ctx and is built FROM base.
def variant-is-current [variant: record, base: string]: nothing -> bool {
    let parameters = do { ^ollama show $variant.name --parameters } | complete
    if $parameters.exit_code != 0 { return false }
    let expected = [num_ctx ($variant.tokens | into string)]
    let from_base = ^ollama show $variant.name --modelfile | lines | any { $in starts-with "FROM " and $in ends-with $base }

    $from_base and ($parameters.stdout | lines | any { ($in | str trim | split row --regex '\s+') == $expected })
}

# Removes every model no pin keeps, hand-pulled ones too.
def models-prune []: nothing -> nothing {
    for model in (models-stale (http get $"($OLLAMA_URL)/api/tags" | get models | get name)) {
        print $"ollama: removing unpinned ($model)"
        ^ollama rm $model
    }
}

export def models-stale [installed: list<string>]: nothing -> list<string> {
    let kept = [$LARGE.model $EMBEDDING.model $CODING.model] | append ($CONTEXT_VARIANTS.name | each { $"($in):latest" })
    $installed | where $it not-in $kept
}

def context-variants-ensure []: nothing -> nothing {
    let base = $"/(($SMALL.layer | str replace ':' '-'))"
    let missing = $CONTEXT_VARIANTS | where {|v| not (variant-is-current $v $base) }

    if ($missing | is-empty) { return }
    let layer = manifest-get-pinned $SMALL | get layers | where mediaType == $MODEL_LAYER_TYPE | get 0.digest

    if $layer != $SMALL.layer {
        error make {msg: $"ollama: ($SMALL.model)'s pinned manifest has model layer ($layer), pinned ($SMALL.layer); fix the pin"}
    }

    model-pull-pinned $SMALL

    for variant in $missing {
        let modelfile = mktemp --tmpdir
        $"FROM ($SMALL.model)\nPARAMETER num_ctx ($variant.tokens)\n" | save --force $modelfile
        try { ^ollama create $variant.name -f $modelfile } catch {|e| rm --force $modelfile; error make $e }
        rm $modelfile
    }

    ^ollama rm $SMALL.model
}

def main [
    --keep-unpinned  # keep models no pin names (llm/ollama's prune_unpinned off)
]: nothing -> nothing {
    if (which ollama | is-empty) { return }

    if not (wait-until $START_TIMEOUT 1sec { (do { ^ollama list } | complete).exit_code == 0 }) {
        error make {msg: $"ollama: not answering at ($OLLAMA_URL) after ($START_TIMEOUT)"}
    }

    for entry in [$LARGE $EMBEDDING $CODING] { model-pull-pinned $entry }
    context-variants-ensure
    if not $keep_unpinned { models-prune }
}
