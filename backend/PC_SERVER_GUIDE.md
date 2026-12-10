# Personaa PC Private AI Server (Ollama + Kokoro + Remote Access)

## 1. Install Ollama + Qwen 8B on your PC
1. Install Ollama from https://ollama.com (or let `start_pc_server.bat` install it)
2. `start_pc_server.bat` automatically installs/uses **Python 3.11** (`.venv`), pulls **`qwen3:8b`** (falling back to `qwen2.5:7b`), and installs **Kokoro TTS**.

## 2. (Optional) Enable Kokoro Neural Voice on your PC
**`start_pc_server.bat` installs these automatically into a Python 3.11 `.venv`**, or run manually with Python 3.11:
```powershell
py -3.11 -m pip install -r pc_requirements.txt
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
- **Real Cellular/PSTN Calls**: Android does not allow apps to inject AI audio into carrier SIM calls. Point a Twilio Voice number webhook (`POST`) to `https://YOUR_TUNNEL_URL/twilio/voice` — Twilio only routes the call audio while **your PC runs Ollama (Qwen) + voice for free/privately**.
