@echo off
rem Crea la tarea "Media - Espacio libre" (LocalService): detiene las descargas si el disco se esta por llenar.
rem Pide permiso de administrador (Windows pide confirmacion). Para sacarla: Instalar-EspacioLibre.bat quitar
set "EXTRA="
if /i "%~1"=="quitar" set "EXTRA=-Quitar"
%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -Command "Start-Process -FilePath '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe' -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -NoExit -File \"%~dp0Instalar-EspacioLibre.ps1\" %EXTRA%'"
