# RecapAI — VPS + Cloudflare Deployment Guide

> **Server:** `85.93.9.195` (Frankfurt, Germany) **Domain:** `myrecap.pinlonmail.com` **Proxy/SSL:** Cloudflare
>
> ✅ Germany is one of Google's **supported countries** for the Gemini API — the Burmese script writer,
> dialogue transcription and Gemini voices all work from this server. (The same app run on a PC inside
> Myanmar fails, because Google does not serve the Gemini API there. A VPS is the fix.)
>
> ⚡ **Windows users: use the one-command script instead of this file** —
> `.\windows\deploy-vps.ps1 -Email you@gmail.com` does steps 1-8 below automatically (DNS, SSL mode,
> Origin Certificate, install, build, verify). Read this page when something goes wrong.

```
Visitor ──HTTPS──▶ Cloudflare (CDN, DDoS, WAF) ──HTTPS (Origin Cert)──▶ VPS 85.93.9.195
                                                                         └─ Caddy :443 → Next.js web / Node API
                                                                            PostgreSQL · Redis · FFmpeg worker (Docker)
```

---

## 0. VPS requirements
| | Minimum | Recommended |
|---|---|---|
| OS | Ubuntu 22.04 / 24.04 or Debian 12 (64-bit) | Ubuntu 24.04 |
| CPU | 2 vCPU | 4+ vCPU (renders are CPU-bound) |
| RAM | 4 GB | 8 GB |
| Disk | 40 GB SSD | 100 GB+ (uploaded videos + renders are stored here) |
| Ports | 22, 80, 443 open | — |

Other notes:
- The IP is currently `85.93.9.195`. If your provider ever changes it, pass the new value:
  `.\windows\deploy-vps.ps1 -Server <new-ip> -Email you@gmail.com` (all scripts take `-Server`).
- If the server was created with a key file instead of a root password:
  `.\windows\deploy-vps.ps1 -KeyFile C:\path\to\key.pem -Email you@gmail.com`

---

## 1. Windows PowerShell — the fast path (recommended)

```powershell
cd $HOME\Desktop
git clone https://github.com/Rimurutempest187/myrecap.git
cd myrecap
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned -Force
.\windows\deploy-vps.ps1 -Email you@gmail.com
```

What it does, in order (it is safe to run again at any time):

| # | Step | Detail |
|---|---|---|
| 1 | SSH login | First run asks for the **root password once**, then installs a key (`%USERPROFILE%\.ssh\recapai_deploy`) so later runs never ask |
| 2 | Cloudflare DNS | `A myrecap.pinlonmail.com → 85.93.9.195`, **Proxied**; removes an old tunnel CNAME / old A record |
| 3 | Cloudflare SSL | Mode **Full (strict)**, Always Use HTTPS, Minimum TLS 1.2, Rocket Loader **off** |
| 4 | Origin Certificate | Created through the API and saved to `windows\certs\origin.pem` + `origin.key` (falls back to the 2-minute manual wizard if the token may not create certificates) |
| 5 | Server checks | OS, vCPU, RAM, free disk, ports 80/443 |
| 6 | Code | `git clone` (or `git reset --hard origin/main`) into `/opt/recapai`, uploads the certificate |
| 7 | Install | `deploy/install.sh`: Docker, swap, firewall, `.env` with random secrets, build, start, nightly DB backup |
| 8 | Verify | Container health + `https://…/api/health`, then prints the admin email/password |

First build takes **5–15 minutes** (FFmpeg + Noto Myanmar fonts + a Next.js build). Later runs only rebuild
what changed.

### Cloudflare API token (only needed for steps 2-4)
`dash.cloudflare.com → My Profile → API Tokens → Create Token → Custom token`

| Type | Permission | Access |
|---|---|---|
| Zone | DNS | Edit |
| Zone | Zone Settings | Edit |
| Zone | SSL and Certificates | Edit |
| Zone | Zone | Read |
| Account | Cloudflare Tunnel | Edit (optional — cleans up the old Option-A tunnel) |

Zone Resources → Include → Specific zone → `pinlonmail.com`.

Paste it when the script asks; it is encrypted with Windows DPAPI in
`%LOCALAPPDATA%\RecapAI\cloudflare-token.txt`. Skip it (press Enter) and the script will tell you to add
the DNS record by hand — everything else still works.
Fully automatic: `.\windows\deploy-vps.ps1 -Email you@gmail.com -CloudflareToken <token>`
Re-ask for a new token: `-ResetToken`.
Only repair DNS/SSL/certificate: `-CloudflareOnly`.

### If you did **not** use the script — manual Cloudflare settings
1. **DNS → Records → Add record**: Type `A`, Name `myrecap`, IPv4 `85.93.9.195`, **Proxied (orange)**, TTL Auto.
   Delete any old `A`/`AAAA`/`CNAME` for the same name (e.g. the `…cfargotunnel.com` CNAME from Option A).
2. **SSL/TLS → Overview** → **Full (strict)**.
3. **SSL/TLS → Edge Certificates** → Always Use HTTPS **On**, Minimum TLS **1.2**.
4. **SSL/TLS → Origin Server → Create Certificate** → RSA (2048), hostnames `myrecap.pinlonmail.com`
   (+ `*.pinlonmail.com`), 15 years → save the two boxes as `windows\certs\origin.pem` and `origin.key`.
5. **Speed → Optimization** → **Rocket Loader OFF** (it breaks the app's JavaScript).
6. **Caching → Configuration** → Browser Cache TTL = *Respect Existing Headers*.
7. **Rules → Cache Rules** → "Bypass API": URI Path starts with `/api/` → **Bypass cache**.
8. **Network** → WebSockets **On**.

> Cloudflare limits each request to 100 MB (Free/Pro). The app uploads large videos in 32 MB chunks, so 2 GB
> uploads work. Cloudflare closes idle requests after 100 s; rendering runs in the background worker and the
> progress stream sends keep-alive pings, so that is fine.

---

## 2. Manual install (Linux shell, no Windows)
```bash
ssh root@85.93.9.195
apt-get update && apt-get install -y git
git clone https://github.com/Rimurutempest187/myrecap.git /opt/recapai
cd /opt/recapai
mkdir -p deploy/certs
nano deploy/certs/origin.pem     # paste the Origin Certificate
nano deploy/certs/origin.key     # paste the Private Key
chmod 600 deploy/certs/origin.key
bash deploy/install.sh myrecap.pinlonmail.com your-email@gmail.com
```
`install.sh` refuses to continue if the certificate is missing, invalid, or does not match the key.
At the end it prints the admin login (also in `/root/recapai-admin-password.txt`).

---

## 3. First login & AI setup
1. Open **https://myrecap.pinlonmail.com** → **Log in** with the admin email/password → **Account** → change the password.
2. **Admin → AI Models & Keys → Add provider key** → *Google Gemini* → paste the key → **Save & test**
   (it must say the model list loaded — from Germany it will).
3. On the Gemini card click **Recommended** → adds chat models, 8 Burmese voices, dialogue transcription.
4. **Task routing**
   - Vision analysis + Burmese script writer → **Gemini 3 Flash** (fallback **Gemini 3.1 Flash-Lite**)
   - Speech-to-text → **Gemini dialogue transcription**
   - Default voice → **Gemini Kore** → **Save routing**
5. **New Recap** → upload a short video → keep **Auto-Pilot** on → watch the progress bar.

---

## 4. Day-to-day operations
From Windows (easiest):
```powershell
.\windows\deploy-vps.ps1              # deploy the latest GitHub code (backup → rebuild → restart)
.\windows\deploy-vps.ps1 -Doctor      # full health report
.\windows\deploy-vps.ps1 -Status      # container status
.\windows\deploy-vps.ps1 -Logs        # live logs (Ctrl+C)
.\windows\deploy-vps.ps1 -Restart     # restart and wait until healthy
.\windows\deploy-vps.ps1 -Admin       # show the admin login
.\windows\deploy-vps.ps1 -SetAdminPassword   # new random admin password
```

On the server:
```bash
cd /opt/recapai
C="docker compose -f docker-compose.yml -f deploy/docker-compose.cloudflare.yml"
bash deploy/doctor.sh          # health report
$C ps                          # status
$C logs -f --tail=100 api      # API logs (worker / web / caddy too)
$C restart worker
bash deploy/update.sh          # backup → pull → rebuild → restart
```

| Task | Command |
|---|---|
| Manual DB backup | `$C exec -T postgres sh -c 'pg_dump -U $POSTGRES_USER $POSTGRES_DB' \| gzip > backup.sql.gz` |
| Restore DB | `gunzip -c backup.sql.gz \| $C exec -T postgres sh -c 'psql -U $POSTGRES_USER $POSTGRES_DB'` |
| Media disk usage | `docker system df -v \| grep media` |
| More render capacity | `$C up -d --scale worker=2` (needs CPU/RAM) |

Back up two things off the server regularly: `/var/backups/recapai/*.sql.gz` and the `.env` file —
without `.env` the encrypted API keys cannot be decrypted.

---

## 5. Troubleshooting
| Symptom | Fix |
|---|---|
| Script says **Cannot reach 85.93.9.195 port 22** | VPS not running, or port 22 closed in the provider panel |
| **Permission denied (publickey,password)** | Wrong root password — or the provider only allows key login: rerun with `-KeyFile C:\path\key.pem` |
| **Cannot bind to port 443** during install | Another web server holds it; the installer stops apache2/nginx automatically — if it is something else, stop it |
| Cloudflare **Error 521/522** | Ports 80/443 closed in the **provider** firewall, or Caddy down: `-Doctor` |
| Cloudflare **Error 525/526** | SSL mode not Full (strict), or the origin certificate is for another hostname → `-CloudflareOnly` |
| Cloudflare **Error 1033/530** | Nothing is listening — the containers are down: `-Status`, `-Logs` |
| `403 Forbidden` opening `http://85.93.9.195` directly | Expected — the server only answers Cloudflare traffic |
| Upload stuck / failing | Rocket Loader off, Cache Rule bypasses `/api/` |
| "No AI model is configured" | Admin → AI Models & Keys → Gemini key → **Recommended** → Save routing |
| Gemini **429** | Free keys have daily limits — enable billing in Google AI Studio |
| Gemini "not available in this country" | The server is in an unsupported country — move it to an EU/US VPS (this one, Germany, is fine) |
| Renders slow | More vCPU; `FFMPEG_PRESET=superfast` in `/opt/recapai/.env`, then `bash deploy/update.sh` |

---

## 6. Optional: unlimited storage with Cloudflare R2
When the disk fills up, move media to R2 (no egress fees):
1. Cloudflare → **R2** → Create bucket `recapai-media` → **Manage API tokens** → token with Object Read & Write.
2. Bucket → Settings → **CORS**: allow origin `https://myrecap.pinlonmail.com`, methods `GET, PUT, HEAD`, headers `*`.
3. In `/opt/recapai/.env` set:
   ```
   STORAGE_DRIVER=r2
   R2_ACCOUNT_ID=<account id>
   S3_ACCESS_KEY_ID=<key>
   S3_SECRET_ACCESS_KEY=<secret>
   S3_BUCKET=recapai-media
   ```
4. `bash deploy/update.sh` (new uploads go to R2; the browser uploads straight to R2, bypassing the server).

---

## 7. What about Option A (running on your own PC)?
`.\windows\run-tunnel.ps1` still works, but it needs the PC switched on, and **the Gemini API does not serve
Myanmar**, so AI features fail when the app runs on a PC there. Use the VPS. If you ever switch the domain
back to a tunnel, run `-CloudflareOnly` again after returning to the VPS to restore the A record.
