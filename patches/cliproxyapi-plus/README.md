# CLIProxyAPIPlus patches (agent-core sidecar)

Production runs [kaitranntt/CLIProxyAPIPlus](https://github.com/kaitranntt/CLIProxyAPIPlus) `v8.0.56-0`
(commit `0341bcc4`) with the patches in this directory, installed at
`/usr/local/lib/orb/cli-proxy-plus/8.0.56-0-orb1/cli-proxy-api-plus` and selected by
`/etc/systemd/system/cli-proxy-api.service.d/81-orb-version.conf`.

Re-apply these patches whenever the sidecar version is bumped; an unpatched binary brings the
lockout back.

## 0001: loopback callers are never banned

Upstream bans a client IP from the management API for 30 minutes after five wrong keys, and treats
`127.0.0.1` like any other address. Every local client (prod Core, dev Core, `orb-sidecar-guard`,
`orb-monitor`, deploy self-tests) shares that address, so one process sending a wrong key locked all
of them out: on 2026-11-29 the Antigravity login failed with `IP banned due to too many failed
attempts`. The patch exempts loopback from both the ban check and failure counting; remote callers
keep the five-strike ban.

This is safe here because the sidecar listens only on `127.0.0.1:8317` and trusts no forwarded-IP
headers (`trusted-proxies` unset), so only processes on the host count as loopback. The management
key is a 64-character random secret checked with bcrypt, so unthrottled local guessing is not
practical.

## Build

```bash
git clone https://github.com/kaitranntt/CLIProxyAPIPlus.git && cd CLIProxyAPIPlus
git checkout 0341bcc440583738d7d0e673abefc63bbe99e131
git apply ../orb/patches/cliproxyapi-plus/0001-loopback-callers-never-banned.patch
CGO_ENABLED=0 go test ./internal/api/handlers/management/
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 GOAMD64=v1 go build -mod=mod -trimpath \
  -ldflags="-s -w -X main.Version=8.0.56-0-plus-orb1 -X main.Commit=0341bcc4-orb1" \
  -o cli-proxy-api-plus ./cmd/server
```

Installed build (2026-11-29): SHA-256 `2cd024af6e2db5d216701fed0e03d98fda139c8c2e18440fcfcdc19e5b94c2fd`.
