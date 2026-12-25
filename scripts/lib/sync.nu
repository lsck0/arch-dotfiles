# The git half of dot sync: verified pull, regenerated files, signed generation commit, push with retry.

use log.nu *
use secrets.nu [secret-is-plaintext secret-bytes-locked secrets-keys-chmod secrets-wanted OWNER_WITNESS]
use state.nu [dir-create state-dir]
use gate.nu [lint-stray]
use system.nu [bootstrap-const signature-signer FINGERPRINT_VALUE]
use proc.nu [succeeds]
use ../../configs/base/boot/luks/scripts/luks-root.nu [luks-root-partition luks-header-name]

const BRANCH = "master"
const PUSH_TRIES = 3
const PUSH_REJECTED = "! [rejected]"
# between tries of the last push, once the secrets are out and a lost network would leave no generation naming them
const PUSH_BACKOFF = 2sec
const SECRETS_GITLINK = "configs/secrets"
const LUKS_HEADER_MAX_AGE_DAYS = 90

# Fails unless HEAD is on master: a detached HEAD would commit off it and the push would fail.
export def sync-branch-check [repo: path]: nothing -> nothing {
    if (try { ^git -C $repo symbolic-ref -q --short HEAD | str trim } catch { "" }) != $BRANCH {
        error make {msg: $"HEAD is not on ($BRANCH), go back with: git switch ($BRANCH)"}
    }
}

# origin's head must carry the owner's signature (throwaway keyring): root runs it next.
def origin-verified [repo: path]: nothing -> nothing {
    let rev = $"origin/($BRANCH)"
    let key = $repo | path join (bootstrap-const $repo SIGNING_KEY_FILE)

    if (signature-signer $key [git -C $repo verify-commit --raw $rev]) != (fingerprint $repo) {
        error make {msg: $"($rev) is not signed by (fingerprint $repo), nothing merged: check git -C ($repo) log ($rev)"}
    }
}

# Fast-forwards with local edits autostashed; conflicts stop the run, the submodule is skipped without secrets.
export def sync-pull [repo: path]: nothing -> nothing {
    sync-branch-check $repo
    origin-fetch $repo
    origin-merge $repo $"git merge --ff-only failed: ($BRANCH) diverged from origin: (rebase-command $repo)"
    secrets-follow $repo
}

# The secrets revision rev's tree records, null without one.
def secrets-recorded [repo: path, rev: string]: nothing -> any {
    ^git -C $repo ls-tree $rev $SECRETS_GITLINK | parse --regex '^\S+ commit (?<sha>[0-9a-f]+)' | get --optional 0.sha
}

def secrets-follow [repo: path]: nothing -> nothing {
    let secrets = $repo | path join configs secrets
    if not (secrets-wanted) or not ($secrets | path join .git | path exists) { return }
    secrets-follow-recorded $repo $secrets
    secrets-keys-chmod $secrets
}

def secrets-follow-recorded [repo: path, secrets: path]: nothing -> nothing {
    let recorded = secrets-recorded $repo HEAD
    let current = ^git -C $secrets rev-parse HEAD | str trim

    if $recorded == null or $recorded == $current { return }

    if not (succeeds git -C $secrets cat-file -e $"($recorded)^{commit}") {
        try {
            ^git -C $secrets fetch --quiet origin
        } catch {
            error make {msg: "secrets: fetch failed, the pulled generation names a revision this checkout lacks"}
        }

        if not (succeeds git -C $secrets cat-file -e $"($recorded)^{commit}") {
            error make {msg: ($"secrets: the pulled generation names ($recorded), which the secrets origin does not hold: "
                + "dot sync, with the secrets unlocked, on the machine that signed it pushes it")}
        }
    }

    if (succeeds git -C $secrets merge-base --is-ancestor $recorded $current) { return }

    if not (succeeds git -C $secrets merge-base --is-ancestor $current $recorded) {
        if (^git -C $secrets status --porcelain | str trim | is-not-empty) {
            error make {msg: $"secrets: ($current) and the pulled ($recorded) diverged and ($secrets) has uncommitted edits"}
        }

        if not (succeeds git -C $secrets rebase --quiet $recorded) {
            # a rebase that never started has nothing to abort
            ^git -C $secrets rebase --abort | complete | ignore
            error make {msg: $"secrets: ($current) and the pulled ($recorded) changed the same file, merge them in ($secrets)"}
        }

        return
    }

    try { ^git -C $secrets checkout --quiet $recorded } catch {
        error make {msg: $"secrets: local edits conflict with the pulled revision ($recorded), commit or move them in ($secrets)"}
    }
}

def fingerprint [repo: path]: nothing -> string {
    bootstrap-const $repo SIGNING_KEY_FINGERPRINT $FINGERPRINT_VALUE
}

# Whether gpg holds the secret key bootstrap.sh's SIGNING_KEY_FINGERPRINT names.
export def sync-can-sign [repo: path]: nothing -> bool {
    succeeds gpg --batch --list-secret-keys (fingerprint $repo)
}

# The changed secrets files a commit would store unencrypted: all but keys/, state/, git-crypt's own and module files.
export def secrets-stray [changed: list<string>, modules: list<string>]: nothing -> list<string> {
    $changed | where {|f|
        let parts = $f | path split
        let module = ($parts | length) > 1 and $parts.0 in $modules
        $parts.0 not-in [keys state .git-crypt] and $f != .gitattributes and not $module
    }
}

# The files a commit of the secrets checkout would add or change: staged, unstaged and untracked, deletions left out.
export def secrets-changed [secrets: path]: nothing -> list<string> {
    ^git -C $secrets status --porcelain -z --untracked-files=all --no-renames | split row (char nul)
    | where ($it | str length) > 3 | each { str substring 3.. }
    | where {|f| $secrets | path join $f | path exists }
}

# The staged files under keys/ git-crypt did not encrypt, as when .gitattributes lost its filter line.
export def secrets-staged-clear [secrets: path]: nothing -> list<string> {
    ^git -C $secrets diff --cached --name-only -z --no-renames --diff-filter=d -- keys | split row (char nul)
    | where {|f| $f != "" and not (^git -C $secrets cat-file blob $":($f)" | into binary | secret-bytes-locked) }
}

def secrets-plaintext-guard [secrets: path]: nothing -> nothing {
    let changed = secrets-changed $secrets
    let modules = $changed | each { path split | first } | uniq | where {|d| $secrets | path join $d mod.nu | path exists }
    let stray = secrets-stray $changed $modules

    if ($stray | is-not-empty) {
        error make {msg: ($"secrets: ($stray | str join ' ') would be committed unencrypted: "
            + $"move it under configs/secrets/keys/ \(a credential\) or state/")}
    }
}

# Commits the submodule's changes; gitleaks reads its plaintext with the repo's config, which skips keys/.
def secrets-commit [secrets: path, gitleaks_config: path, --no-verify]: nothing -> nothing {
    if (^git -C $secrets status --porcelain | str trim | is-empty) { return }
    secrets-plaintext-guard $secrets
    ^git -C $secrets add -A
    let clear = secrets-staged-clear $secrets

    if ($clear | is-not-empty) {
        ^git -C $secrets reset --quiet
        error make {msg: ($"secrets: ($clear | str join ' ') would be committed in clear, nothing committed: "
            + $"check ($secrets)/.gitattributes and git -C ($secrets) crypt status")}
    }

    if not $no_verify {
        try { do { cd $secrets; ^gitleaks git --staged --redact --no-banner --config $gitleaks_config } } catch {
            ^git -C $secrets reset --quiet
            error make {msg: ("secrets: gitleaks found a credential outside keys/, nothing committed: "
                + "move it under configs/secrets/keys/ (dot sync --no-verify overrides)")}
        }
    }

    ^git -C $secrets commit -m "chore(sync): back up live app state"
}

# The secrets revision a signed generation names, fetched; never origin's head, whose unsigned commits would reach root.
def secrets-named [repo: path, secrets: path]: nothing -> string {
    origin-verified $repo
    let named = secrets-recorded $repo $"origin/($BRANCH)"
    if $named == null { error make {msg: $"secrets: origin/($BRANCH) records no ($SECRETS_GITLINK)"} }
    let fetched = ^git -C $secrets fetch --quiet origin | complete

    if not (succeeds git -C $secrets cat-file -e $"($named)^{commit}") {
        error make {msg: $"secrets: origin's generation names ($named), which the secrets origin does not hold: (error-brief $fetched.stderr)"}
    }

    $named
}

# git's own fatal/error line, past git-lfs's harmless locking-api warning, and a remote's remote: and rejected lines
def push-error [stderr: string]: nothing -> string {
    let why = $stderr | lines | where $it =~ '^(fatal|error|remote): |\[remote rejected\]' | str join " " | str trim
    if $why == "" { error-brief $stderr } else { $why }
}

# Whether origin took the push, or with --dry-run would; a rejected one is false, any other failure raises as what.
def --wrapped push-accepted [what: string, dir: path, ...args: string]: nothing -> bool {
    let push = ^git -C $dir push ...$args | complete
    if $push.exit_code == 0 { return true }
    if not ($push.stderr | str contains $PUSH_REJECTED) { error make {msg: $"($what): (push-error $push.stderr)"} }
    false
}

# push-accepted for the generation, a failure other than a reject tried again before it raises.
def generation-push [repo: path]: nothing -> bool {
    for attempt in 1..$PUSH_TRIES {
        let accepted = try { push-accepted "push failed, nothing rewound" $repo --no-recurse-submodules } catch {|e|
            if $attempt == $PUSH_TRIES { error make {msg: $e.msg} }
            null
        }

        if $accepted != null { return $accepted }
        sleep $PUSH_BACKOFF
    }

    false
}

# Pushes the secrets checkout: false when origin's signed generation names commits it lacks (secrets-catch-up adopts
# them), an error when origin holds commits no signed generation names.
export def secrets-push [repo: path, secrets: path]: nothing -> bool {
    if (push-accepted "secrets: push failed" $secrets origin $"HEAD:($BRANCH)") { return true }
    origin-fetch $repo
    let named = secrets-named $repo $secrets
    # nothing of its own to push
    if (succeeds git -C $secrets merge-base --is-ancestor HEAD $named) { return true }

    if (succeeds git -C $secrets merge-base --is-ancestor $named HEAD) {
        error make {msg: ("secrets origin holds commits no signed generation names, nothing adopted: "
            + $"finish the dot sync that pushed them, or inspect git -C ($secrets) log origin/($BRANCH)")}
    }

    false
}

# Puts the secrets checkout on the revision origin's signed generation names, its own commits rebased on top;
# origin-fetch ran before.
export def secrets-catch-up [repo: path, secrets: path]: nothing -> nothing {
    let named = secrets-named $repo $secrets
    if (succeeds git -C $secrets merge-base --is-ancestor $named HEAD) { return }

    if (succeeds git -C $secrets merge-base --is-ancestor HEAD $named) {
        if (succeeds git -C $secrets merge --ff-only --quiet $named) { return }
        error make {msg: ($"secrets: local edits in ($secrets) conflict with origin's ($named), nothing committed; "
            + "reconcile them, then dot sync again")}
    }

    if not (succeeds git -C $secrets rebase $named) {
        ^git -C $secrets rebase --abort | complete | ignore
        error make {msg: $"secrets: this machine's backup and origin's ($named) changed the same file, resolve it in ($secrets)"}
    }
}

# Commits secrets and the signed generation and publishes both; --no-verify skips dot test check and both gitleaks runs.
export def sync-commit [repo: path, --no-verify]: nothing -> nothing {
    sync-branch-check $repo
    let fpr = fingerprint $repo

    if not (sync-can-sign $repo) {
        error make {msg: $"no secret key ($fpr) to sign with, so no generation from this machine: dot secrets unlock && dot apply --user imports it"}
    }

    ^nu --no-config-file ($repo | path join scripts lib internal.nu) backup
    luks-header-sync $repo
    let secrets = $repo | path join configs secrets
    let secrets_backed_up = (secrets-wanted) and (secret-is-plaintext ($repo | path join $OWNER_WITNESS))
    if $secrets_backed_up { secrets-commit $secrets ($repo | path join .gitleaks.toml) --no-verify=$no_verify }

    origin-fetch $repo
    origin-merge $repo (sync-diverged $repo)
    generated-refresh $repo
    # not behind --no-verify: `git add .` would put whatever a tool left in the checkout into a signed generation
    let stray = lint-stray $repo
    if ($stray | is-not-empty) { error make {msg: $"nothing committed:\n($stray | str join "\n")"} }
    tree-stage $repo --secrets-backed-up=$secrets_backed_up
    let changed = not (succeeds git -C $repo diff --cached --quiet)

    if not $changed {
        log-info "sync: nothing changed, no new generation"
    } else {
        let broken = ^git -C $repo ls-files -z '*.sh' | split row (char nul) | where $it != ""
            | par-each {|f| if not (succeeds bash -n ($repo | path join $f)) { $f } } | compact
        if ($broken | is-not-empty) { error make {msg: $"does not parse, nothing committed: ($broken | str join ' ')"} }

        if not $no_verify {
            try {
                ^nu --no-config-file ($repo | path join scripts dot.nu) test check
            } catch {
                error make {msg: "dot test check found a problem, nothing committed (dot sync --no-verify overrides)"}
            }
            try {
                do { cd $repo; ^gitleaks git --staged --redact --no-banner }
            } catch {
                error make {msg: "gitleaks found a secret in the staged tree, nothing committed (dot sync --no-verify overrides)"}
            }
        }
    }

    generation-publish $repo $fpr --changed=$changed --secrets-backed-up=$secrets_backed_up
}

# Signs the staged generation, when changed, and pushes the secrets, then it; a reject catches up with origin and signs
# anew. The secrets go out only under a signature and once origin would take the generation: another machine cannot
# adopt a secrets commit no signed generation names, so an unanswered YubiKey here would stop its sync.
export def generation-publish [repo: path, fpr: string, --changed, --secrets-backed-up]: nothing -> nothing {
    let secrets = $repo | path join $SECRETS_GITLINK
    if not $changed { head-signed-check $repo $fpr }
    mut tries = 0

    while true {
        if $changed and not (generation-commit $repo $fpr) { return }

        let ready = try {
            let accepted = push-accepted "push failed, nothing committed" $repo --dry-run --no-recurse-submodules
            $accepted and (not $secrets_backed_up or (secrets-push $repo $secrets))
        } catch {|e|
            # left committed, it would name a secrets revision origin lacks
            if $changed { ^git -C $repo reset --soft HEAD~1 }
            error make {msg: $e.msg}
        }

        if $ready and (generation-push $repo) { return }
        if $changed { ^git -C $repo reset --soft HEAD~1 }
        $tries += 1
        if $tries > $PUSH_TRIES { error make {msg: $"push still rejected after ($PUSH_TRIES) retries"} }
        origin-fetch $repo
        if $secrets_backed_up or ((secrets-wanted) and ($secrets | path join .git | path exists)) { secrets-catch-up $repo $secrets }
        # a clean tree makes no stash entry, and popping then would apply an older sync's leftover one
        let stash_before = stash-top $repo
        # the gitlink stays out: popped over the one origin's generation moved, it conflicts; `git add .` stages it anew
        ^git -C $repo reset --quiet -- $SECRETS_GITLINK
        ^git -C $repo stash push --quiet --include-untracked -- . $":\(exclude\)($SECRETS_GITLINK)"
        let stashed = (stash-top $repo) != $stash_before

        try { origin-merge $repo (sync-diverged $repo) } catch {|e|
            error make {msg: $"($e.msg)\nthis machine's changes are stashed, not lost: git -C ($repo) stash pop, then dot sync again"}
        }

        if $stashed and not (succeeds git -C $repo stash pop --quiet) {
            error make {msg: ("the stashed changes conflict with origin's generation; "
                + $"they stay in `git -C ($repo) stash list`, resolve them, then dot sync again")}
        }

        generated-refresh $repo
        tree-stage $repo --secrets-backed-up=$secrets_backed_up
    }
}

# Stages the whole tree. Only a run that backs the secrets up pushes them: any other leaves the gitlink where HEAD has
# it, or the generation could name a secrets commit no other machine can fetch.
export def tree-stage [repo: path, --secrets-backed-up]: nothing -> nothing {
    ^git -C $repo add .
    if $secrets_backed_up or (succeeds git -C $repo diff --cached --quiet -- $SECRETS_GITLINK) { return }
    ^git -C $repo reset --quiet -- $SECRETS_GITLINK
    log-warn "sync: the secrets are locked, so their new commits stay on this machine until a dot sync with them unlocked"
}

def stash-top [repo: path]: nothing -> string {
    ^git -C $repo rev-parse --quiet --verify refs/stash | complete | get stdout | str trim
}

# dot internal gen on the tree about to be staged, after any catch-up merge, so no generation carries a stale file.
def generated-refresh [repo: path]: nothing -> nothing {
    let internal = $repo | path join scripts lib internal.nu
    let run = ^nu --no-config-file $internal gen | complete

    if $run.exit_code != 0 { error make {msg: $"dot internal gen failed, nothing committed: ($run.stdout + $run.stderr | str trim)"} }
    # gen leaves a module that does not parse out of mirror/packages.txt without failing; only --check refuses it
    let check = ^nu --no-config-file $internal gen --check | complete
    if $check.exit_code != 0 { error make {msg: $"dot internal gen --check failed, nothing committed: ($check.stdout + $check.stderr | str trim)"} }
}

# Signs and commits the next generation; false when no signature was given, the person's choice to push later.
export def generation-commit [repo: path, fpr: string]: nothing -> bool {
    let last = ^git -C $repo log --format=%s | parse --regex '(?m)^Generation: (?<n>\d+)' | get --optional 0.n | default "0" | into int
    let run = ^git -C $repo -c gpg.format=openpgp commit $"-S($fpr)" -m $"Generation: ($last + 1)" | complete

    print --raw $run.stdout
    if $run.exit_code == 0 { return true }
    let why = $run.stderr | lines | where $it =~ '^gpg: ' | uniq | str join " / "
        | default --empty ($run.stderr | str trim | lines | last 2 | str join " / ")
    log-warn ($"sync: Generation ($last + 1) not signed \(($why)\): applied, but nothing committed or pushed; "
        + "the tree stays staged for the next dot sync")
    false
}

def luks-header-path [repo: path]: nothing -> path {
    $repo | path join configs secrets keys (luks-header-name)
}

def luks-header-checked-stamp []: nothing -> path {
    state-dir | path join $"luks-header-checked-(sys host | get hostname)"
}

# The stamp lives outside git: an unchanged header makes no commit to date it by.
def luks-header-due [header: path]: nothing -> bool {
    if not ($header | path exists) { return true }
    let stamp = luks-header-checked-stamp
    if not ($stamp | path exists) { return true }
    let touched = open --raw $stamp | str trim | into int | $in * 1sec + 1970-01-01
    (date now) - $touched > ($LUKS_HEADER_MAX_AGE_DAYS * 1day)
}

# Root re-backs up a missing or stale LUKS header; skipped off LUKS or while secrets are locked.
export def luks-header-sync [repo: path]: nothing -> nothing {
    if (luks-root-partition) == null { return }
    if $env.DOT_SYSTEM? == "skip" { return }
    if not (secret-is-plaintext ($repo | path join $OWNER_WITNESS)) { return }

    try {
        if not (luks-header-due (luks-header-path $repo)) { return }
        ^nu --no-config-file ($repo | path join configs base boot luks scripts header-backup.nu)
        let stamp = luks-header-checked-stamp
        dir-create ($stamp | path dirname)
        (date now | format date "%s") | save --force $stamp
    } catch {|e| log-warn $"luks header backup: ($e.msg)" }
}

def origin-fetch [repo: path]: nothing -> nothing {
    try { ^git -C $repo fetch --quiet --no-recurse-submodules origin } catch { error make {msg: "git fetch failed: offline?"} }
    origin-verified $repo
}

def sync-diverged [repo: path]: nothing -> string {
    $"($BRANCH) diverged from origin while syncing, nothing committed: (rebase-command $repo)"
}

# The way out of a diverged branch; a rebase signs nothing by itself, and an unsigned head stops every machine's sync.
def rebase-command [repo: path]: nothing -> string {
    $"git -C ($repo) pull --rebase --autostash --gpg-sign=(fingerprint $repo)"
}

# Fails when commits of this checkout's own end in one the pinned key did not sign: published, it would stop every
# machine's sync, and signing it is for the person who made it.
def head-signed-check [repo: path, fpr: string]: nothing -> nothing {
    if (^git -C $repo rev-list --count $"origin/($BRANCH)..HEAD" | into int) == 0 { return }
    let key = $repo | path join (bootstrap-const $repo SIGNING_KEY_FILE)

    if (signature-signer $key [git -C $repo verify-commit --raw HEAD]) != $fpr {
        let head = ^git -C $repo log -1 --format='%h "%s" by %an' | str trim
        error make {msg: ($"HEAD, ($head), is not signed by ($fpr), nothing pushed: "
            + $"sign it with git -C ($repo) commit --amend --no-edit --gpg-sign=($fpr), then dot sync again")}
    }
}

def origin-merge [repo: path, diverged: string]: nothing -> nothing {
    # a refused run leaves the gitlink staged, and an autostash of it conflicts with the one origin's generation moved;
    # secrets-follow reads the checkout, and tree-stage stages it anew
    ^git -C $repo reset --quiet -- $SECRETS_GITLINK
    try { ^git -C $repo merge --ff-only --autostash $"origin/($BRANCH)" } catch { error make {msg: $diverged} }

    # a conflicting autostash pop still exits 0 and leaves markers that `git add .` would commit
    let conflicted = ^git -C $repo diff --name-only --diff-filter=U | lines

    if ($conflicted | is-not-empty) {
        error make {msg: ($"origin's generation and this machine's changes conflict in ($conflicted | str join ', '), nothing committed; "
            + $"resolve them in ($repo) \(the stash is kept\), then dot sync again")}
    }
}
