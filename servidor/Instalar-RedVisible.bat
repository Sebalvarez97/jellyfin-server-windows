@echo off
rem Crea la tarea "Media - Red visible" (LocalService): ping a la red cada 2 minutos para que los aparatos encuentren la PC.
rem Pide permiso de administrador (Windows pide confirmacion). Para sacarla: Instalar-RedVisible.bat quitar
set "EXTRA="
if /i "%~1"=="quitar" set "EXTRA=-Quitar"
%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -Command "Start-Process -FilePath '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe' -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -NoExit -File \"%~dp0Instalar-RedVisible.ps1\" %EXTRA%'"
