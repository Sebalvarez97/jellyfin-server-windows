@echo off
rem Acceso al panel desde afuera de casa (por zrok): clave del panel, cerrar sesiones, activar o apagar.
rem La clave la escribis vos en esta ventana; solo se guarda su hash.
%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0panel\Panel-Remoto.ps1"
pause
