$env.config = {
    show_banner: false
    edit_mode: @EDIT_MODE@

    history: {
        file_format: "sqlite"
        max_size: @HISTORY_SIZE@
        sync_on_enter: true
        isolation: false
    }

    completions: {
        case_sensitive: false
        quick: true
        partial: true
        algorithm: "fuzzy"
        external: {
            enable: true
            max_results: 100
        }
    }

    filesize: { unit: "metric" }
    rm: { always_trash: true }
    table: {
        mode: "single"
        index_mode: "always"
        header_on_separator: false
    }
    ls: { use_ls_colors: true }
    cursor_shape: {
        emacs: "line"
        vi_insert: "line"
        vi_normal: "block"
    }

    hooks: {
        pre_prompt: [{ ||
            if (which direnv | is-empty) { return }
            let changed = ($env.DIRENV_LAST_PWD? | default "") != $env.PWD
            if not ($changed or (".envrc" | path exists)) { return }
            $env.DIRENV_LAST_PWD = $env.PWD
            let export = direnv export json | complete
            if $export.exit_code != 0 or ($export.stdout | str trim | is-empty) { return }
            let vars = $export.stdout | from json
            let unset = $vars | items {|name, value| if $value == null { $name } } | compact

            for name in $unset { hide-env --ignore-errors $name }
            $vars | reject ...$unset | load-env
        }]
    }

    keybindings: [
        {
            name: edit_command_line
            modifier: control
            keycode: char_e
            mode: [emacs, vi_insert, vi_normal]
            event: { send: openeditor }
        }
        {
            name: fuzzy_history
            modifier: control
            keycode: char_r
            mode: [emacs, vi_insert, vi_normal]
            event: {
                send: menu
                name: history_menu
            }
        }
        {
            name: fzf_file
            modifier: control
            keycode: char_t
            mode: [emacs, vi_insert, vi_normal]
            event: { send: executehostcommand cmd: "commandline edit --insert (fzf | str trim)" }
        }
        {
            name: fzf_cd
            modifier: alt
            keycode: char_c
            mode: [emacs, vi_insert, vi_normal]
            event: { send: executehostcommand cmd: "let d = (fzf --walker=dir | str trim); if $d != '' { cd $d }" }
        }
    ]
}

$env.config.buffer_editor = "nvim"

# the variables an agent harness sets, as cli.nu's AGENT_MARKERS
const AGENT_MARKERS = [CLAUDECODE AI_AGENT GEMINI_CLI COPILOT_CLI_BINARY_VERSION]
let agent_session = $AGENT_MARKERS | any {|name| $env | get --optional $name | is-not-empty }

# an agent's rm deletes: its build trees would fill the trash, a person's rm keeps going there
if $agent_session { $env.config.rm.always_trash = false }

# Root for rc defs and aliases only at a person's terminal, never a YubiKey request nobody sees; lint enforces its use.
def --wrapped sudo-at-terminal [...rest] {
    if $agent_session or not (is-terminal --stdin) or not (is-terminal --stderr) {
        error make --unspanned {msg: $"($rest | get --optional 0 | default sudo): needs root, run it at your own terminal"}
    }
    # one set in this shell after its start
    if ($AGENT_MARKERS | any {|name| $env | get --optional $name | is-not-empty }) {
        error make --unspanned {msg: "sudo: needs root, run it at your own terminal, this one belongs to an agent now"}
    }
    ^sudo ...$rest
}

# a tool's aliases and defs are its module's, dropped into the autoload dir (shell-aliases)
alias cp = cp -v
alias mkdir = mkdir -v
alias mv = mv -v

const STARSHIP_INIT = $nu.cache-dir | path join starship.nu
const ZOXIDE_INIT = $nu.cache-dir | path join zoxide.nu
const WAL_COLORS = $nu.cache-dir | path dirname | path join wal colors-nushell.nu
const STARSHIP = if ($STARSHIP_INIT | path exists) { $STARSHIP_INIT }
const ZOXIDE = if ($ZOXIDE_INIT | path exists) { $ZOXIDE_INIT }
const WAL = if ($WAL_COLORS | path exists) { $WAL_COLORS }
source $STARSHIP
source $ZOXIDE
source $WAL
# core/wallust's fzf.conf names a cache file fzf refuses to start without
if not ($env.FZF_DEFAULT_OPTS_FILE? | default "" | path exists) { hide-env --ignore-errors FZF_DEFAULT_OPTS_FILE }

# config.nu also loads for `nu -l -c`, whose stdout a caller reads; as zshrc, not in tmux, herdr or nvim terminals
let nested = [TMUX HERDR_ENV NVIM] | any {|name| $name in $env }
let fetch = $nu.is-interactive and (is-terminal --stdout) and ("TERM" in $env) and $env.TERM != "dumb" and not $nested
if $fetch and (which @FASTFETCH@ | is-not-empty) {
    fastfetch
}
