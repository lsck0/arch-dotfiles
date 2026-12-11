use module.nu *

export const meta = {
    packages: {
        pacman: [
            bacon cargo-afl cargo-audit cargo-bloat cargo-deny cargo-edit cargo-expand cargo-flamegraph cargo-fuzz
            cargo-generate cargo-info cargo-leptos cargo-llvm-cov cargo-make cargo-mutants cargo-nextest cargo-seek
            cargo-shear cargo-show-asm cargo-shuttle cargo-sort-derives cargo-update cargo-wizard cargo-zigbuild
            crates-tui-git cross diesel-cli irust leptosfmt openbsd-netcat rustfilt rustup sccache sqlx-cli tauri-cli
            trunk
        ]
    }
}

export const options = {
    sccache_redis: {
        type: bool
        default: false
        doc: "Compile through sccache with the homelab's shared redis cache (secret sccache.env); plain rustc whenever it is unreachable"
        label: "Shared sccache"
    }
}

# the lab's workstation cache (route sccache) is plain tcp; 6380 beside it is the ci's (sccache-ci), and none speaks tls
const REDIS_PORT = "6379"
const REDIS_CI_PORT = "6380"
# the pkgbuild ships cargo-afl's AFL++ sources here; the old package without them cannot build a runtime
const AFL_SOURCES = "/usr/share/cargo-afl/AFLplusplus"
const AFL_RUNTIME = "afl-compiler-rt.o"
const SHORT_HASH_LEN = 7
# what rustup toolchain list prints, exit 0, with no toolchain installed
const RUSTUP_NONE = "no installed toolchains"

export def link [cfg: record] {
    # cargo-installed tools on PATH for the session (environment.d, which zshenv sources too), not only an
    # interactive zsh
    let bin = $nu.home-dir | path join .cargo bin
    [(file-text (xdg config environment.d cargo.conf) $"PATH=${PATH}:($bin)\n") (cargo-config $cfg) (afl-runtimes)]
}

# the stable toolchain floats by design; dated and nightly ones other modules pin stay put
export def update [cfg: record]: nothing -> nothing {
    # its progress goes to stderr, which an update verb's runner shows as a warning; -q leaves rustup's warnings
    ^rustup --quiet update
}

def cargo-config [cfg: record] {
    let cargo = $nu.home-dir | path join .cargo
    let secret = secret-path keys sccache.env
    let shared = $cfg.sccache_redis and (profile-has secrets) and (secret-is-plaintext $secret)

    if not $shared { return (files-into $cargo config/config.toml) }
    let s = env-file-load $secret
    let url = $s.SCCACHE_REDIS_ENDPOINT | url parse
    let port = $url.port | default --empty $REDIS_PORT

    if $url.scheme != redis or $port == $REDIS_CI_PORT {
        error make {msg: (
            $"cargo: sccache.env's endpoint is ($url.scheme)://($url.host):($port), not the workstation's cache: "
            + $"redis://<the lab's sccache route>:($REDIS_PORT); the lab has no tls redis, and ($REDIS_CI_PORT) is the ci's"
        )}
    }

    let wrapper = $nu.home-dir | path join .local bin rustc-wrapper
    # a json string is a valid toml basic string
    let endpoint = $s.SCCACHE_REDIS_ENDPOINT | to json
    let password = $s.SCCACHE_REDIS_PASSWORD | to json

    [
        (file-text (xdg config sccache config) $"[cache.redis]\nendpoint = ($endpoint)\npassword = ($password)\n" --mode 600)
        (file-render scripts/rustc-wrapper.sh $wrapper {HOST: $url.host, PORT: $port} --mode 755)
        (file-text ($cargo | path join config.toml) $"(open --raw config/config.toml)\n[build]\nrustc-wrapper = \"($wrapper)\"\n")
    ]
}

# cargo afl's runtime per rustup toolchain; none while the system llvm is newer than the shipped AFL++ supports.
# Nothing yet (offline install, no toolchain) or an unreadable part skips the runtime: the cargo config still links.
def afl-runtimes []: nothing -> list<record> {
    if not ($AFL_SOURCES | path exists) or (which rustup llvm-config | length) < 2 { return [] }
    let toolchains = ^rustup toolchain list --quiet | lines | where $it != "" and $it != $RUSTUP_NONE
    if ($toolchains | is-empty) { return [] }

    let llvm_max = open --raw ($AFL_SOURCES | path join GNUmakefile.llvm)
        | parse --regex 'LLVM_TOO_NEW_DEFAULT := (?<major>\d+)' | get 0?.major

    if $llvm_max == null {
        log-warn $"cargo: no LLVM_TOO_NEW_DEFAULT in ($AFL_SOURCES)/GNUmakefile.llvm, afl runtimes skipped"
        return []
    }

    if (^llvm-config --version | split row "." | first | into int) > ($llvm_max | into int) { return [] }

    let version = try { ^cargo afl --version | str trim | split row " " | last } catch {|e|
        log-warn $"cargo: cargo afl --version failed, afl runtimes skipped: ($e.msg)"
    }

    if $version == null { return [] }

    $toolchains | each {|toolchain|
        let meta = try {
            ^rustc $"+($toolchain)" -vV | lines | parse "{key}: {value}" | transpose --header-row --as-record
        } catch {|e|
            log-warn $"cargo: rustc +($toolchain) -vV failed, its afl runtime skipped: ($e.msg)"
        }

        if $meta == null { return null }
        let hash = $meta."commit-hash"? | default "" | str substring 0..<($SHORT_HASH_LEN)
        let rustc = [$"rustc-($meta.release)" $hash] | where $it != "" | str join "-"
        let runtime = xdg data afl.rs $rustc $"afl.rs-($version)" afl-llvm $AFL_RUNTIME

        exec $"afl-runtime ($toolchain)" [cargo $"+($toolchain)" afl config --build] --creates $runtime --timeout 30min
    } | compact
}
