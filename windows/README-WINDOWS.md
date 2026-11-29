# RecapAI — Windows PowerShell လမ်းညွှန် (အလွယ်ဆုံးနည်း)

## 0. တစ်ကြိမ်သာ ပြင်ဆင်ရန်
PowerShell ကို **Run as Administrator** နဲ့ဖွင့်ပြီး:
```powershell
winget install --id Git.Git -e
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned -Force
```
(Windows 10/11 မှာ `ssh` / `scp` ပါပြီးသားပါ။ မရှိရင်: `Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0`)

PowerShell ကို ပိတ်ပြီး ပြန်ဖွင့်ပါ။

## 1. Code ကို ကွန်ပျူတာထဲ ဆွဲချ
```powershell
cd $HOME\Desktop
git clone https://github.com/Rimurutempest187/myrecap.git
cd myrecap
```

## ⚠️ (မူလ) Option A — ကိုယ့် Windows PC ကနေ ဖွင့်ခြင်း — **ယခု အသုံးမပြုတော့ပါ**

> ❗ PC ဖွင့်ထားမှ ရပါတယ်။ ပိုအရေးကြီးတာက **Google က မြန်မာနိုင်ငံမှာ Gemini API မဖွင့်ပေးပါ**။ ဒါကြောင့် PC ပေါ်မှာ
> run ရင် မြန်မာစာ script ရေးတာ၊ အသံထွက်တာ၊ transcription အားလုံး fail ဖြစ်ပါတယ် (key မှန်နေလည်း)။
> **အခု အသုံးပြုရမှာက အပေါ်က အပိုင်း 2 — VPS `85.93.9.195` (Germany) ပါ။**
> ဒီအပိုင်းကို သိမ်းထားချင်ရင်/ပြန်စမ်းချင်ရင်သာ ဖတ်ပါ။

Cloudflare Tunnel သုံးလို့ router port-forward၊ static IP မလိုပါ။ PC ဖွင့်ထားပြီး Docker Desktop run နေသရွေ့ website အလုပ်လုပ်ပါတယ်။

**A1. Docker Desktop ထည့်ပါ** (တစ်ကြိမ်သာ၊ Administrator PowerShell):
```powershell
winget install --id Docker.DockerDesktop -e
```
PC restart → Docker Desktop ဖွင့် → "Engine running" (အစိမ်း) ဖြစ်တဲ့ထိ စောင့်ပါ။
Settings → General → "Start Docker Desktop when you sign in" ကို အမှန်ခြစ်ထားပါ။
(RAM 8GB+ အကြံပြု။ Settings → Resources မှာ Memory 4GB+ ပေးပါ။)

**A1b. (C: နေရာမလောက်ရင်) Docker disk ကို D: သို့ ရွှေ့ပါ**
Docker Desktop → ⚙️ Settings → Resources → Advanced → **Disk image location** → `Browse` → `D:\DockerData` (folder အသစ်) → **Apply & restart**။
ရွှေ့ပြီးရင် `docker system prune -a -f` နဲ့ ပျက်နေတဲ့ download ဟောင်းတွေ ရှင်းပါ။ Database, video ဖိုင်တွေ အားလုံး D: ပေါ်မှာ သိမ်းသွားပါမယ်။

**A2. Cloudflare API Token ဖန်တီးပါ** — https://dash.cloudflare.com/profile/api-tokens → Create Token → Custom token:

| Type | Permission | Access |
|---|---|---|
| Account | Cloudflare Tunnel | Edit |
| Zone | DNS | Edit |
| Zone | Zone | Read |

Zone Resources → Include → Specific zone → `pinlonmail.com` → Create → token ကို copy ထားပါ။

**A3. Run ပါ** (`myrecap` folder ထဲက PowerShell):
```powershell
.\windows\run-tunnel.ps1
```
ပထမဆုံးအကြိမ် token တောင်းပါမယ် (paste လုပ်ပြီး Enter)။ Script က tunnel ဆောက်၊ DNS ချိတ်၊ secrets ထုတ်၊ build လုပ်ပြီး အားလုံး start ပေးပါတယ် (ပထမ build ~10-20 မိနစ်)။
ပြီးရင် https://myrecap.pinlonmail.com ဖွင့်ပြီး admin email/password (script ပြတဲ့အတိုင်း) နဲ့ login → **Admin → AI Models** မှာ Gemini API key ထည့် → "Recommended" နှိပ်ပါ။

> ⚠️ `myrecap.pinlonmail.com` အတွက် Cloudflare DNS မှာ A record (VPS IP) ရှိပြီးသားဆိုရင် script က tunnel CNAME နဲ့ အစားထိုးပါမယ်။

**A4. (အကြံပြု) GitHub က image တွေ build ပေးအောင် တစ်ကြိမ်ဖွင့်ပါ** — PC မှာ build မလုပ်ရတော့လို့ Docker crash မဖြစ်တော့ပါ၊ ပိုမြန်ပါတယ်:
```powershell
.\windows\enable-cloud-build.ps1
```
GitHub Actions မှာ "Docker images" အစိမ်းဖြစ်ရင် package ၃ ခု (myrecap-api / worker / web) ကို **Public** ပြောင်းပါ (script က link ပြပေးပါမယ်)။ ပြီးရင် `run-tunnel.ps1` က download ပဲ လုပ်ပါတော့မယ်။

**နေ့စဉ်သုံး command များ:**
```powershell
.\windows\run-tunnel.ps1            # start (PC restart ပြီးတိုင်း)
.\windows\run-tunnel.ps1 -Status    # အခြေအနေ
.\windows\run-tunnel.ps1 -Logs      # log ကြည့်
.\windows\run-tunnel.ps1 -Update    # GitHub က code အသစ် ဆွဲပြီး rebuild
.\windows\run-tunnel.ps1 -Backup    # database backup (backups\ folder)
.\windows\run-tunnel.ps1 -Stop      # ရပ်
.\windows\run-tunnel.ps1 -Quick     # domain မသုံးဘဲ ယာယီ https://xxxx.trycloudflare.com
.\windows\run-tunnel.ps1 -ResetToken # Cloudflare token အသစ်ထည့်
.\windows\run-tunnel.ps1 -ShowLogin  # Admin email / password ပြန်ကြည့်
.\windows\run-tunnel.ps1 -Doctor     # ပြဿနာရှာ report (အကုန် copy ကူးပို့ပါ)
.\windows\run-tunnel.ps1 -ResetPassword                          # password အသစ် (random)
.\windows\run-tunnel.ps1 -ResetPassword -NewPassword "MyPass123!" # ကိုယ်ကြိုက်တဲ့ password
```

**Option A ပြဿနာများ:**
- `Docker is not running` → Docker Desktop ဖွင့်ပြီး အစိမ်းဖြစ်တဲ့ထိ စောင့်ပါ။
- Cloudflare `403 / Authentication error` → token permission ၃ ခု ပြန်စစ်ပြီး `-ResetToken`။
- Site `Error 1033` → cloudflared မ run သေး: `-Status` / `-Logs` စစ်ပါ။
- Job progress live မပြရင်လည်း app က polling နဲ့ အလိုအလျောက် update လုပ်ပါတယ်။

---

## 2. VPS ပေါ် တင်ခြင်း — အဓိက လမ်းကြောင်း (`85.93.9.195`)

**Server:** `85.93.9.195` (Frankfurt, Germany) — Gemini API ရနိုင်တဲ့ နိုင်ငံမို့ မြန်မာစာ script + အသံ အားလုံး အလုပ်လုပ်ပါတယ်။
**Domain:** `myrecap.pinlonmail.com` (Cloudflare Proxied + SSL Full (strict))

### အဆင့် 1 — ကွန်ပျူတာထဲမှာ code ရယူပါ (တစ်ကြိမ်သာ)
```powershell
cd $HOME\Desktop
git clone https://github.com/Rimurutempest187/myrecap.git
cd myrecap
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned -Force
```

### အဆင့် 2 — Deploy လုပ်ပါ (command တစ်ကြောင်း)
```powershell
.\windows\deploy-vps.ps1 -Email သင့်email@gmail.com
```

Script က အောက်ပါအတိုင်း အလိုအလျောက် လုပ်ပေးပါတယ်:

| အဆင့် | လုပ်ဆောင်ချက် |
|---|---|
| 1 | SSH ချိတ် — **ပထမဆုံးအကြိမ်မှာ root password ကို တစ်ခါပဲ ရိုက်ခိုင်းပါမယ်**။ ပြီးရင် key ထည့်ပေးလိုက်လို့ နောက်ပိုင်း ဘယ်တော့မှ မတောင်းတော့ပါ |
| 2 | Cloudflare DNS — `A myrecap.pinlonmail.com → 85.93.9.195` (Proxied 🟠) ဖန်တီး၊ အဟောင်း A/CNAME (tunnel) ကို ဖျက် |
| 3 | Cloudflare SSL — Full (strict)၊ Always HTTPS၊ TLS 1.2၊ Rocket Loader Off |
| 4 | Origin Certificate — API ကနေ အလိုအလျောက် ဖန်တီးပြီး `windows\certs\` မှာ သိမ်း (မရရင် Notepad နဲ့ ၂ မိနစ် လုပ်နည်း ပြပါမယ်) |
| 5 | Server စစ် — OS, vCPU, RAM, disk, port 80/443 |
| 6 | Code — `/opt/recapai` ထဲ clone + certificate တင် |
| 7 | Install — Docker, swap, firewall, random secrets ပါတဲ့ `.env`, build, start, နေ့စဉ် DB backup |
| 8 | စစ်ဆေး — container health + `https://…/api/health` → admin email/password ပြ |

⏱ ပထမအကြိမ် build က **၅–၁၅ မိနစ်** ကြာပါတယ် (FFmpeg + Noto Myanmar font + Next.js build)။ နောက်ပိုင်း ပြောင်းတဲ့အပိုင်းပဲ ပြန် build လုပ်ပါတယ်။

### Cloudflare API Token (DNS/SSL/Certificate အလိုအလျောက် လုပ်ချင်ရင်)
`dash.cloudflare.com → My Profile → API Tokens → Create Token → Custom token`

| Type | Permission | Access |
|---|---|---|
| Zone | DNS | Edit |
| Zone | Zone Settings | Edit |
| Zone | SSL and Certificates | Edit |
| Zone | Zone | Read |
| Account | Cloudflare Tunnel | Edit (Option A tunnel အဟောင်း ရှင်းရန် — မလိုလည်းရ) |

Zone Resources → Include → Specific zone → `pinlonmail.com` → Create → copy။

Script က token တောင်းရင် paste လုပ်ပါ (Windows DPAPI နဲ့ encrypt လုပ်ပြီး `%LOCALAPPDATA%\Recapai\` မှာ သိမ်းထားပါတယ်)။
Enter ပဲ နှိပ်ပြီး ကျော်လည်း ရပါတယ် — အဲဒီအခါ DNS record ကို ကိုယ်တိုင် ထည့်ရမယ်ဆိုတာ ပြပေးပါမယ်၊ ကျန်တာအားလုံး အလုပ်လုပ်ပါတယ်။

```powershell
.\windows\deploy-vps.ps1 -Email you@gmail.com -CloudflareToken <token>   # လုံးဝ automatic
.\windows\deploy-vps.ps1 -ResetToken        # token အသစ် ပြန်တောင်း
.\windows\deploy-vps.ps1 -CloudflareOnly     # DNS/SSL/certificate ပဲ ပြင်ရန်
```

### SSH key ဖိုင်နဲ့ ချိတ်ရင် (password မဟုတ်)
```powershell
.\windows\deploy-vps.ps1 -KeyFile C:\Users\me\Downloads\vps-key.pem -Email you@gmail.com
```
(`root` မဟုတ်ရင်: `-User ubuntu` ၊ port မတူရင်: `-Port 2222`)

### အဆင့် 3 — ပြီးရင် ဘာလုပ်မလဲ
1. https://myrecap.pinlonmail.com ဖွင့် → script ပြတဲ့ admin email/password နဲ့ login → **Account** → password ပြောင်း
2. **Admin → AI Models & Keys → Add provider key** → *Google Gemini* → key ထည့် → **Save & test**
3. Gemini card မှာ **Recommended** နှိပ် (chat model, မြန်မာအသံ ၈ မျိုး, dialogue transcription ထည့်ပေးတယ်)
4. **Task routing** — vision/script = **Gemini 3 Flash**၊ voice = **Gemini Kore** → **Save routing**
5. **New Recap** → ဗီဒီယို တင်ပါ → **Auto-Pilot** ဖွင့်ထား → progress bar ကြည့်ပါ

## 3. နောက်ပိုင်း Update လုပ်ခြင်း
```powershell
.\windows\push-to-github.ps1 "ဘာပြင်လဲ ရေးပါ" -Deploy
```
GitHub သို့ push → VPS ပေါ် အလိုအလျောက် update (database backup အရင်ယူပါတယ်)။
Code ကို GitHub မတင်ဘဲ တိုက်ရိုက် deploy ချင်ရင်: `.\windows\deploy-vps.ps1`

## 4. အသုံးဝင်တဲ့ command များ
| လုပ်ချင်တာ | Command |
|---|---|
| Deploy / update (latest GitHub code) | `.\windows\deploy-vps.ps1` |
| ကျန်းမာရေး အစီရင်ခံစာ (RAM, disk, health, Gemini, TLS) | `.\windows\deploy-vps.ps1 -Doctor` |
| Server status | `.\windows\deploy-vps.ps1 -Status` |
| Log ကြည့်ရန် | `.\windows\deploy-vps.ps1 -Logs` (ရပ်ရန် Ctrl+C) |
| App ပြန် restart + healthy ဖြစ်တဲ့ထိ စောင့် | `.\windows\deploy-vps.ps1 -Restart` |
| Admin email/password ကြည့် | `.\windows\deploy-vps.ps1 -Admin` |
| Admin password အသစ် သတ်မှတ် | `.\windows\deploy-vps.ps1 -SetAdminPassword` |
| တကယ် မ run ဘဲ အဆင့်တွေ ကြည့်ရန် (စမ်းရန်) | `.\windows\deploy-vps.ps1 -DryRun -Email you@gmail.com` |
| ကိုယ့်စက်ပေါ် စမ်းရန် (Docker Desktop လို) | `.\windows\run-local.ps1` → http://localhost:8080 |
| ကိုယ့်စက်ပေါ် ရပ်ရန် | `.\windows\run-local.ps1 -Stop` |

## ပြဿနာ ဖြေရှင်းခြင်း
| Error | ဖြေရှင်းနည်း |
|---|---|
| `running scripts is disabled` | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned -Force` |
| `Cannot reach 85.93.9.195 port 22` | VPS မဖွင့်ထားလား၊ provider panel မှာ port 22 ပိတ်ထားလား |
| `Permission denied (publickey,password)` | root password မှန်လား။ password login ပိတ်ထားရင် `-KeyFile C:\path\key.pem` သုံး |
| `IDENTIFICATION HAS CHANGED` | `ssh-keygen -R 85.93.9.195` ပြီး ပြန် run |
| Cloudflare **521/522** | provider firewall မှာ port 80/443 ဖွင့်ပါ။ `-Doctor` နဲ့ စစ် |
| Cloudflare **525/526** | SSL = Full (strict) ဖြစ်ရမယ်၊ Origin Certificate က ဒီ domain အတွက် ဖြစ်ရမယ် → `-CloudflareOnly` |
| Cloudflare **1033/530** | container တွေ မလည်နေ → `-Status`, `-Logs` |
| Gemini "not available in this country" | Server က support မရှိတဲ့ နိုင်ငံမှာ။ ဒီ VPS (Germany) မှာတော့ ရပါတယ် |
| Gemini 429 | Free key ရဲ့ နေ့စဉ် limit ပြည့်နေ — Google AI Studio မှာ billing ဖွင့် |

အသေးစိတ်: [`DEPLOY.md`](../DEPLOY.md)
