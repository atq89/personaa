# Personaa PC Private AI Server (Ollama + Kokoro + Remote Access)

## 1. Install Ollama + Falcon on your PC
1. Install Ollama from https://ollama.com
2. Pull Falcon (or your preferred model):
   `ollama pull falcon3:7b`

## 2. (Optional) Enable Kokoro Neural Voice on your PC
Run once in PowerShell inside `backend\`:
```powershell
pip install -r pc_requirements.txt
```

## 3. Start the Personaa PC Server
Double-click `start_pc_server.bat` (or run `python backend/pc_server.py`).
Copy the **API Token** printed in the console.

## 4. Connect from anywhere (Far away over Internet)
- **Option A — Cloudflare Tunnel (Free HTTPS URL):**
  ```powershell
  cloudflared tunnel --url http://127.0.0.1:8787
  ```
  Copy the `https://....trycloudflare.com` URL (or set up a permanent named tunnel with your domain).
- **Option B — Tailscale (Private Mesh VPN on PC + Phone):**
  Use your PC's Tailscale IP/HTTPS URL (e.g. `https://mypc.tailnet.ts.net:8787` with `tailscale serve`).

## 5. Enter in Personaa Android App -> Settings
- **PC Server / Cloud URL**: your Cloudflare / Tailscale HTTPS URL
- **PC Server API Token (X-PA-Token)**: the API Token printed by `pc_server.py`
- Tap **Test PC Server Connection**, then **Save Settings**.

## 6. Phone Calls vs Twilio
- **Android In-App Free AI Call**: uses your PC's Ollama + Kokoro voice directly (no Twilio needed).
- **Real Cellular/PSTN Calls**: Android does not allow apps to inject AI audio into carrier SIM calls. Point a Twilio Voice number webhook (`POST`) to `https://YOUR_TUNNEL_URL/twilio/voice` — Twilio only routes the call audio while **your PC runs Ollama (Falcon) + voice for free/privately**.
