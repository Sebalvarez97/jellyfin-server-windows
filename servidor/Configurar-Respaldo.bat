@echo off
rem Abre Configurar-Respaldo.ps1 como administrador (Windows pide confirmacion): destinos, passphrase y tarea
powershell.exe -NoProfile -Command "Start-Process powershell.exe -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -NoExit -File \"%~dp0Configurar-Respaldo.ps1\"'"
