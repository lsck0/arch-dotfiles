# vm-test teardown left autostarted session pools behind (vmtest-lsck0 among them) whose dir is gone: each fails every
# session libvirt start until undefined
use vm.nu [vm-pools-prune]

export def up []: nothing -> nothing {
    if (which virsh | is-empty) { return }
    vm-pools-prune
}
