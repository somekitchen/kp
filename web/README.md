# kp Control UI Prototype

This directory contains the first interactive UI prototype for kp. It is a static front end and does not execute any privileged or server-side operation.

## Preview

```bash
python3 -m http.server 4173 --bind 127.0.0.1 -d web
```

Open `http://127.0.0.1:4173`.

## Included Views

- Overview with service, certificate, node, BBR, and recent activity status.
- Deployment wizard with protocol selection, domain validation, pre-flight checks, and a simulated task timeline.
- Node inventory with credential masking and URI/config actions.
- Client export preview for URI lists, Clash, Surge, and JSON.
- Runtime log console.
- Basic system settings.

## Backend Integration Notes

- Keep the web process unprivileged and bind it to loopback by default.
- Use a root-owned helper with a strict action allowlist for deployment, repair, BBR, and uninstall operations.
- Run long operations as background jobs with persisted state and streamed logs.
- Never expose arbitrary shell command execution through an HTTP endpoint.
- Require authentication, CSRF protection, rate limiting, and confirmation for destructive actions.
