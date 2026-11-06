<#
  Instalar-Panel.ps1 - Deja el panel siempre activo. Hay que ejecutarlo como administrador:
  <Raiz>\Instalar-Panel.bat lo pide solo (solo para crear la tarea; el panel NO corre como administrador).

    Tarea "Media - Panel"   al iniciar sesion tu usuario: panel\Panel-Media.ps1 -Servicio
                            con tu usuario y privilegios limitados, sin ventana (conhost --headless),
                            sin limite de tiempo y se reintenta si se cae
    Acceso directo          "Panel del servidor de medios" en el menu Inicio y en el Escritorio:
                            abre la ventana del panel (y lo levanta si no estaba corriendo)

  Por que tu usuario y no SYSTEM ni LocalService: el panel sirve una pagina web, asi que no puede tener
  mas permisos de los que necesita (nunca SYSTEM). LocalService no puede usar Docker (Seerr y FlareSolverr),
  ni leer secretos\ ni mostrar el icono de la bandeja o las notificaciones, y es la cuenta de Radarr y
  Sonarr: si una de esas apps quedara comprometida podria tocar el panel. Con tu usuario el panel hace
  lo mismo que cuando lo abrias a mano, y lo que necesita administrador sigue pidiendo UAC.

  Se puede volver a ejecutar: reemplaza la tarea y los accesos directos.
  -Desinstalar  borra la tarea y los accesos directos (no toca el panel ni sus datos)
#>
param(
  [string]$Usuario,
  [switch]$Desinstalar
)
$ErrorActionPreference = 'Stop'
$panel = $PSScriptRoot
$script = Join-Path $panel 'Panel-Media.ps1'
$nombreTarea = 'Media - Panel'
$nombreAcceso = 'Panel del servidor de medios.lnk'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw 'Hay que ejecutarlo como administrador (usa Instalar-Panel.bat).'
}
if (-not $Usuario) { $Usuario = [Security.Principal.WindowsIdentity]::GetCurrent().Name }
# Nunca una cuenta de servicio: el panel corre con la sesion de una persona
if ($Usuario -match '^(NT AUTHORITY|NT-AUTORIT|AUTORIDAD NT)\\' -or $Usuario -match '\\SYSTEM$|\\(LOCAL|NETWORK) ?SERVICE$') { throw "El panel no puede correr como $Usuario." }

# Escritorio de ese usuario (el instalador corre elevado, pero con la misma persona)
$escritorio = [Environment]::GetFolderPath('Desktop')
$inicio = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'
$accesos = @((Join-Path $inicio $nombreAcceso), (Join-Path $escritorio $nombreAcceso))

if ($Desinstalar) {
  if (Get-ScheduledTask -TaskName $nombreTarea -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $nombreTarea -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $nombreTarea -Confirm:$false
    Write-Host "Tarea borrada: $nombreTarea" -ForegroundColor Green
  }
  foreach ($a in $accesos) { if (Test-Path -LiteralPath $a) { Remove-Item -LiteralPath $a -Force; Write-Host "Acceso directo borrado: $a" } }
  Write-Host 'El panel sigue en su carpeta: se puede abrir a mano con Panel-Media.bat.'
  return
}

if (-not (Test-Path -LiteralPath $script)) { throw "No encontre $script" }

# Sin ventana: conhost --headless corre PowerShell sin consola visible (ni Windows Terminal)
$conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$argumentos = "--headless `"$ps`" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`""

# --- Tarea al iniciar sesion ---
$accion = New-ScheduledTaskAction -Execute $conhost -Argument "$argumentos -Servicio" -WorkingDirectory $panel
$disparador = New-ScheduledTaskTrigger -AtLogOn -User $Usuario
$disparador.Delay = 'PT20S'
$quien = New-ScheduledTaskPrincipal -UserId $Usuario -LogonType Interactive -RunLevel Limited
$ajustes = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
  -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 10 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
# Prioridad normal (las tareas arrancan en "por debajo de lo normal" y la pagina responderia mas lento)
$ajustes.Priority = 6
Register-ScheduledTask -TaskName $nombreTarea -Action $accion -Trigger $disparador -Settings $ajustes -Principal $quien `
  -Description 'Panel del servidor de medios: siempre activo en 127.0.0.1, revisa salud, amenazas y espacio en segundo plano y avisa con notificaciones. Ver panel\estado\panel.log' -Force | Out-Null
Write-Host "Tarea creada: $nombreTarea (al iniciar sesion $Usuario, sin administrador)" -ForegroundColor Green

# --- Icono y accesos directos ---
. (Join-Path $panel 'Panel-Icono.ps1')
$ico = Join-Path $panel 'panel.ico'
Save-IcoPanel $ico
$wsh = New-Object -ComObject WScript.Shell
foreach ($a in $accesos) {
  $lnk = $wsh.CreateShortcut($a)
  $lnk.TargetPath = $conhost
  $lnk.Arguments = $argumentos
  $lnk.WorkingDirectory = $panel
  $lnk.IconLocation = "$ico,0"
  $lnk.Description = 'Abre el panel del servidor de medios (solo en esta PC)'
  $lnk.Save()
  Write-Host "Acceso directo: $a"
}

# --- Arranca ya (sin esperar al proximo inicio de sesion) ---
Start-ScheduledTask -TaskName $nombreTarea
$cfgPuerto = 8099
$raiz = Split-Path -Parent $panel
if (Test-Path -LiteralPath (Join-Path $raiz 'Config-Media.ps1')) { . (Join-Path $raiz 'Config-Media.ps1'); $cfgPuerto = [int](Get-ConfigMedia (Join-Path $raiz 'config.local.json')).Panel.Puerto }
$ok = $false
for ($i = 0; $i -lt 30 -and -not $ok; $i++) {
  Start-Sleep -Seconds 1
  try { $ok = ((Invoke-WebRequest -Uri "http://127.0.0.1:$cfgPuerto/ping" -UseBasicParsing -TimeoutSec 2).Content -eq 'ok') } catch {}
}
Write-Host ''
if ($ok) { Write-Host "El panel esta corriendo en http://127.0.0.1:$cfgPuerto (icono en la bandeja, al lado del reloj)." -ForegroundColor Green }
else { Write-Host "La tarea arranco pero el panel no responde en el puerto $cfgPuerto todavia. Mira $(Join-Path $panel 'estado\panel.log')." -ForegroundColor Yellow }
