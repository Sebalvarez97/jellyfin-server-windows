@echo off
rem Deja el panel siempre activo: tarea "Media - Panel" al iniciar sesion (con tu usuario, sin administrador)
rem y acceso directo en el menu Inicio y el Escritorio. Pide permiso de administrador solo para crear la tarea.
rem Para sacarlo: Instalar-Panel.bat desinstalar
set "EXTRA="
if /i "%~1"=="desinstalar" set "EXTRA=-Desinstalar"
%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -Command "Start-Process -FilePath '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe' -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -NoExit -File \"%~dp0panel\Instalar-Panel.ps1\" -Usuario \"%USERDOMAIN%\%USERNAME%\" %EXTRA%'"
