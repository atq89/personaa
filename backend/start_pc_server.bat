@echo off
setlocal
cd /d "%~dp0"
if "%OLLAMA_MODEL%"=="" set "OLLAMA_MODEL=qwen3:8b"

REM 1. Ensure Python 3.11 is installed (required for Kokoro TTS wheels)
set "PY311="
REM Quotes are kept inside PY311 so paths with spaces (e.g. C:\Users\Ahmed Q) work.
py -3.11 -c "import sys; assert sys.version_info[:2] == (3, 11)" >nul 2>&1
if not errorlevel 1 (
    set PY311=py -3.11
) else if exist "%LocalAppData%\Programs\Python\Python311\python.exe" (
    set PY311="%LocalAppData%\Programs\Python\Python311\python.exe"
)

if not defined PY311 (
    echo Python 3.11 not found. Installing Python 3.11 via winget...
    winget install -e --id Python.Python.3.11 --accept-package-agreements --accept-source-agreements
    if exist "%LocalAppData%\Programs\Python\Python311\python.exe" (
        set PY311="%LocalAppData%\Programs\Python\Python311\python.exe"
    ) else (
        py -3.11 -V >nul 2>&1 && set PY311=py -3.11
    )
)

if not defined PY311 (
    echo Please install Python 3.11 from https://www.python.org/downloads/release/python-3119/ and re-run.
    pause
    exit /b 1
)

REM 2. Create/reuse isolated Python 3.11 venv for Kokoro + server
if not exist ".venv\Scripts\python.exe" (
    echo Creating Python 3.11 virtual environment...
    %PY311% -m venv .venv
    if errorlevel 1 (
        echo Failed to create Python 3.11 venv.
        pause
        exit /b 1
    )
)

set "VENV_PY=.venv\Scripts\python.exe"
"%VENV_PY%" -c "import kokoro, soundfile, piper, qrcode, faster_whisper" >nul 2>&1
if errorlevel 1 (
    echo Installing Kokoro ^(EN^), Piper ^(AR^) and Whisper ^(call transcripts^) dependencies in Python 3.11...
    "%VENV_PY%" -m pip install --upgrade pip
    "%VENV_PY%" -m pip install -r pc_requirements.txt
    if errorlevel 1 echo [WARN] Voice package install failed; check internet/Python 3.11 wheels. Server will still start.
)

set "NEED_AR_VOICE="
if not exist "data\voices\ar_JO-kareem-medium.onnx" set "NEED_AR_VOICE=1"
if not exist "data\voices\ar_JO-kareem-medium.onnx.json" set "NEED_AR_VOICE=1"
if "%NEED_AR_VOICE%"=="1" (
    "%VENV_PY%" -c "import piper" >nul 2>&1
    if not errorlevel 1 (
        echo Downloading local Arabic Piper voice ^(first time only^)...
        "%VENV_PY%" -c "import pc_server; pc_server._ensure_piper_arabic()"
    )
)

REM 3. Ensure Ollama is installed and running
if exist "%LocalAppData%\Programs\Ollama\ollama.exe" set "PATH=%LocalAppData%\Programs\Ollama;%PATH%"
where ollama >nul 2>&1
if errorlevel 1 (
    echo Ollama not found. Installing Ollama via winget...
    winget install -e --id Ollama.Ollama --accept-package-agreements --accept-source-agreements
    if exist "%LocalAppData%\Programs\Ollama\ollama.exe" set "PATH=%LocalAppData%\Programs\Ollama;%PATH%"
    where ollama >nul 2>&1
    if errorlevel 1 (
        echo Please install Ollama from https://ollama.com and re-run.
        pause
        exit /b 1
    )
)

ollama list >nul 2>&1
if errorlevel 1 (
    echo Starting Ollama service...
    start "" /min ollama serve
    timeout /t 6 >nul
)

REM 4. Pull Qwen 8B (fallback to Qwen 2.5 7B if needed)
ollama list | findstr /i "%OLLAMA_MODEL%" >nul 2>&1
if errorlevel 1 (
    echo Pulling local AI model %OLLAMA_MODEL% ^(first time only^)...
    ollama pull %OLLAMA_MODEL%
    if errorlevel 1 (
        echo Falling back to qwen2.5:7b...
        set "OLLAMA_MODEL=qwen2.5:7b"
        ollama pull qwen2.5:7b
    )
)

REM 5. Ensure cloudflared is installed for single-window remote tunnel
set "CF_OK="
where cloudflared >nul 2>&1 && set "CF_OK=1"
if exist "C:\Program Files (x86)\cloudflared\cloudflared.exe" set "CF_OK=1"
if exist "C:\Program Files\cloudflared\cloudflared.exe" set "CF_OK=1"
if "%CF_OK%"=="" (
    echo Installing cloudflared for remote HTTPS access...
    winget install -e --id Cloudflare.cloudflared --accept-package-agreements --accept-source-agreements
)

REM 6. OCR engine (Tesseract) for scanned PDFs and photos, Arabic + English
set "TESS_OK="
where tesseract >nul 2>&1 && set "TESS_OK=1"
if exist "C:\Program Files\Tesseract-OCR\tesseract.exe" set "TESS_OK=1"
if exist "C:\Program Files (x86)\Tesseract-OCR\tesseract.exe" set "TESS_OK=1"
if exist "%LocalAppData%\Programs\Tesseract-OCR\tesseract.exe" set "TESS_OK=1"
if "%TESS_OK%"=="" (
    echo Installing Tesseract OCR for scanned PDFs and photos ^(first time only; Windows may ask for permission^)...
    winget install -e --id UB-Mannheim.TesseractOCR --silent --accept-package-agreements --accept-source-agreements
)

REM 7. Check and fix everything the document features need (libraries, OCR language data, self-tests)
"%VENV_PY%" preflight.py

echo Starting Personaa PC Server + Remote Tunnel in ONE window...
"%VENV_PY%" pc_server.py
pause
