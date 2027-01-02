# eduVPN

The university's network from anywhere, through the GWDG. The sign-in is by hand and lasts 16 hours.

1. Set up a second factor once at https://id.academiccloud.de/security, better two.
2. Start eduVPN, search for `goettingen`, sign in in the browser and approve.
3. Pick a profile. `eduvpn-cli` does the same in a terminal, `eduvpn-cli renew` starts the next 16 hours.

Portmaster stops while the tunnel is up, and the dispatcher's tor with it. Use one tunnel at a time, so take Proton or
the homelab's down first.
