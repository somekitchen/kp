# kp Control Web Panel

This directory contains the kp Web management panel and its minimal Python standard-library backend.

## Preview

```bash
sudo kp install web
```

Open `http://127.0.0.1:8787` or use the SSH tunnel printed by the installer.

## Included Views

- Overview with service, certificate, node, BBR, and recent activity status.
- Deployment wizard with protocol selection, domain validation, pre-flight checks, and a simulated task timeline.
- Protocol targets include XHTTP, REALITY, XHTTP + REALITY, and AnyTLS.
- Node inventory with credential masking and URI/config actions.
- Client export preview for URI lists, Clash, Surge, and JSON.
- Runtime log console.
- Basic system settings.

## MVP Backend Safety

- Keep the web process unprivileged and bind it to loopback by default.
- The current MVP runs as root because it invokes the privileged kp deployment scripts. A future version should split a root-owned helper from the web process.
- Run long operations as background jobs with persisted state and streamed logs.
- Never expose arbitrary shell command execution through an HTTP endpoint.
- Require authentication, CSRF protection, rate limiting, and confirmation for destructive actions.
