#!/usr/bin/env -S nu --no-config-file
# Root runs what a pull brings, so a head or secrets revision moves only onto one a pinned key's generation signed.
use sync.nu [
    secrets-stray secrets-changed secrets-staged-clear secrets-push secrets-catch-up
    sync-pull generation-commit generation-publish tree-stage
]
use std/assert

const KEY_FILE = "signing.pub.asc"
const GITLINK = "configs/secrets"
const GITCRYPT_BLOB = 0x[00 47 49 54 43 52 59 50 54 00 01 02]
const UNNAMED = "secrets origin holds commits no signed generation names"

def stray-cases []: nothing -> nothing {
    let modules = [shell work]

    let cases = [
        [name changed stray];
        ["credentials and app state" [keys/token state/app/db.json] []]
        ["git-crypt's own files" [.git-crypt/keys/default .gitattributes] []]
        ["a module's files" [shell/mod.nu shell/aliases.zsh work/sub/unit.conf] []]
        ["a file at the top" [notes.txt] [notes.txt]]
        ["a dir that is no module" [scratch/token] [scratch/token]]
        ["a file named like a module" [shell] [shell]]
        ["a look-alike of keys" [keys.bak/token] [keys.bak/token]]
        ["mixed" [keys/a stray.env shell/mod.nu other/x] [stray.env other/x]]
    ]

    for c in $cases { assert equal (secrets-stray $c.changed $modules) $c.stray $"stray ($c.name)" }
    assert equal (secrets-stray [shell/mod.nu] []) [shell/mod.nu] "stray: a dir without a mod.nu counts as a module"
}

def --wrapped git [dir: path, ...args: string]: nothing -> string {
    ^git -C $dir -c core.hooksPath=/dev/null -c user.name=test -c user.email=test@localhost -c gpg.program=gpg ...$args
}

def key-create [name: string]: nothing -> string {
    ^gpg --batch --quiet --pinentry-mode loopback --passphrase "" --quick-generate-key $"($name) <($name)@localhost>" ed25519 sign never
    ^gpg --batch --with-colons --list-keys $"($name)@localhost" | lines | where ($it | str starts-with "fpr:") | first | split row ":" | get 9
}

def head [dir: path]: nothing -> string { git $dir rev-parse HEAD | str trim }

# A commit on origin's master, signed by signer (null: unsigned), made in the author clone and pushed.
def origin-commit [author: path, text: string, signer: any]: nothing -> string {
    $"($text)\n" | save --force ($author | path join file)
    git $author add --all
    let sign = if $signer == null { [--no-gpg-sign] } else { [$"--gpg-sign=($signer)"] }
    git $author commit --quiet ...$sign --message $text
    git $author push --quiet origin master
    head $author
}

def refused [checkout: path]: nothing -> string {
    try { sync-pull $checkout; "" } catch {|e| $e.msg }
}

# A bare origin whose first generation the owner signed and pins, and the clone that authors its next ones.
def origin-create [work: path, name: string, owner: string]: nothing -> record<origin: path, author: path> {
    let origin = $work | path join $"($name).git"
    let author = $work | path join $"($name)-author"

    ^git init --quiet --bare --initial-branch master $origin
    ^git clone --quiet $origin $author err> /dev/null
    git $author checkout --quiet -B master
    ^gpg --batch --armor --export $owner | save ($author | path join $KEY_FILE)
    $"SIGNING_KEY_FINGERPRINT=($owner)\nSIGNING_KEY_FILE=($KEY_FILE)\n" | save ($author | path join bootstrap.sh)
    origin-commit $author first $owner | ignore
    {origin: $origin, author: $author}
}

def signature-cases [work: path, owner: string, other: string]: nothing -> nothing {
    let made = origin-create $work origin $owner
    let author = $made.author
    let checkout = $work | path join checkout

    ^git clone --quiet $made.origin $checkout

    let signed = origin-commit $author signed $owner
    sync-pull $checkout
    assert equal (head $checkout) $signed "a head the pinned key signed was not merged"

    for c in [[name signer]; ["unsigned" null] ["signed by another key" $other]] {
        origin-commit $author $c.name $c.signer | ignore
        let message = refused $checkout
        assert ($message | str contains $"is not signed by ($owner)") $"($c.name): ($message | to nuon)"
        assert equal (head $checkout) $signed $"($c.name): the checkout moved"
    }

    # the pinned file holds the other key, the pinned fingerprint the owner's: a good signature of the wrong key
    ^gpg --batch --armor --export $other | save --force ($checkout | path join $KEY_FILE)
    let message = refused $checkout
    assert ($message | str contains $"is not signed by ($owner)") $"another key in the pinned file: ($message | to nuon)"
    assert equal (head $checkout) $signed "another key in the pinned file: the checkout moved"
    git $checkout checkout --quiet -- $KEY_FILE

    let mended = origin-commit $author mended $owner
    sync-pull $checkout
    assert equal (head $checkout) $mended "a signed head after refused ones was not merged"

    git $checkout checkout --quiet --detach
    assert (refused $checkout | str contains "HEAD is not on master") "a detached HEAD pulled"
}

# A commit in a secrets clone, pushed to its origin unless local.
def secrets-commit [clone: path, name: string, --local]: nothing -> string {
    $"($name)\n" | save ($clone | path join $name)
    git $clone add --all
    git $clone commit --quiet --message $name
    if not $local { git $clone push --quiet origin HEAD:master }
    head $clone
}

# A generation on the dotfiles origin that names the secrets revision, signed by signer (null: unsigned).
def generation [author: path, secrets_sha: string, signer: any]: nothing -> nothing {
    git $author update-index --add --cacheinfo $"160000,($secrets_sha),($GITLINK)"
    let sign = if $signer == null { [--no-gpg-sign] } else { [$"--gpg-sign=($signer)"] }
    git $author commit --quiet ...$sign --message $"names ($secrets_sha)"
    git $author push --quiet origin master | ignore
}

def contains [clone: path, sha: string]: nothing -> bool {
    (git $clone merge-base --is-ancestor $sha HEAD | complete).exit_code == 0
}

def push-refused [checkout: path, secrets: path]: nothing -> string {
    try { secrets-push $checkout $secrets | ignore; "" } catch {|e| $e.msg }
}

# b adopts a's secrets commit only because a's signed generation names it, never an unsigned or unnamed one.
def secrets-cases [work: path, owner: string]: nothing -> nothing {
    let made = origin-create $work dotfiles $owner
    let secrets_origin = $work | path join secrets.git

    ^git init --quiet --bare --initial-branch master $secrets_origin
    let a = $work | path join secrets-a
    ^git clone --quiet $secrets_origin $a err> /dev/null
    git $a checkout --quiet -B master
    generation $made.author (secrets-commit $a base) $owner
    let checkout = $work | path join machine-b
    ^git clone --quiet $made.origin $checkout
    let b = $checkout | path join $GITLINK
    ^git clone --quiet $secrets_origin $b
    let intruder = $work | path join secrets-intruder
    ^git clone --quiet $secrets_origin $intruder

    let from_a = secrets-commit $a from-a
    generation $made.author $from_a $owner
    secrets-commit $b from-b --local | ignore
    assert equal (secrets-push $checkout $b) false "a push behind origin's named revision was not rejected"
    secrets-catch-up $checkout $b
    assert equal (secrets-push $checkout $b) true "the rebased backup was rejected"
    assert (contains $b $from_a) "a secrets commit a signed generation names was not adopted"
    assert equal (git $secrets_origin rev-parse master | str trim) (head $b) "the rebased backup was not pushed"

    git $a pull --quiet --rebase origin master
    let next_a = secrets-commit $a next-a
    generation $made.author $next_a $owner
    git $intruder pull --quiet --rebase origin master
    let unnamed = secrets-commit $intruder unnamed
    ^git -C $checkout fetch --quiet --no-recurse-submodules origin
    secrets-catch-up $checkout $b
    assert equal (head $b) $next_a "the fast-forward did not stop at the revision the signed generation names"

    # another sync pushed its secrets but not yet its generation: with nothing of b's own to push, b's sync goes on
    let message = push-refused $checkout $b
    assert equal $message "" "no commit of b's own behind an unnamed one: the push refused"
    assert equal (head $b) $next_a "no commit of b's own behind an unnamed one: the checkout moved"

    let backup = secrets-commit $b backup --local
    let message = push-refused $checkout $b

    assert ($message | str contains $UNNAMED) $"an unnamed secrets commit: ($message | to nuon)"
    assert equal (head $b) $backup "an unnamed secrets commit: the checkout moved"

    generation $made.author $unnamed null
    let message = push-refused $checkout $b
    assert ($message | str contains $"is not signed by ($owner)") $"an unsigned generation: ($message | to nuon)"
    assert equal (head $b) $backup "an unsigned generation: the checkout moved"
    assert (not (contains $b $unnamed)) "a secrets commit no signed generation names was adopted"
}

# A staged new file counts as changed, a deletion does not; under keys/ only files without git-crypt's header report.
def backup-cases [work: path]: nothing -> nothing {
    let repo = $work | path join backup
    ^git init --quiet --initial-branch master $repo
    mkdir ($repo | path join keys) ($repo | path join state)
    "old\n" | save ($repo | path join state gone)
    "old\n" | save ($repo | path join state kept)
    git $repo add --all
    git $repo commit --quiet --message first
    rm ($repo | path join state gone)
    "new\n" | save --force ($repo | path join state kept)
    "token\n" | save ($repo | path join staged.env)
    git $repo add staged.env
    "note\n" | save ($repo | path join untracked.txt)
    assert equal (secrets-changed $repo | sort) [staged.env state/kept untracked.txt] "changed files"

    $GITCRYPT_BLOB | save --raw ($repo | path join keys locked)
    "token\n" | save ($repo | path join keys clear)
    "" | save ($repo | path join keys empty)
    git $repo add --all
    assert equal (secrets-staged-clear $repo | sort) [keys/clear keys/empty] "staged files under keys/ in clear"
}

# A key gpg cannot sign with stands in for a declined prompt: false, HEAD where it was, the change still staged.
def unsigned-cases [work: path, owner: string]: nothing -> nothing {
    let repo = $work | path join unsigned
    mkdir $repo
    git $repo init --quiet
    "one\n" | save ($repo | path join file)
    git $repo add file
    git $repo commit --quiet -m "Generation: 1"
    let before = head $repo
    "two\n" | save --force ($repo | path join file)
    git $repo add file
    let missing = $owner | str replace --regex '.$' (if ($owner | str ends-with "0") { "1" } else { "0" })
    assert equal (generation-commit $repo $missing) false "an unsigned generation reports false"
    assert equal (head $repo) $before "an unsigned generation commits nothing"
    assert equal (git $repo diff --cached --name-only | str trim) "file" "an unsigned generation leaves the tree staged"
    assert equal (generation-commit $repo $owner) true "a signed generation commits"
    assert equal (git $repo log -1 --format=%s | str trim) "Generation: 2" "the next generation's number"
}

# A machine: the dotfiles clone with its secrets clone inside, whose signer refuses once signatures-left reads 0.
def machine-create [work: path, name: string, origin: path, secrets_origin: path]: nothing -> record {
    let repo = $work | path join $name
    let secrets = $repo | path join $GITLINK
    let left = $work | path join $"($name)-signatures-left"
    let signer = $work | path join $"($name)-gpg"

    ^git clone --quiet $origin $repo
    ^git clone --quiet $secrets_origin $secrets
    $"#!/bin/sh
case \"$*\" in *-bsau*)
    n=$\(cat '($left)'\)
    [ \"$n\" -gt 0 ] || { echo 'gpg: signing failed: Timeout' >&2; exit 2; }
    echo $\(\(n - 1\)\) > '($left)' ;;
esac
exec gpg \"$@\"
" | save $signer
    ^chmod 755 $signer
    git $repo config gpg.program $signer
    {name: $name, repo: $repo, secrets: $secrets, left: $left}
}

# A new file in the machine's repo and secrets, staged as sync-commit leaves them, published with so many signatures.
def machine-publish [machine: record, owner: string, change: string, signatures: int]: nothing -> string {
    $"($signatures)" | save --force $machine.left

    if $change != "" {
        secrets-commit $machine.secrets $"secret-($change)" --local | ignore
        $"($change)\n" | save ($machine.repo | path join $change)
    }

    ^git -C $machine.repo -c advice.addEmbeddedRepo=false add .
    try { generation-publish $machine.repo $owner --changed --secrets-backed-up; "" } catch {|e| $e.msg }
}

# Origin never holds a secrets commit no signed generation names, whatever stops a sync on its way out.
def publish-cases [work: path, owner: string]: nothing -> nothing {
    let made = origin-create $work publish $owner
    let secrets_origin = $work | path join publish-secrets.git
    ^git init --quiet --bare --initial-branch master $secrets_origin
    let seed = $work | path join publish-seed
    ^git clone --quiet $secrets_origin $seed err> /dev/null
    git $seed checkout --quiet -B master
    # generated-refresh's dot internal gen, with nothing to generate
    mkdir ($made.author | path join scripts lib)
    "def --wrapped main [...args] {}\n" | save ($made.author | path join scripts lib internal.nu)
    git $made.author add scripts
    generation $made.author (secrets-commit $seed base) $owner

    let origin_secrets = {|| git $secrets_origin rev-parse master | str trim }
    let origin_named = {|| git $made.origin rev-parse $"master:($GITLINK)" | str trim }
    let a = machine-create $work machine-one $made.origin $secrets_origin
    let b = machine-create $work machine-two $made.origin $secrets_origin

    let before = {secrets: (do $origin_secrets), repo: (head $a.repo)}
    assert equal (machine-publish $a $owner one 0) "" "an unanswered signature is no error"
    assert equal {secrets: (do $origin_secrets), repo: (head $a.repo)} $before "an unanswered signature: something left the machine"

    # b, not held up by a, publishes first; a's next run finds origin moved
    assert equal (machine-publish $b $owner two 1) "" "beside an unanswered signature elsewhere"
    let from_b = do $origin_secrets
    assert equal (do $origin_named) $from_b "b's generation names its secrets"

    # signed once, then origin has moved and the second signature stays out
    assert equal (machine-publish $a $owner "" 1) "" "an unanswered second signature is no error"
    assert equal (do $origin_secrets) $from_b "an unanswered second signature: the secrets went out"

    assert equal (machine-publish $a $owner "" 1) "" "the next run"
    assert equal (do $origin_named) (do $origin_secrets) "origin's generation names origin's secrets"
    assert (contains $a.secrets $from_b) "a's secrets were not put on b's"
    assert equal (git $a.repo ls-files one two | lines) [one two] "a's generation holds both machines' changes"
    git $made.origin verify-commit master

    # both changed: b signs, finds origin moved, catches up, signs again
    assert equal (machine-publish $b $owner three 2) "" "a sync behind origin"
    assert equal (do $origin_named) (do $origin_secrets) "caught up: origin's generation names origin's secrets"
    assert equal (git $b.repo ls-files one two three | lines) [one three two] "caught up: every change is in"

    let published = head $b.repo
    git $b.secrets remote set-url origin ($work | path join gone.git)
    let message = machine-publish $b $owner four 1
    assert ($message | str contains "secrets: push failed") $"an unreachable secrets origin: ($message | to nuon)"
    assert equal (head $b.repo) $published "an unreachable secrets origin: the generation naming the lost push stayed"
    assert ("four" in (git $b.repo diff --cached --name-only | lines)) "an unreachable secrets origin: the change is not staged"
}

# What generation-publish says when it refuses with nothing new to sign.
def publish-refused [repo: path, owner: string]: nothing -> string {
    try { generation-publish $repo $owner; "" } catch {|e| $e.msg }
}

# An unsigned head of a checkout's own never reaches origin, and the way out each message names ends in a signed one.
def own-commit-cases [work: path, owner: string]: nothing -> nothing {
    let made = origin-create $work own $owner
    let checkout = $work | path join own-checkout
    ^git clone --quiet $made.origin $checkout
    let published = {|| git $made.origin rev-parse master | str trim }
    let commit = {|name: string|
        $"($name)\n" | save ($checkout | path join $name)
        git $checkout add --all
        git $checkout commit --quiet --no-gpg-sign --message $name
    }

    let before = do $published
    assert equal (publish-refused $checkout $owner) "" "a checkout level with origin was refused"
    do $commit unsigned
    let message = publish-refused $checkout $owner
    assert ($message | str contains $"is not signed by ($owner)") $"an unsigned commit of its own: ($message | to nuon)"
    assert equal (do $published) $before "an unsigned commit of its own reached origin"
    ^nu --no-config-file -c ($message | parse --regex 'sign it with (?<command>.*), then' | get 0.command)
    assert equal (publish-refused $checkout $owner) "" "the commit signed as the message says was refused"
    assert equal (do $published) (head $checkout) "the signed commit was not pushed"

    # pre-push runs for the dry run, then for the push, which fails once
    let hook = $checkout | path join .git hooks pre-push
    let calls = $work | path join own-pushes
    $"#!/bin/sh\necho x >> '($calls)'\n[ $\(wc -l < '($calls)'\) -ne 2 ]\n" | save --force $hook
    ^chmod 755 $hook
    git $checkout commit --quiet --allow-empty $"--gpg-sign=($owner)" --message retried
    assert equal (publish-refused $checkout $owner) "" "a push that failed once was not tried again"
    assert equal (open --raw $calls | lines | length) 3 "a push that failed once: its tries"
    assert equal (do $published) (head $checkout) "a push that failed once did not reach origin"
    rm $hook

    git $made.author pull --quiet --ff-only origin master
    origin-commit $made.author ahead $owner | ignore
    do $commit diverged
    let message = refused $checkout
    assert ($message | str contains "diverged from origin") $"a diverged checkout: ($message | to nuon)"
    ^nu --no-config-file -c ($message | parse --regex 'origin: (?<command>git .*)$' | get 0.command)
    assert equal (publish-refused $checkout $owner) "" "the head rebased as the message says was refused"
    git $made.origin verify-commit master | ignore
}

# A sync with the secrets locked names no secrets commit it does not push, and a pull that meets one says what is wrong.
def unpushed-secrets-cases [work: path, owner: string]: nothing -> nothing {
    let made = origin-create $work unpushed $owner
    let secrets_origin = $work | path join unpushed-secrets.git
    ^git init --quiet --bare --initial-branch master $secrets_origin
    let seed = $work | path join unpushed-seed
    ^git clone --quiet $secrets_origin $seed err> /dev/null
    git $seed checkout --quiet -B master
    let base = secrets-commit $seed base
    generation $made.author $base $owner

    let a = machine-create $work unpushed-one $made.origin $secrets_origin
    let b = machine-create $work unpushed-two $made.origin $secrets_origin
    let staged = {|| git $a.repo rev-parse $":($GITLINK)" | str trim }
    let local = secrets-commit $a.secrets local --local
    "edit\n" | save ($a.repo | path join edit)

    tree-stage $a.repo
    assert equal (git $a.repo diff --cached --name-only | lines) [edit] "locked secrets: the unpushed commit was staged"
    tree-stage $a.repo --secrets-backed-up
    assert equal (do $staged) $local "backed up secrets: their commit was not staged"

    generation $made.author $local $owner
    let message = refused $b.repo
    assert ($message | str contains $"names ($local), which the secrets origin does not hold") $"a revision nobody pushed: ($message | to nuon)"
    assert equal (head $b.secrets) $base "a revision nobody pushed: the secrets moved"

    # a refused run left the gitlink staged while another machine published its own
    let theirs = secrets-commit $seed theirs
    generation $made.author $theirs $owner
    sync-pull $a.repo
    assert equal (git $a.repo ls-files --unmerged | str trim) "" "a staged gitlink conflicted with the pulled one"
    assert ($a.repo | path join edit | path exists) "a staged gitlink: the pull lost an edit"
    assert ((contains $a.secrets $theirs) and (git $a.secrets log --format=%s | str contains local)) "a staged gitlink: a secrets commit is missing"
}

def main []: nothing -> nothing {
    stray-cases
    # short: gpg-agent's socket path has to fit sun_path
    let work = mktemp --directory --tmpdir dot-sync-XXXXXX
    let gnupg = $work | path join gnupg

    mkdir $gnupg
    ^chmod 700 $gnupg

    let outcome = try {
        # sync.nu's own git calls carry no -c: a rebase needs a committer
        let identity = {GIT_AUTHOR_NAME: test, GIT_AUTHOR_EMAIL: test@localhost, GIT_COMMITTER_NAME: test, GIT_COMMITTER_EMAIL: test@localhost}

        # a profile with the secrets capability, whoever runs the test
        let profile = $work | path join profile.nuon
        "{capabilities: [secrets]}\n" | save $profile

        let env_test = {
            PROFILE_FILE: $profile, GNUPGHOME: $gnupg, GIT_CONFIG_GLOBAL: /dev/null, GIT_CONFIG_SYSTEM: /dev/null
            DOT_RUN_FILE: "", FAILURES_FILE: "", DOT_LOG: ERROR
        } | merge $identity

        with-env $env_test {
            let checked = try {
                backup-cases $work
                let owner = key-create owner
                signature-cases $work $owner (key-create other)
                secrets-cases $work $owner
                unsigned-cases $work $owner
                publish-cases $work $owner
                own-commit-cases $work $owner
                unpushed-secrets-cases $work $owner
                null
            } catch {|e| $e }

            ^gpgconf --kill all | complete | ignore
            # the keyring's socket dir under the runtime dir outlives its home otherwise
            ^gpgconf --remove-socketdir | complete | ignore
            if $checked != null { error make $checked }
        }

        null
    } catch {|e| $e }

    rm --recursive --force $work
    if $outcome != null { error make $outcome }
}
