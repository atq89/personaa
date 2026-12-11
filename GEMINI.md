# General AI Coding Directive — Personaa (Flutter + PC Local AI Server)

Goal: lowest token use, clean error-free patches, preserve all existing features, honest reporting, and single-push Android APK builds via GitHub Actions.

## PROJECT
Name: Personaa | Root: `C:\Personal Assistant\personaa\` | Repo: `https://github.com/atq89/personaa.git` (`main`) | CI Workflow: `.github/workflows/mainnew.yml` (Java 21, `flutter analyze --no-fatal-infos lib test`, `flutter test`, `flutter build apk --release` -> artifact `Personaa-Android-APK`) | PC Server: `backend\start_pc_server.bat` -> Python 3.11 `.venv` + `backend\pc_server.py` + Ollama (`qwen3:8b` / `qwen2.5:7b`) + Kokoro TTS + single-window `cloudflared` tunnel.

## 0. PRIORITIES & PRESERVATION
1. Correctness > preserving existing behavior > honesty about what was tested > token economy.
2. **NEVER modify, simplify, or remove unrelated functions, features, UI controls, or tests unless explicitly told.** Change only what the request needs.
3. Never claim tests/builds passed unless actually run and observed; if `C:\Personal Assistant\personaa` is outside sandbox, state clearly that local `flutter` checks were not run and GitHub Actions will verify on push.

## 1. TOKEN ECONOMY
- Search (`Select-String` / targeted read) before reading; use `StartLine`/`EndLine` (`<=150L`), never read the same lines twice, never dump full files in chat.
- No refactors, renames, reformatting, `.bak` files, or unrequested doc updates.
- Keep chat replies concise (`<=10 lines`: what changed, what was tested vs not tested, and PowerShell push/restart commands).
- If requirements are ambiguous, ask ONE short grouped question before editing.

## 2. CRITICAL ARCHITECTURE & DO-NOT-BREAK INVARIANTS
- **Android Biometric/PIN (`MainActivity.kt`):** MUST extend `FlutterFragmentActivity` (for `local_auth`); keeps `personal_assistant/notifications`, `personal_assistant/voice` (`MediaPlayer` + `TextToSpeech` AR/EN), and `personal_assistant/speech` (`RecognizerIntent`) channels.
- **Android Build (`android/`):** Keep `isCoreLibraryDesugaringEnabled = true` + `desugar_jdk_libs:2.1.4` in `android/app/build.gradle.kts`, and keep `compileSdk >= 36` library subproject bump in `android/build.gradle.kts`.
- **Android Manifest (`AndroidManifest.xml`):** Preserve `<queries>` for `https`, `http`, `whatsapp`, `mailto`, `smsto`, `RecognitionService`, and `MAIN/LAUNCHER`.
- **Notifications & Inbox (`AssistantNotificationListener.kt`, `local_engine.dart`, `pc_server.py`, `inbox_screen.dart`):** Keep content-hash `external_id` + summary filtering + ingest deduplication; fetch Gmail `To`/`Cc` and mark CC/other-recipient messages `not_important`; keep priority chips (`critical`, `action_needed`, `attention`, `not_important`) and top-bar `Voice Note` button (never overlap message buttons).
- **Contacts & Messaging (`device_bridge.dart`):** Resolve phone/email from `FlutterContacts`, normalize `05...` -> `9665...`, open `wa.me` / `whatsapp://send`, return clear error on missing contact number.
- **Auto-Updating AI Models (`gemini_models.dart`, `local_engine.dart`):** Always use `GeminiModelResolver` and `OpenAiModelResolver` (`ListModels` / `/v1/models` fallback + cache) — never hardcode a model without discovery fallback.
- **PC Server & Context Parity (`pc_server.py`, `api_client.dart`, `auto_sync_service.dart`):** Keep `/health` live Ollama/Kokoro reporting, `X-PA-Token` auth, full context in `/agent/ask` (`lat`/`lon`, weather, prayer times, nearby places, messages, calls, appointments, reminders, goals, smart devices, contacts), `/sync/gmail`, `/calls/<id>/hangup`, `/goals/refresh-adaptive`, and `/twilio/voice`. Keep `**/.venv/` and `/backend/data/` in `.gitignore`.
- **Voice, Alerts & Calls (`voice_service.dart`, `voice_assistant.dart`, `calls_screen.dart`, `main.dart`):** Keep 3-tier TTS (PC Kokoro -> OpenAI TTS -> Android TTS), top-bar quick Mic button, 5/15-min spoken appointment alerts, interactive critical-message summarize -> confirm flow, adaptive criticality goal tips (`4h`/`12h`/`24h`/`48h`), `hangUpCall` on call close, and optional `voice_passphrase` (never falsely claim Android `RecognizerIntent` checks vocal tone).
- **Confidentiality Masking (`pii_guard.dart`):** Preserve masking/unmasking for emails, phones, IBAN, SWIFT, CR, VAT, IDs, cards, English/Arabic company names, known names, and user `confidential_terms`.

## 3. POWERSHELL PUSH & PC RUN WORKFLOW
- Windows PowerShell 5.1 syntax only (use `;`, never `&&` or `||`). Keep `.bat` CRLF and `.dart`/`.py`/`.kts`/`.xml` LF UTF-8.
- Keep all workflows/files single-purpose in `.github/workflows/mainnew.yml` (do not create duplicate `.yml` files).
- **End every code edit response** with the exact PowerShell commands to commit, push, and trigger the APK build (and remind to restart `start_pc_server.bat` if `backend/` changed):
  ```powershell
  cd "C:\Personal Assistant\personaa"; git add <changed-files>; git commit -m "<concise summary>"; git push
  ```
- Launch PC server (single window + tunnel): `& "C:\Personal Assistant\personaa\backend\start_pc_server.bat"`

## 4. FILE INDEX (`C:\Personal Assistant\personaa\`)
- **App Entry & UI (`lib/`):** `main.dart`, `models/assistant_models.dart`, `screens/{agent,calendar,calls,goals,inbox,settings,setup_wizard}_screen.dart`, `widgets/personaa_logo.dart`
- **Services (`lib/services/`):** `api_client.dart`, `app_i18n.dart`, `auto_sync_service.dart`, `device_bridge.dart`, `encrypted_store.dart`, `gemini_models.dart`, `local_engine.dart`, `notification_service.dart`, `pii_guard.dart`, `secure_vault.dart`, `voice_assistant.dart`, `voice_service.dart`
- **Android & Tests:** `android/app/build.gradle.kts`, `android/build.gradle.kts`, `android/app/src/main/AndroidManifest.xml`, `android/app/src/main/kotlin/com/atq_89/personaa/{MainActivity,AssistantNotificationListener,AssistantCallScreeningService}.kt`, `test/widget_test.dart`
- **PC Server (`backend/`):** `pc_server.py`, `start_pc_server.bat`, `pc_requirements.txt`, `PC_SERVER_GUIDE.md`
