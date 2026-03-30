# bundx-init

`bundx-init` makes a Next.js repo run on a unique local HTTPS hostname:

```text
<repo-name>.localhost
```

This avoids dev-origin weirdness, keeps local HTTPS sane, and plays nicely with auth providers like Clerk.

## What it does

- installs Caddy when possible
- configures `~/.local/etc/Caddyfile` to import per-project dev snippets
- creates a repo-scoped Caddy snippet
- adds repo-local dev scripts
- updates `package.json` so `dev` runs through the local HTTPS flow
- patches `next.config.*` with `allowedDevOrigins` when it can

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/michaelmonetized/bundx-init/main/install.sh | bash
```

## Usage

```bash
bundx-init ~/Projects/my-next-app
cd ~/Projects/my-next-app
bun install
bun run dev
```

The app will then run at:

```text
https://my-next-app.localhost
```

## Notes

- Next itself still runs on an internal high port.
- Caddy owns `:443` and reverse proxies to the repo-scoped port.
- On macOS, automatic Caddy install uses Homebrew.
- On Linux, automatic Caddy install supports `apt-get`, `dnf`, and `pacman`.
