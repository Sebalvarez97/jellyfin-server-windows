@echo off
rem Instala el servicio de ingesta (carpeta input + tarea "Media - Ingesta" como LocalService).
rem Pide permiso de administrador (Windows pide confirmacion). Para sacar la tarea: Instalar-Ingesta.bat quitar
set "EXTRA="
if /i "%~1"=="quitar" set "EXTRA=-Quitar"
%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -Command "Start-Process -FilePath '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe' -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -NoExit -File \"%~dp0Instalar-Ingesta.ps1\" %EXTRA%'"
