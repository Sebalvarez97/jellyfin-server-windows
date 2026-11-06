@echo off
rem Abre el panel del servidor de medios (solo en esta PC: 127.0.0.1, sin administrador).
rem Si ya esta corriendo (tarea "Media - Panel"), abre otra ventana del mismo; si no, lo levanta y queda
rem en la bandeja de Windows. Sin ventana de consola: conhost --headless.
start "" "%SystemRoot%\System32\conhost.exe" --headless "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0panel\Panel-Media.ps1"
