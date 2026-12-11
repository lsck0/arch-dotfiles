#!/usr/bin/env -S nu --no-config-file
# Parses only itself (the whole CLI costs 0.3 s); apply takes run.lock here, else pipeline-cli.nu would parse twice.

const LIB = path self | path expand | path dirname --num-levels 2 | path join scripts lib
const CLI = $LIB | path join dot-cli.nu
const PIPELINE_CLI = $LIB | path join pipeline-cli.nu
const PIPELINE_COMMANDS = [plan apply status set]
const HELP_WORDS = [--help -h]
# the pipeline command that writes the user layer, under run.lock
const LOCKED_COMMAND = "apply"

use ($LIB | path join reexec.nu) [user-locked]

# the rest untyped: typed string, it refuses a bare true, false or null in argv before main runs (`dot set x false`);
# untyped, every word comes through as the text it was typed as
def --wrapped main [...args]: nothing -> nothing {
    let pipeline = ($args | get --optional 0) in $PIPELINE_COMMANDS and not ($args | any { $in in $HELP_WORDS })
    let argv = [$nu.current-exe --no-config-file (if $pipeline { $PIPELINE_CLI } else { $CLI }) ...$args]

    if $pipeline and $args.0 == $LOCKED_COMMAND { user-locked --argv $argv }

    exec ...$argv
}
