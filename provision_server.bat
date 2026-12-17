@echo off
rem Duplo-clique neste ficheiro para correr o provision_server.ps1 sem
rem precisar de abrir o PowerShell manualmente ou ajustar a Execution Policy
rem a mao. Pede elevacao de Administrador (necessaria para instalar o
rem Docker Desktop e o GitHub CLI).

whoami /groups | find "S-1-16-12288" >nul
if %errorlevel% neq 0 (
    echo A pedir elevacao de Administrador...
    powershell -Command "Start-Process '%~f0' -Verb RunAs"
    exit /b
)

cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0provision_server.ps1"
echo.
pause
