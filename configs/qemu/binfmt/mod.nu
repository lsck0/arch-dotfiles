# F flag: the interpreter opens at registration, so foreign ELFs run inside sandboxes and containers too
export const meta = {packages: {pacman: [qemu-user-static qemu-user-static-binfmt]}}
