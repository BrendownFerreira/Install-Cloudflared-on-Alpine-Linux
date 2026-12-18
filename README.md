# Install Cloudflared on Alpine Linux (Cloudflare Tunnel + OpenRC)

One script to install, update, monitor and remove **cloudflared** (Cloudflare Tunnel) on **Alpine Linux** with **OpenRC**: in a **Proxmox LXC container**, a VM or bare metal.

The official Cloudflare guides assume systemd. Alpine uses OpenRC, so `cloudflared service install` does not work there, and a hand-written service file usually lacks supervision and a proper shutdown timeout. This script sets it all up in one command:

- the latest official `cloudflared` release, **verified by SHA-256**;
- an **unprivileged service user**;
- an OpenRC service under `supervise-daemon`, so it **restarts automatically** if it crashes;
- a **health check** that restarts the tunnel only when it has lost its connection;
- **daily auto-updates with automatic rollback**;
- **log files with rotation**.

```sh
wget -O cloudflared.sh https://raw.githubusercontent.com/BrendownFerreira/Install-Cloudflared-on-Alpine-Linux/main/cloudflared.sh
sh cloudflared.sh install
```

---

## Table of contents

- [Features](#features)
- [Requirements](#requirements)
- [Quick start](#quick-start)
- [Get your tunnel token](#get-your-tunnel-token)
- [Usage](#usage)
- [What gets installed](#what-gets-installed)
- [Scheduled jobs](#scheduled-jobs)
- [Proxmox LXC](#proxmox-lxc)
- [Common tasks](#common-tasks)
- [Troubleshooting](#troubleshooting)
- [Security notes](#security-notes)
- [FAQ](#faq)
- [License](#license)

## Features

- **Verified download.** The script fetches the latest release from [cloudflare/cloudflared](https://github.com/cloudflare/cloudflared/releases). It checks the binary against the SHA-256 digest published by GitHub before installing it.
- **Runs as a non-root user.** A dedicated system user, `cfconnector`, owns no shell and no home.
- **Token never on the command line.** The token is stored in `/etc/cloudflared/token` (mode `640`) and passed with `--token-file`, so it never shows up in `ps`, in `/proc` or in the system log.
- **Supervised service.** OpenRC `supervise-daemon` restarts `cloudflared` 5 seconds after it dies, with no limit on restarts.
- **Graceful shutdown.** `cloudflared` waits up to 30 seconds for open requests before it exits. The service allows 35 seconds before it forces a kill, so a stop or restart never leaves the service in a broken state.
- **Health check, not blind restarts.** Every 5 minutes the script asks the local `/ready` endpoint whether the tunnel is connected. It restarts the tunnel only after one full minute without a connection. A service you stopped on purpose is left alone.
- **Auto-update with rollback.** Every day it checks for a new release. If the new version does not connect, it puts the previous binary back.
- **Logs with rotation.** Output goes to `/var/log/cloudflared/cloudflared.log`, which logrotate rotates weekly and keeps 4 compressed copies.
- **Safe to run again.** Running `install` again keeps your token (press Enter) and refreshes the service. A lock file stops two runs from overlapping.
- **Clean uninstall.** One command removes the binary, service, token, cron jobs, logs and user.
- **x86_64 and aarch64 (ARM64).**

## Requirements

- Alpine Linux, booted with OpenRC (the default)
- root access
- outbound internet access (HTTPS to GitHub and Cloudflare, plus port **7844** TCP/UDP to Cloudflare's edge)
- a Cloudflare account with a domain on Cloudflare, and a tunnel created in the Zero Trust dashboard

The script installs its own dependencies with `apk`: `bash`, `curl`, `ca-certificates`, `jq`, `flock` and `logrotate`.

## Quick start

1. Create a tunnel in the Cloudflare dashboard and copy its token ([how](#get-your-tunnel-token)).
2. On the Alpine machine, as root:

   ```sh
   wget -O cloudflared.sh https://raw.githubusercontent.com/BrendownFerreira/Install-Cloudflared-on-Alpine-Linux/main/cloudflared.sh
   sh cloudflared.sh install
   ```

3. Paste the token when asked. Nothing is shown while you type. Then press Enter.
4. The script ends with:

   ```
   cloudflared 2026.x.x conectado.
   ```

   The tunnel is up. Add public hostnames to it in the Cloudflare dashboard.

After the first install the script copies itself to `/usr/local/sbin/cloudflared-manager`, so you can delete the downloaded file.

> **Note:** the script's own messages are in Portuguese. This README explains every one of them in [Troubleshooting](#troubleshooting).

## Get your tunnel token

1. Open the [Cloudflare Zero Trust dashboard](https://one.dash.cloudflare.com/).
2. Go to **Networks → Tunnels → Create a tunnel**, choose **Cloudflared**, and give it a name.
3. On the install step, any of the commands shown contains a long string after `--token`. That string, starting with `eyJ`, is your token. Copy only the token, not the whole command.
4. Routes (public hostnames and private networks) are managed in the dashboard. This script does not need a `config.yml` with ingress rules.

For an existing tunnel, open it and use **Refresh token** to get a new one. Refreshing invalidates the old token.

## Usage

```
cloudflared-manager [install|update|restart|check|uninstall]
```

| Command | What it does |
|---|---|
| `install` | Installs or reinstalls everything and asks for the token. Press Enter to keep the current token. |
| `update` | Installs the newest release if there is one. Rolls back if the new version does not connect. |
| `restart` | Restarts the tunnel and waits until it is connected. |
| `check` | Does nothing if the tunnel is connected. If the service is running but has had no connection for 1 minute, restarts it. |
| `uninstall` | Removes cloudflared, its service, token, config, cron jobs, logs and user. |

### Non-interactive install

The token can also come from standard input, for provisioning scripts and automation:

```sh
printf '%s\n' "$TUNNEL_TOKEN" | sh cloudflared.sh install
```

To keep the token out of your shell history, read it first:

```sh
read -rs TUNNEL_TOKEN
printf '%s\n' "$TUNNEL_TOKEN" | sh cloudflared.sh install
unset TUNNEL_TOKEN
```

## What gets installed

| Path | Purpose |
|---|---|
| `/usr/local/bin/cloudflared` | The cloudflared binary |
| `/usr/local/sbin/cloudflared-manager` | This script, used by cron and for maintenance |
| `/etc/init.d/cloudflared` | OpenRC service (`supervise-daemon`) |
| `/etc/cloudflared/token` | Tunnel token, `root:cfconnector`, mode `640` |
| `/etc/cloudflared/config.yml` | `no-autoupdate`, metrics on `127.0.0.1:49312`, log level |
| `/var/log/cloudflared/cloudflared.log` | cloudflared output |
| `/etc/logrotate.d/cloudflared` | Weekly rotation, 4 compressed copies |
| user and group `cfconnector` | Runs the tunnel without root |

cloudflared's own self-update is turned off (`--no-autoupdate`): the script handles updates, with SHA-256 verification and rollback.

## Scheduled jobs

The installer adds two lines to root's crontab and enables `crond`:

| When | Job |
|---|---|
| Every day at 03:17 | `cloudflared-manager update` |
| Every 5 minutes | `cloudflared-manager check` |

Their output goes to the system log with the tags `cf-update` and `cf-check`:

```sh
grep -E 'cf-update|cf-check' /var/log/messages
```

There is deliberately **no scheduled restart**. Every restart drops the tunnel for up to 35 seconds while cloudflared drains its connections. Crashes are handled by `supervise-daemon`, and lost connections by `check`.

## Proxmox LXC

The script runs fine in an **unprivileged** Alpine LXC container on Proxmox VE:

1. Create a container from an Alpine template, for example 1 core, 256–512 MB RAM and a 2 GB disk.
2. Start it and open its console, or run `pct enter <CTID>` on the Proxmox host.
3. Run the [quick start](#quick-start).

If you see this warning in the log, you can ignore it:

```
ICMP proxy feature is disabled ... socket: permission denied
```

It only affects ICMP (`ping`) sent through the tunnel to private networks. Unprivileged containers do not allow the unprivileged ICMP sockets it needs, and HTTP, TCP and UDP traffic are not affected.

## Common tasks

**Check status**

```sh
rc-service cloudflared status
curl -fs http://127.0.0.1:49312/ready && echo connected
```

**Count active connections to Cloudflare's edge** (normally 4)

```sh
curl -s http://127.0.0.1:49312/metrics | grep ^cloudflared_tunnel_ha_connections
```

**Follow the log**

```sh
tail -f /var/log/cloudflared/cloudflared.log
```

**Change or rotate the token**

```sh
cloudflared-manager install
```

Paste the new token when asked.

**Update now**

```sh
cloudflared-manager update
```

**Show the installed version**

```sh
cloudflared --version
```

**Uninstall**

```sh
cloudflared-manager uninstall
```

## Troubleshooting

The script prints its messages in Portuguese. Here is what each one means:

| Message | Meaning and fix |
|---|---|
| `Execute como root.` | Run it as root. |
| `Requer Alpine iniciado com OpenRC.` | Not Alpine, or not booted with OpenRC. |
| `Cole apenas o token, sem o comando ou UUID.` | You pasted the whole `cloudflared ... --token` command or the tunnel ID. Paste only the `eyJ...` token. |
| `Token obrigatório na primeira instalação.` | The first install needs a token. |
| `Serviço sem conexão confirmada. Verifique token, rede e porta local 49312.` | The service started but did not connect within 45 s. Check the log, the token, and outbound port 7844. |
| `Já existe um serviço cloudflared externo...` | A `cloudflared` service that this script did not create already exists. Back up its token and config, remove it, then install. |
| `Instalação preexistente detectada...` | A cloudflared binary, config or token already exists without this script's service. Nothing was overwritten. Remove the old install first. |
| `Outra manutenção em andamento.` | Another run (for example the cron update) holds the lock. Wait and try again. |
| `Falha ao verificar SHA-256. Binário descartado.` | The download did not match the published digest. It was discarded and the old version kept. |
| `Atualização revertida. Versão anterior conectada.` | The new release failed to connect, so the previous one was put back. |
| `Instale primeiro.` | `update`, `restart`, `check` and `uninstall` only work on an install made by this script. |

### "Allow outbound QUIC traffic on port 7844" in the log

At startup cloudflared tests both Cloudflare edge regions. A `FAIL` on one region means your firewall or ISP blocks port **7844** (TCP or UDP) to part of Cloudflare's network. The tunnel can still connect through the other region, but you lose redundancy. Allow outbound TCP and UDP 7844 to Cloudflare.

### The tunnel shows as down in the dashboard

```sh
rc-service cloudflared status
tail -n 50 /var/log/cloudflared/cloudflared.log
grep cf-check /var/log/messages | tail
```

`Provided Tunnel token is not valid` means the token was refreshed or deleted in the dashboard. Run `cloudflared-manager install` and paste the current token.

## Security notes

- cloudflared runs as `cfconnector`, not root.
- The token file can only be read by root and the `cfconnector` group. It is never passed as an argument.
- Downloads use HTTPS only and are checked against the SHA-256 digest of the GitHub release before use.
- The metrics endpoint listens only on `127.0.0.1`.
- Log rotation runs as `cfconnector`, so root never writes into a directory the service user controls.

## FAQ

**Does it work on Debian or Ubuntu?**
No. It targets Alpine with OpenRC. On systemd distributions, use Cloudflare's own packages and `cloudflared service install`.

**Does it work in Docker?**
It is meant for a full Alpine system with OpenRC running, such as an LXC container, a VM or bare metal. In Docker, use the official `cloudflare/cloudflared` image.

**Can I run more than one replica of a tunnel?**
Yes. Install the script with the same token on two or more machines, and Cloudflare balances between the connectors.

**Can I manage routes with a local `config.yml`?**
The script is built for dashboard-managed (remotely managed) tunnels, which is what Cloudflare recommends. `/etc/cloudflared/config.yml` holds only runtime settings.

**Why bash on Alpine?**
The script starts from `sh`, installs `bash` if needed, and re-runs itself with it. It is a small package, and it makes the script safer to maintain.

## License

[MIT](LICENSE) © Brendown Ferreira

If this saved you some time, consider giving the repository a ⭐. It helps other Alpine users find it.
