# Mission-scoped MacBook tethers

Ending a session revokes its pending requests and approved session leases, clears their tokens, and invalidates their relay slots. Other missions, explicitly non-session-scoped leases, and standing relay pairs keep their own lifetimes. A duplicate terminal write does not advance the lifecycle epoch. Awaiting input, background work and rate-limit waits preserve the session.

The revocation boundary is the committed mission row. Writers include HTTP stop/delete and transition APIs, MCP cancellation and status changes, local/hosted and client-runner settlement, remote job completion/failure, dispatch and launch failure, queue interruption and restart reconciliation. Superseding a mission also ends its session. Explicit stop additionally releases the session even if no run is active. The relay observes the durable epoch before processing a packet; idle polling propagates the change to the laptop's events feed.

At approval Core records the direct peer candidate for the mission's placement. Local placements use the laptop's `mac_direct_endpoint`; remote placements use its `mac_wan_endpoint`. When the latter is absent, a remote client can use the advertised relay, never the laptop's LAN address. Managed VMs retain their relay-first policy. Requester-supplied host labels do not decide placement.

## Live Hyprland desktop control

A desktop control tether gives a mission temporary access to the screenshots and input of a live Hyprland login. The operator can create it through `POST /api/mac-tether/requests` with `scope: "desktop_control"`, `mission_id`, and `reason`. The request is session-scoped and takes no forwarded ports. Thomas can approve from the Approvals queue on an enrolled Orb Android or iOS device. The client signs a challenge from `POST /api/approvals/challenge` and submits the exact signed request body with `effective_scope: "desktop_control"` to `POST /api/mac-tether/requests/<id>/approve`. Core verifies `X-Paloma-Approval` against the enrolled key, consumes the challenge, and enforces Bunker Mode and the lease TTL. A desktop control lease carries no WireGuard overlay or SSH access.

Launch `desktop-mcp --desktop-control` as the Hyprland login user, with that session's `XDG_RUNTIME_DIR`, `WAYLAND_DISPLAY`, and `HYPRLAND_INSTANCE_SIGNATURE`. The login user needs access to the local system `/run/orb-privd.sock` and to the session's `ydotoold` socket. Connect the mission to this stdio server through the desktop launcher's authenticated transport. Poll the approved request with the native `sandboxed-mcp` on the same host and under the same Unix UID as `desktop-mcp`. The native client prepares a private `0600` credential in `/dev/shm/orb-mac-tether-<id>/desktop.lease` and reports `desktop_control.ready` without the token. Pass `mode`, `request_id`, and `mission_id` to `desktop_start_session`. The server reads and removes the credential on activation, and the broker checks it against its configured Core endpoint. The desktop helpers run as the login user.

Use `display: "desktop_control"` for subsequent tool calls. The live server uses `grim` for screenshots, `wtype` for typing, `ydotool` for clicks and scrolling, and `hyprctl` for absolute pointer placement and window/workspace commands. Click, move, and region coordinates use the compositor's logical coordinate space. Use the `monitors` query for the global monitor positions. For `desktop_i3_command`, send queries such as `clients`, `activewindow`, or `workspaces`, and dispatchers such as `workspace 2`, `movetoworkspace 2`, or `movefocus r`. Live screenshots return image data by default. The private temporary file in the login runtime directory is removed after capture. An ordinary `desktop-mcp` launch continues to use headless Sway.

### Active pill and kill hotkey

Watch `$XDG_RUNTIME_DIR/orb-desktop-control.json` for atomic replacement and removal. It contains `scope`, `request_id`, `pid`, and `expires_at` in Unix seconds. Show the red pill while the marker is present and unexpired and `orb-desktop-control.lock` is held exclusively. The separate lock lets the shell dismiss a stale marker after a process crash.

Bind the kill hotkey to `rm -f -- "$XDG_RUNTIME_DIR/orb-desktop-control.json"`. Removing the marker cuts off MCP control immediately, including in-flight helpers. Processes already started by the user session remain governed by the OS session lifecycle. `desktop_stop_session` uses the same stop path. The broker records used and stopped activations in its root-owned `/run/orb-mac-tether/desktop-control` directory and asks Core to revoke. Core also records activation durably, so the same lease cannot be reactivated across broker restarts or if Core is unreachable during stop. The broker retries a failed revocation while running. Core revocation, mission end, Bunker Mode, expiry, and loss of the pinned Wayland sockets also end control. The MCP checks Core through the broker once per second after each previous check completes.

## Network leases on a shared worker

Each approved network lease owns a distinct local WireGuard link, a /32 source
address, and a source-specific route to the Mac at 10.88.200.1. The SSH profile
binds that source. For other outgoing clients (including previews), bind the
reported source address, e.g. `curl --interface <overlay_ip> ...`. Replies to
connections accepted at that address follow the same route. The Mac continues
to check the approved peer, SSH key, and source address before dispatch.

Activating, retrying, expiring or revoking A must leave B's link, route and
public key unchanged. A stale teardown for A must also be harmless after its
address is reassigned to C. The worker broker owns the kernel state and expiry
journal. The MCP client requires the scoped broker protocol and never attempts
network configuration itself. Upgrade existing root MCP clients before admitting
new tethers on a worker, since older clients attempt a direct fallback. Drain
legacy leases normally; the new broker leaves wg-macmesh0 untouched.
