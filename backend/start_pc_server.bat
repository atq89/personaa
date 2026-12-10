@echo off
cd /d "%~dp0"
if "%OLLAMA_MODEL%"=="" set OLLAMA_MODEL=falcon3:7b
python pc_server.py
pause
