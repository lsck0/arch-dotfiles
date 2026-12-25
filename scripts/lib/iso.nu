# The install iso: releng plus mirror/iso and the [lsck0] repo; the stub verifies master at install.

use std/assert
use log.nu *
use state.nu [xdg tmp-dir-run]
use cli.nu [root-runner]
use system.nu [bootstrap-const signature-signer FINGERPRINT_VALUE]
use homelab.nu [LSCK0_SERVER_PLACEHOLDER lsck0-section]
use ../../platforms/homelab.nu [HOMELAB]

const REPO = path self ../..
const RELENG = "/usr/share/archiso/configs/releng"
const OVERLAY = "mirror/iso"
const APPEND_SUFFIX = ".append"
const PACMAN_CONF = "configs/base/pacman/config/pacman.conf"
const LSCK0_KEY = "configs/base/pacman/config/archrepo.asc"
const KEYRING_DIR = "usr/share/pacman/keyrings"
const TRUST_DIR = "usr/share/lsck0"
const ISO_NAME = "archlinux-lsck0"
const ISO_ARCH = "x86_64"
export const ISO_LATEST = $"($ISO_NAME)-latest-($ISO_ARCH).iso"
const ISO_PATTERN = $'^($ISO_NAME)-\d{4}\.\d{2}\.\d{2}-($ISO_ARCH)\.iso$'
const WORK_DEFAULT = "dotfiles-iso"
const PROFILE_DIR = "profile"

def --wrapped as-root [...argv: string]: nothing -> nothing {
    assert ($argv | is-not-empty) "as-root: no command, root's prompt would come for nothing"
    if (is-admin) { run-external ...$argv; return }
    let runner = root-runner
    if $runner == null { error make {msg: "iso: root needed: run it at a terminal or in the graphical session"} }
    run-external $runner ...$argv
}

def trust-write [dir: path]: nothing -> nothing {
    let url = bootstrap-const $REPO DOTFILES_URL
    let key = $REPO | path join (bootstrap-const $REPO SIGNING_KEY_FILE)
    assert ($url | str starts-with "https://") $"trust-write: the stub would clone ($url) without tls"
    assert ($key | path exists) $"trust-write: bootstrap.sh names ($key), which the checkout does not have"

    mkdir $dir
    cp $key ($dir | path join signing-key.asc)

    {
        url: $url
        fingerprint: (bootstrap-const $REPO SIGNING_KEY_FINGERPRINT $FINGERPRINT_VALUE)
    } | to nuon | save --force ($dir | path join trust.nuon)
}

def keyring-write [dir: path]: nothing -> nothing {
    let key = $REPO | path join $LSCK0_KEY
    let fingerprint = tmp-dir-run {|gnupg|
        ^gpg --homedir $gnupg --show-keys --with-colons $key | lines | parse "fpr:{rest}" | get 0.rest | split row ":" | get 8
    }

    if $fingerprint != $HOMELAB.mirror.isoSigner {
        error make {msg: $"iso: ($LSCK0_KEY) is ($fingerprint), the lab's signer is ($HOMELAB.mirror.isoSigner)"}
    }
    mkdir $dir
    cp $key ($dir | path join lsck0.gpg)
    $"($fingerprint):4:\n" | save --force ($dir | path join lsck0-trusted)
}

def pacman-live [releng_conf: path]: nothing -> string {
    let section = open --raw ($REPO | path join $PACMAN_CONF) | lsck0-section | str replace $LSCK0_SERVER_PLACEHOLDER $HOMELAB.mirror.lsck0
    assert ($section | is-not-empty) $"pacman-live: ($PACMAN_CONF) has no [lsck0] section, the iso would not find its packages"
    assert not ($section | str contains $LSCK0_SERVER_PLACEHOLDER) "pacman-live: a second server placeholder in the [lsck0] section"
    $"(open --raw $releng_conf | str trim --right)\n\n($section | str trim --right)\n"
}

def profile-write [profile: path, mirror: any]: nothing -> nothing {
    let overlay = $REPO | path join $OVERLAY
    assert equal ($profile | path basename) $PROFILE_DIR $"profile-write: ($profile) is removed first, and is not iso-build's own dir"
    assert ($overlay | path join profiledef.sh | path exists) $"profile-write: ($OVERLAY) has no profiledef.sh, releng's would name the iso"
    rm --recursive --force $profile
    cp --recursive $RELENG $profile
    mv ($profile | path join profiledef.sh) ($profile | path join profiledef.releng.sh)
    cp ($overlay | path join profiledef.sh) ($profile | path join profiledef.sh)

    let packages = open --raw ($profile | path join packages.x86_64) | lines | append (open --raw ($overlay | path join packages.x86_64) | lines)
        | where {|l| $l != "" and not ($l | str starts-with "#") } | uniq | sort

    $packages | to text | save --force ($profile | path join packages.x86_64)
    let root = $profile | path join airootfs

    for f in (glob ($overlay | path join airootfs "**" "*") --no-dir) {
        let rel = $f | path relative-to ($overlay | path join airootfs)

        if ($rel | str ends-with $APPEND_SUFFIX) {
            let target = $root | path join ($rel | str substring 0..<(($rel | str length) - ($APPEND_SUFFIX | str length)))
            $"(open --raw $target | str trim --right)\n\n(open --raw $f)" | save --force $target
        } else {
            mkdir ($root | path join $rel | path dirname)
            cp $f ($root | path join $rel)
        }
    }

    pacman-live ($profile | path join pacman.conf) | save --force ($root | path join etc pacman.conf)
    keyring-write ($root | path join $KEYRING_DIR)
    trust-write ($root | path join $TRUST_DIR)

    if $mirror != null {
        let list = $profile | path join mirrorlist
        $"Server = ($mirror)\n" | save --force $list
        open --raw ($profile | path join pacman.conf) | str replace --all "/etc/pacman.d/mirrorlist" $list
            | save --force ($profile | path join pacman.conf)
    }
}

# Fails unless sig is a good signature of iso by the lab's iso signer, checked against archrepo.asc alone.
export def iso-signer-verify [iso: path, sig: path]: nothing -> nothing {
    assert ($sig | str starts-with $iso) $"iso-signer-verify: ($sig) is another file's signature"
    let signer = signature-signer ($REPO | path join $LSCK0_KEY) [gpg --batch --status-fd 1 --verify $sig $iso]
    if $signer != $HOMELAB.mirror.isoSigner {
        error make {msg: $"iso: ($iso | path basename) is not signed by ($HOMELAB.mirror.isoSigner)"}
    }
}

def outputs-publish [built: path, out: path, keep: int]: nothing -> list<path> {
    assert ($built | path basename | $in =~ $ISO_PATTERN) $"outputs-publish: ($built) would never be pruned, its name is not the pattern's"
    assert not ($ISO_LATEST =~ $ISO_PATTERN) $"outputs-publish: ($ISO_LATEST) would be pruned as an old build"
    mkdir $out
    let iso = $out | path join ($built | path basename)
    mv --force $built $iso
    let sum = ^sha256sum $iso | split row " " | first
    $"($sum)  ($iso | path basename)\n" | save --force $"($iso).sha256"
    let latest = $out | path join $ISO_LATEST
    ^ln -sfn ($iso | path basename) $latest
    $"($sum)  ($ISO_LATEST)\n" | save --force $"($latest).sha256"
    let old = ls $out | get name | where {|f| ($f | path basename) =~ $ISO_PATTERN } | sort --reverse | skip $keep
    for f in $old { rm --force $f $"($f).sha256" }
    [$iso $"($iso).sha256" $latest]
}

# Builds the iso into out (default <work>/out), keeping the newest keep; the lab signs what it serves itself.
export def iso-build [out: any, work: any, mirror: any, keep: int]: nothing -> nothing {
    if (which mkarchiso | is-empty) { error make {msg: "iso: mkarchiso missing (pacman -S archiso, declared by qemu/libvirt)"} }
    if $keep < 1 { error make {msg: $"iso: --keep ($keep) would remove the iso just built, keep at least 1"} }
    let work = $work | default $env.DOT_ISO_WORK? | default (xdg cache $WORK_DEFAULT) | path expand
    let out = $out | default ($work | path join out) | path expand
    let profile = $work | path join $PROFILE_DIR
    let build = $work | path join build
    let staging = $work | path join staging
    let owner = $"(^id -u | str trim):(^id -g | str trim)"

    mkdir $work
    profile-write $profile $mirror
    log-info "iso: mkarchiso (several minutes)"
    # one root call, one prompt; mkarchiso resumes from its markers, so a stale build dir would ship the last run's root
    let root_part = 'rm -rf "$1" "$2" && mkarchiso -v -r -w "$1" -o "$2" "$3" && chown -R "$4" "$2" "$3"'
    as-root sh -c $root_part sh $build $staging $profile $owner
    let built = glob ($staging | path join $"($ISO_NAME)-*-($ISO_ARCH).iso") | get 0
    let outputs = outputs-publish $built $out $keep

    rm --recursive --force $staging $profile

    assert ($outputs | all { path exists }) $"iso-build: one of ($outputs | str join ' ') is not there"
    $outputs | each { print $in } | ignore
}
