"""Optional Google Drive upload for the files Personaa builds (OAuth, 'drive.file' scope only).

drive.file means Personaa can only see and change files IT created, never the rest of your Drive.
Setup (once): create an OAuth client of type "Desktop app" in Google Cloud Console, download the JSON and save it as
backend/data/google_client_secret.json, then press "Connect Google Drive" in Personaa -> Settings.
"""
from __future__ import annotations

import importlib.util
import json
import threading
from pathlib import Path
from typing import Any

SCOPES = ["https://www.googleapis.com/auth/drive.file"]
FOLDER_MIME = "application/vnd.google-apps.folder"
SECRET_NAME = "google_client_secret.json"
TOKEN_NAME = "google_drive_token.json"
LIBS = ("googleapiclient", "google_auth_oauthlib", "google.oauth2")
PIP_PACKAGES = ["google-api-python-client", "google-auth-oauthlib", "google-auth-httplib2"]

_CONNECT = {"state": "idle", "error": ""}  # idle | waiting | done | error
_LOCK = threading.Lock()


class DriveError(Exception):
    pass


def libs_installed() -> bool:
    try:
        return all(importlib.util.find_spec(m) is not None for m in LIBS)
    except Exception:
        return False


def _paths(data_dir: Path) -> tuple[Path, Path]:
    d = Path(data_dir)
    return d / SECRET_NAME, d / TOKEN_NAME


def status(data_dir: Path) -> dict[str, Any]:
    secret, token = _paths(data_dir)
    return {
        "libs": libs_installed(),
        "client_secret": secret.exists(),
        "connected": token.exists(),
        "connecting": _CONNECT["state"] == "waiting",
        "error": _CONNECT["error"] if _CONNECT["state"] == "error" else "",
        "secret_path": str(secret),
    }


def start_connect(data_dir: Path) -> dict[str, Any]:
    """Opens the Google sign-in page in the browser ON THE PC and waits (in the background) for the approval."""
    if not libs_installed():
        raise DriveError("The Google libraries are not installed yet. Restart start_pc_server.bat (it installs them).")
    secret, token = _paths(data_dir)
    if not secret.exists():
        raise DriveError(f"Save your Google OAuth client file as {secret} first (see the setup steps), then try again.")
    with _LOCK:
        if _CONNECT["state"] == "waiting":
            return {"started": True, "note": "Waiting for you to finish signing in on the PC."}
        _CONNECT.update(state="waiting", error="")

    def run() -> None:
        try:
            from google_auth_oauthlib.flow import InstalledAppFlow  # type: ignore

            flow = InstalledAppFlow.from_client_secrets_file(str(secret), SCOPES)
            creds = flow.run_local_server(port=0, open_browser=True, timeout_seconds=300,
                                          authorization_prompt_message="", success_message="Personaa is connected to Google Drive. You can close this tab.")
            token.write_text(creds.to_json(), encoding="utf-8")
            _CONNECT.update(state="done", error="")
        except Exception as exc:  # noqa: BLE001
            _CONNECT.update(state="error", error=f"{type(exc).__name__}: {str(exc)[:200]}")

    threading.Thread(target=run, daemon=True).start()
    return {"started": True, "note": "A Google sign-in page opened on the PC. Approve it there."}


def disconnect(data_dir: Path) -> None:
    _, token = _paths(data_dir)
    try:
        token.unlink()
    except FileNotFoundError:
        pass
    _CONNECT.update(state="idle", error="")


def _service(data_dir: Path) -> Any:
    from google.auth.transport.requests import Request  # type: ignore
    from google.oauth2.credentials import Credentials  # type: ignore
    from googleapiclient.discovery import build  # type: ignore

    _, token = _paths(data_dir)
    if not token.exists():
        raise DriveError("Google Drive is not connected yet (Personaa > Settings > Documents & Drive > Connect).")
    creds = Credentials.from_authorized_user_file(str(token), SCOPES)
    if not creds.valid:
        if creds.refresh_token:
            creds.refresh(Request())
            token.write_text(creds.to_json(), encoding="utf-8")
        else:
            raise DriveError("The Google sign-in expired. Press Connect Google Drive again.")
    return build("drive", "v3", credentials=creds, cache_discovery=False)


def _q(s: str) -> str:
    return s.replace("\\", "\\\\").replace("'", "\\'")


def ensure_folder(svc: Any, name: str, known_id: str = "") -> str:
    if known_id:
        try:
            f = svc.files().get(fileId=known_id, fields="id,trashed,name").execute()
            if not f.get("trashed") and f.get("name") == name:
                return str(f["id"])
        except Exception:
            pass
    res = svc.files().list(q=f"mimeType='{FOLDER_MIME}' and name='{_q(name)}' and trashed=false", fields="files(id,name)", pageSize=5).execute()
    for f in res.get("files", []):
        return str(f["id"])
    made = svc.files().create(body={"name": name, "mimeType": FOLDER_MIME}, fields="id").execute()
    return str(made["id"])


def upload(data_dir: Path, path: Path, folder: str, mime: str, known_folder_id: str = "", drive_id: str = "") -> dict[str, str]:
    """Uploads (or replaces, when `drive_id` is given) one file. Returns {id, link, folder_id}."""
    from googleapiclient.http import MediaFileUpload  # type: ignore

    svc = _service(data_dir)
    folder_id = ensure_folder(svc, folder or "Personaa", known_folder_id)
    media = MediaFileUpload(str(path), mimetype=mime, resumable=False)
    out = None
    if drive_id:
        try:
            out = svc.files().update(fileId=drive_id, media_body=media, fields="id,webViewLink").execute()
        except Exception:
            out = None  # deleted on Drive meanwhile: make a new copy below
    if out is None:
        out = svc.files().create(body={"name": path.name, "parents": [folder_id]}, media_body=media, fields="id,webViewLink").execute()
    return {"id": str(out.get("id", "")), "link": str(out.get("webViewLink", "")), "folder_id": folder_id}
