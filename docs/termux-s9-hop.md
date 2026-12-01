# Termux S9 hop (cadeado)

Reverse-SSH hop from the Galaxy S9+ (SM-G9650, Termux, sshd `:8022`) onto
gestaobem-cx43 (Hetzner, `167.233.201.9`). The hop is localhost-locked: autossh
binds `-R 127.0.0.1:22022:localhost:8022`, CX43 keeps `GatewayPorts no` plus
`permitlisten="127.0.0.1:*"`. Two keys: **hop** (phone → CX43, restricted) and
**deploy** (Cleat panel → phone via `127.0.0.1:22022`).

Do not put private keys, PEMs, or real hop pubkeys in this file. Keep the
placeholder `AAAA...`.

## Runbook

1. Termux: `pkg install openssh autossh termux-services`; `sv-enable sshd`.
2. `$PREFIX/etc/ssh/sshd_config`: `Port 8022`, `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PubkeyAuthentication yes`. `sv restart sshd`.
3. Install the **deploy** pubkey in `~/.ssh/authorized_keys` (the PEM stored on the Cleat server row).
4. Generate the **hop** key on the phone (`ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519 -N ""`).
5. On CX43 ubuntu `authorized_keys`, one line:

```
restrict,port-forwarding,permitlisten="127.0.0.1:*",no-pty,no-X11-forwarding,no-agent-forwarding ssh-ed25519 AAAA... cleat-s9-hop
```

6. CX43 `/etc/ssh/sshd_config`: `GatewayPorts no`, `AllowTcpForwarding yes`. Never `GatewayPorts yes`.
7. `mkdir -p $PREFIX/var/service/cleat-hop` with `run`:

```sh
#!/data/data/com.termux/files/usr/bin/sh
exec autossh -M 0 -N \
  -o ServerAliveInterval=30 -o ServerAliveCountMax=3 \
  -o ExitOnForwardFailure=yes -o StrictHostKeyChecking=yes \
  -R 127.0.0.1:22022:localhost:8022 \
  ubuntu@167.233.201.9
```

`sv-enable cleat-hop`. Extra `-R` lines wait for PR2.

8. Copy `priv/termux/host-status.sh` to `~/cleat/host-status.sh` and `chmod +x`.
9. From CX43: `ssh -p 22022 -i deploy_key u0_a255@127.0.0.1 true`.
10. `ss -lntp | grep 22022` must show `127.0.0.1:22022` only.
11. Register in the panel: name `gestaobem-s9`, provider Termux, host `127.0.0.1`, port `22022`, user `u0_a255`, region `puppe`, edge `gestaobem-cx43`, paste deploy private key. Refresh ficha.
