# VeraCrypt vault

The vault is `~/sync/vault.hc`, mounted at `~/vault`. Create it once with `veracrypt-vault create [size]` in a terminal.
The default size is 1G, and `dot status` notes the missing vault until then. After that there are `mount`, `umount` and
`status`. Never mount it on two machines at once.
