# Agent Zero

Aegis's bounded Agent Zero trial uses the upstream Kali/XFCE image pinned to a
registry digest. NixOS owns container lifecycle; do not use in-product self-update
for the managed release. Writable user state is persisted and included in host
backups, separately from retained OpenClaw state.

Access is owner-only through Pangolin at `https://aegis.shulker.link`. Native
single-user login is disabled by explicit owner choice. This requires a verified
edge gate covering HTTP and realtime endpoints; the backend is published only on
loopback. Local host/container principals are not excluded by that edge gate.
Do not provide untrusted local users access to the runtime network.

Main and utility models initially share the existing dedicated OmniRoute key and
model route. Embeddings use the upstream local default. The container receives no
Docker socket or host bootstrap credential through container configuration.
A separately prepared Aegis SSH identity can be kept in restricted persisted
user state; it is not a managed NixOS `/run` key mount. Root inside the upstream
container is not itself host administration authority. The separate Aegis
service-account credential is retained in 1Password, not injected into this trial.

Unit: `docker-aegis-agent-zero.service`. Verify a real model/tool task, reconnect
and retained files before judging readiness. Healthy HTTP alone is insufficient.
Back up user state before updates; restoring it is separate approved work. Stop
this unit to pause; retain state and credentials unless separately instructed.
Hermes Administrator remains the incumbent pending owner evaluation.

## Declarative host access

The shared NixOS module separately prepares a locked-password, key-only `aegis`
operator with explicit UID/GID1100 and user-specific root sudo. Shulker first
requires the ordinary `aegis-retirement` configuration deployment, then
`aegis-final`: no migration helper or activation hook is involved. The retired
OpenClaw identity is reserved there as inert `retired-aegis`976:973, preserving
retained numeric ownership and direct backing-directory backups. Darwin is
excluded; other hosts' ID availability is not inferred from Shulker.

Use the [security and recovery guide](https://github.com/Conquerix/shulker/wiki/Operations-Security-and-Recovery#aegis-fleet-access-provisioning)
for the required two deployments, checks between them and recovery boundaries.
Use an independent host terminal for self-affecting deployments so a container
restart cannot terminate the initiating shell. The existing checked-rebuild
preflight accesses configured secrets and secret changes may restart Hermes
Administrator/OmniRoute. Only Shulker deployment is approved; live Hermes audit,
SSH probes, reboots, cleanup and other-host deployments remain excluded.
