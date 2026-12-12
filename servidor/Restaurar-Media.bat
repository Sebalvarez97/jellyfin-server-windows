@echo off
rem Abre Restaurar-Media.ps1 como administrador (Windows pide confirmacion): baja un respaldo, lo descifra y restaura cada app.
rem Para un simulacro que no toca el servidor: Restaurar-Media.ps1 -Prueba (ver la ayuda al principio del script)
powershell.exe -NoProfile -Command "Start-Process powershell.exe -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -NoExit -File \"%~dp0Restaurar-Media.ps1\"'"
