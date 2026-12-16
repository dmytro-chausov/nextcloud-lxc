<div align="center">
  <img src="https://cdn.jsdelivr.net/gh/selfhst/icons/png/nextcloud.png" width="110"/>
  <h1>Nextcloud LXC for Proxmox VE</h1>
  <p>One command on the Proxmox host → a ready Nextcloud in an unprivileged LXC.</p>
  <p><sub>powered by <a href="https://github.com/dmytro-chausov">Dmytro Chausov</a></sub></p>

  <img src="https://img.shields.io/badge/Proxmox_VE-8%2F9-E57000?style=flat&logo=proxmox&logoColor=white"/>
  <img src="https://img.shields.io/badge/Ubuntu-26.04_LTS-E95420?style=flat&logo=ubuntu&logoColor=white"/>
  <img src="https://img.shields.io/badge/Nextcloud-35.0.3-0082C9?style=flat&logo=nextcloud&logoColor=white"/>
  <img src="https://img.shields.io/badge/PHP-8.5.4-777BB4?style=flat&logo=php&logoColor=white"/>
  <img src="https://img.shields.io/badge/PostgreSQL-18.7-4169E1?style=flat&logo=postgresql&logoColor=white"/>
  <img src="https://img.shields.io/badge/Apache-2.4.66-D22128?style=flat&logo=apache&logoColor=white"/>
  <img src="https://img.shields.io/badge/Redis-8.0.5-DC382D?style=flat&logo=redis&logoColor=white"/>
  <img src="https://img.shields.io/badge/license-MIT-green?style=flat"/>
  <br/><br/>
  <a href="https://paypal.me/dmytrochausov"><img src="https://img.shields.io/badge/Buy%20me%20a%20coffee-PayPal-00457C?style=for-the-badge&logo=paypal&logoColor=white" alt="Buy me a coffee"/></a>
</div>

---

## Install

Run in the **Proxmox host** shell as root:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/dmytro-chausov/nextcloud-lxc/main/nextcloud.sh)"
```

First you pick the **installer language** — 🇬🇧 English, 🇺🇦 Українська, 🇷🇺 Русский, 🇩🇪 Deutsch, 🇵🇱 Polski, 🇫🇷 Français, 🇪🇸 Español, 🇮🇹 Italiano (auto-detected from your locale). All questions, messages and the final summary are shown in that language.

Then you choose **Default** or **Custom**:

- **Default** — standard container (next free ID, 4 CPU, 4 GiB RAM, DHCP); you only answer the Nextcloud questions: domain, proxy IP, admin name, Nextcloud language, Imaginary, OnlyOffice (+ its domain).
- **Custom** — additionally asks ID, hostname, CPU/RAM/swap, storages and sizes, data path, tags, network, Nextcloud version, admin password, phone region, upload limit, PHP memory, ffmpeg, OnlyOffice image and port.

A summary is shown before anything is created; Esc/Cancel aborts without changes. Then the script:

1. downloads the Ubuntu 26.04 LXC template;
2. creates an **unprivileged** container with a separate **data volume** (`mp0`, included in backups);
3. installs **Apache + PHP 8.5 (mod_php) + PostgreSQL + Redis + APCu**;
4. downloads Nextcloud (latest or a pinned version) and **verifies the SHA256**;
5. installs Nextcloud with PostgreSQL, sets caching, cron, trusted proxy, phone region;
6. sets up **Imaginary** for fast previews: installs it in the LXC (Docker, `127.0.0.1` only), **or** connects to an existing Imaginary by URL, or skips it; plus ffmpeg;
7. optionally installs **OnlyOffice Document Server** (Docker) on its own domain and connects it to Nextcloud (ONLYOFFICE app + JWT);
8. enables **unattended security upgrades**;
9. writes nice **Proxmox notes** with links and version badges and sets coloured **tags** (`nextcloud`, `ubuntu`).

At the end you get the URL and admin password. They are also saved inside the container in
`/root/nextcloud-credentials.txt` (mode 600).

## What you get

| Component | Details |
|---|---|
| OS | Ubuntu 26.04 LTS, unprivileged LXC, `nesting=1` |
| Web | Apache 2.4.66 + mod_php, `.htaccess` enabled |
| PHP | 8.5.4 from Ubuntu, OPcache tuned, `memory_limit` 1G (configurable), large uploads |
| Database | PostgreSQL 18.7 (Ubuntu package), random password |
| Cache | APCu (local cache), Redis 8.0.5 (transactional file locking) |
| Background jobs | system cron every 5 min |
| Data | `/mnt/nextcloud-data` on its own volume |
| Previews | Imaginary (local Docker on 127.0.0.1:9000, or external URL) + ffmpeg |
| Office (optional) | OnlyOffice Document Server in Docker on `OO_PORT` (default 8080), JWT enabled |
| Log | Clear Log app: a "Clear log" button on Administration settings → Logging |

## Pre-filling answers

Questions are always shown, but any environment variable below pre-fills the answer:

```bash
CTID=201 CT_HOSTNAME=cloud-drive NC_DOMAIN=cloud.example.com OO_DOMAIN=office.example.com \
bash nextcloud.sh
```

| Variable | Default | Meaning |
|---|---|---|
| `UI_LANG` | from locale | Installer language: `en`, `uk`, `ru`, `de`, `pl`, `fr`, `es`, `it` |
| `CTID` | next free | Container ID |
| `CT_HOSTNAME` | `nextcloud` | Hostname |
| `CT_CORES` / `CT_RAM` / `CT_SWAP` | `4` / `4096` / `1024` | CPU, RAM MiB, swap MiB |
| `CT_DISK` | `16` | System disk, GiB |
| `CT_STORAGE` | first with `rootdir` | Storage for the system disk |
| `DATA_STORAGE` | = `CT_STORAGE` | Storage for the data volume |
| `DATA_SIZE` | `100` | Data volume, GiB |
| `DATA_PATH` | `/mnt/nextcloud-data` | Data mount point |
| `CT_BRIDGE` | `vmbr0` | Network bridge |
| `CT_IP` / `CT_GW` / `CT_DNS` | `dhcp` / – / – | Network |
| `CT_TZ` | `host` | Time zone |
| `NC_VERSION` | `latest` | `latest` or e.g. `35.0.3` |
| `NC_DOMAIN` | – | Public domain |
| `NC_PROXY_IP` | – | Reverse proxy IP (sets `trusted_proxies` + `overwriteprotocol=https`) |
| `NC_ADMIN_USER` / `NC_ADMIN_PASS` | `admin` / random | Admin account |
| `NC_PHONE_REGION` | – | `default_phone_region` |
| `NC_LANGUAGE` | installer language | Default Nextcloud language (`en`, `uk`, `ru`, `de`, `pl`, `fr`, `es`, `it` or any code like `pt_BR`); also sets the matching date/number locale |
| `NC_UPLOAD_MAX` | `16G` | PHP upload limit per request |
| `NC_PHP_MEMORY` | `1G` | PHP `memory_limit` (e.g. `512M`, `2G`) |
| `IMAGINARY_MODE` | `local` | `local` (Docker in the LXC), `external` (existing Imaginary) or `none` |
| `IMAGINARY_URL` | – | For `external`, e.g. `http://192.168.1.10:9000` |
| `INSTALL_ONLYOFFICE` | `yes` | OnlyOffice Document Server in Docker inside the LXC |
| `OO_IMAGE` | `thomisus/onlyoffice-documentserver-unlimited:latest` | Docker image for OnlyOffice |
| `OO_DOMAIN` | – | Public domain for OnlyOffice; empty = `http://<LXC-IP>:OO_PORT` |
| `OO_PORT` | `8080` | Port on the LXC your reverse proxy forwards to |
| `OO_JWT_SECRET` | random | Shared secret between Nextcloud and OnlyOffice |
| `OO_JWT_HEADER` | `AuthorizationJwt` | JWT header name (set on both sides). Not `Authorization`, which reverse proxies often rewrite |
| `INSTALL_FFMPEG` | `yes` | Video thumbnails |
| `CT_AUTOLOGIN` | `yes` | Proxmox console logs in as root without a password (SSH still asks for one) |
| `INSTALL_LOGCLEAR` | `yes` | "Clear log" button on Administration settings → Logging (Clear Log app) |
| `CT_TAGS` | `nextcloud;ubuntu` | Proxmox tags (`;`-separated). `nextcloud` gets Nextcloud blue and `ubuntu` Ubuntu orange, unless you already set colours for them |

## Behind a reverse proxy (NPM / NPMplus / Traefik)

Forward your domain to `http://<container-ip>:80`, enable WebSockets, and for nginx-based
proxies add to the advanced config:

```nginx
client_max_body_size 0;
proxy_request_buffering off;
proxy_read_timeout 3600;
location = /.well-known/carddav { return 301 /remote.php/dav/; }
location = /.well-known/caldav  { return 301 /remote.php/dav/; }
```

### External Imaginary

With `IMAGINARY_MODE=external` nothing is installed for previews; Nextcloud is pointed at
`IMAGINARY_URL`. Imaginary has no authentication, so make sure only the Nextcloud LXC can reach it.

### OnlyOffice domain

Create a second proxy host, e.g. `office.example.com` → `http://<container-ip>:8080`,
**enable WebSockets** and SSL. Extra nginx config:

```nginx
client_max_body_size 100M;
proxy_read_timeout 3600;
```

Check: `https://office.example.com/healthcheck` must return `true`, then
*Nextcloud → Administration settings → ONLYOFFICE → Save*.

With OnlyOffice enabled the script raises RAM to at least 6 GiB and the system disk to 24 GiB.
The default image is a third-party build of ONLYOFFICE Document Server; set `OO_IMAGE` to
`onlyoffice/documentserver` if you prefer the official one.

## Day-to-day

```bash
pct enter <CTID>
sudo -u www-data php /var/www/nextcloud/occ status
sudo -u www-data php /var/www/nextcloud/updater/updater.phar   # update Nextcloud
```

Grow the data volume online (on the host): `pct resize <CTID> mp0 +200G`

## Security

What the installer checks before it installs anything:

| Download | Check |
|---|---|
| Nextcloud archive | SHA-256 from download.nextcloud.com **and** the PGP signature against the official Nextcloud release key `2880 6A87 8AE4 23A2 8372 792E D758 99B9 A724 937A`. A bad signature stops the install |
| Ubuntu template | checksum verified by `pveam` |
| System packages, PHP, PostgreSQL, Docker | signed Ubuntu repositories (`apt`) |
| Clear Log app | SHA-256 pinned in the script |
| OnlyOffice / Imaginary | Docker images pulled by tag from Docker Hub (`OO_IMAGE` lets you pick another image) |

Other defaults: the database password and OnlyOffice JWT are random, the admin password too unless you enter one; all are kept in
`/root/nextcloud-credentials.txt` (mode 600) inside the container; the install log is mode 600;
Imaginary listens on `127.0.0.1` only; unattended security updates are on.

### Verify the script before running it

Every release has `nextcloud.sh` and a `SHA256SUMS` file attached, and the sums are in the release notes
(added automatically by GitHub Actions). Download, check, then run:

```bash
curl -fsSLO https://github.com/dmytro-chausov/nextcloud-lxc/releases/latest/download/nextcloud.sh
curl -fsSLO https://github.com/dmytro-chausov/nextcloud-lxc/releases/latest/download/SHA256SUMS
sha256sum -c SHA256SUMS --ignore-missing    # must print: nextcloud.sh: OK
bash nextcloud.sh
```

## Known issue: cancelled uploads log an error

> [!WARNING]
> If you **cancel** a large upload in the web interface, Nextcloud logs an error like:
>
> `BadRequest: Expected filesize of 104857600 bytes but read (from Nextcloud client) and wrote (to Nextcloud storage) 8388608 bytes.`
>
> The chunk in flight is cut off, so the server records it as a failed write.
> This is how Nextcloud itself handles cancelled uploads, not a problem with this
> installer. Uploads that run to the end complete without errors.

The entry also shows up as an "errors in the log" warning under
**Administration settings → Overview**.

The installer adds the **Clear Log** app for this. Open
**Administration settings → Logging** and press **Clear log** at the top of the page:
the log is emptied and the Overview warning goes away. Only administrators see the button.

Upstream report: [nextcloud/server#11812](https://github.com/nextcloud/server/issues/11812).

## Known issue: CPU shows over 100 % in Monitoring

**Administration settings → Monitoring** may show the CPU at 100–200 % while the
container is idle. Nextcloud calculates this value from the load average divided by the number of cores.
Inside an LXC container the load average comes from the **whole Proxmox host**
(all VMs and containers), while the core count is the container's own.

Check the real usage inside the container: `top` shows mostly `id` (idle), and the
container's **Summary** page in Proxmox shows a low CPU value. Nextcloud keeps working
normally; only the number on that page is wrong.

To give every container its own load average, start `lxcfs` with `-l` on the host.
This changes all containers on the host and needs a host reboot:

```bash
# on the Proxmox host
mkdir -p /etc/systemd/system/lxcfs.service.d
cat > /etc/systemd/system/lxcfs.service.d/loadavg.conf <<'EOF'
[Service]
ExecStart=
ExecStart=/usr/bin/lxcfs -l /var/lib/lxcfs
EOF
systemctl daemon-reload
reboot
```

After the reboot, check:

```bash
ps aux | grep [l]xcfs        # must show: lxcfs -l
pct exec <CTID> -- uptime    # load average close to 0 when idle
```

To undo it: `rm /etc/systemd/system/lxcfs.service.d/loadavg.conf && systemctl daemon-reload && reboot`.

---

## Adding a language

All texts live in dictionaries `I18N_en`, `I18N_uk`, ... at the top of `nextcloud.sh`.
Copy `I18N_en`, translate the values (keep `%s` placeholders and `\n`), name it `I18N_xx`
and add `xx` to the menu in `choose_language()`. Missing keys fall back to English.

## Support

If this script saved you some time, you can buy me a coffee ☕

<a href="https://paypal.me/dmytrochausov"><img src="https://img.shields.io/badge/PayPal-Donate-00457C?style=for-the-badge&logo=paypal&logoColor=white" alt="Donate with PayPal"/></a>

A ⭐ on GitHub helps too!

## Author

**Dmytro Chausov** — [github.com/dmytro-chausov](https://github.com/dmytro-chausov)

## License

MIT — see [LICENSE](LICENSE). Free to use, modify and share; please keep the copyright notice.

Not affiliated with Nextcloud GmbH; the Nextcloud name and logo are trademarks of their owner.
