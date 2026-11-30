<#
  Instalar-Ingesta.ps1 - Instala el servicio de ingesta (Ingesta-Media.ps1): la carpeta input y la tarea
  programada "Media - Ingesta", que corre todo el tiempo como LocalService (nunca como SYSTEM).
  Hay que ejecutarlo como administrador: Instalar-Ingesta.bat lo pide solo. Se puede volver a ejecutar.

    <Raiz>\input             pegas lo que bajaste. Escriben tu usuario, Administradores, SYSTEM y
                             LocalService (Radarr, Sonarr y la ingesta). qBittorrent (media) no entra.
      _cuarentena            lo peligroso, renombrado a .bloqueado y sin permiso de ejecucion
      _revisar               lo que no se pudo identificar, con un "<nombre> - MOTIVO.txt"
      _importado             lo que sobro de cada entrada ya importada (.nfo, .txt, samples)

  -Quitar  borra solo la tarea programada (no toca carpetas ni archivos)
#>
param([switch]$Quitar)
$ErrorActionPreference = 'Stop'
$Tarea = 'Media - Ingesta'
. (Join-Path $PSScriptRoot 'Config-Media.ps1'); $cfg = Get-ConfigMedia
$script = Join-Path $PSScriptRoot 'Ingesta-Media.ps1'
$base = 'C:\ProgramData\MediaStack'

function Paso([string]$t) { Write-Host ''; Write-Host "== $t" -ForegroundColor Cyan }
function Sid([string]$cuenta) { (New-Object Security.Principal.NTAccount($cuenta)).Translate([Security.Principal.SecurityIdentifier]).Value }

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw 'Hay que ejecutarlo como administrador (usa Instalar-Ingesta.bat).'
}

if ($Quitar) {
  Unregister-ScheduledTask -TaskName $Tarea -Confirm:$false -ErrorAction SilentlyContinue
  Write-Host "Tarea '$Tarea' borrada. La carpeta input y su contenido quedaron como estaban." -ForegroundColor Green
  return
}
if (-not (Test-Path -LiteralPath $script)) { throw "No encontre $script" }

$entrada = [string]$cfg.Ingesta.Carpeta
if (-not [IO.Path]::IsPathRooted($entrada)) { $entrada = Join-Path $cfg.Raiz $entrada }
$entrada = $entrada.TrimEnd('\')
foreach ($dest in $cfg.RutaPeliculas, $cfg.RutaSeries) {
  if ([IO.Path]::GetPathRoot($dest) -ne [IO.Path]::GetPathRoot($entrada)) { throw "La carpeta de ingesta ($entrada) tiene que estar en el mismo disco que $dest (config.local.json, Ingesta.Carpeta)" }
}

$sidLocal = 'S-1-5-19'
$sesion = (Get-CimInstance Win32_ComputerSystem).UserName
$sidDueno = Sid $(if ($sesion) { $sesion } else { "$env:USERDOMAIN\$env:USERNAME" })
$nombreLocal = (New-Object Security.Principal.SecurityIdentifier($sidLocal)).Translate([Security.Principal.NTAccount]).Value
Write-Host "Tu usuario: $((New-Object Security.Principal.SecurityIdentifier($sidDueno)).Translate([Security.Principal.NTAccount]).Value)"

Paso "Carpeta $entrada"
foreach ($d in $entrada, (Join-Path $entrada '_cuarentena'), (Join-Path $entrada '_revisar'), (Join-Path $entrada '_importado')) {
  if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d | Out-Null; Write-Host "  creada: $d" }
}
New-Item -ItemType Directory -Force -Path (Join-Path $base 'logs') | Out-Null
$bk = Join-Path $base ('permisos-ingesta-{0:yyyyMMdd-HHmmss}.txt' -f (Get-Date))
& icacls.exe $entrada /save $bk /t /c /q | Out-Null
Write-Host "  permisos anteriores guardados en $bk"
# Permisos propios (sin heredar de la raiz): ni Usuarios ni el usuario de descargas pueden dejar cosas aca.
# Usuarios SI puede leer: Radarr/Sonarr MUEVEN el archivo a la biblioteca y en el mismo disco el archivo se lleva
# los permisos de input; sin lectura para Usuarios, Jellyfin (NetworkService) no lo puede abrir ("el cliente no
# admite los medios"). Paso con Betty la fea el 15/11/2026.
& icacls.exe $entrada /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' "*$($sidDueno):(OI)(CI)F" "*$($sidLocal):(OI)(CI)M" '*S-1-5-32-545:(OI)(CI)RX' /c /q
if ($LASTEXITCODE -ne 0) { throw "icacls en $entrada devolvio $LASTEXITCODE" }
# En cuarentena nadie puede ejecutar los archivos (ademas de que quedan renombrados a .bloqueado)
& icacls.exe (Join-Path $entrada '_cuarentena') /deny '*S-1-1-0:(OI)(IO)(X)' /c /q
if ($LASTEXITCODE -ne 0) { throw "icacls en _cuarentena devolvio $LASTEXITCODE" }
Write-Host '  permisos: tu usuario, Administradores y SYSTEM (control total), LocalService (modificar), Usuarios (leer)'

Paso 'Estado y log (C:\ProgramData\MediaStack)'
# Si ya existen (por ejemplo de una prueba a mano) LocalService tiene que poder reescribirlos
foreach ($f in @(Get-Item -LiteralPath (Join-Path $base 'ingesta-estado.json') -ErrorAction SilentlyContinue) + @(Get-ChildItem -LiteralPath (Join-Path $base 'logs') -Filter 'ingesta-*.log' -ErrorAction SilentlyContinue)) {
  & icacls.exe $f.FullName /grant "*$($sidLocal):M" /c /q | Out-Null
  Write-Host "  LocalService puede escribir $($f.Name)"
}

Paso 'Scripts que corre la ingesta'
# Corre como LocalService: ni qBittorrent (media) ni Usuarios deberian poder modificar lo que ejecuta
$escritura = [Security.AccessControl.FileSystemRights]'WriteData, AppendData, Delete, ChangePermissions, TakeOwnership'
$sidsAjenos = @('S-1-5-32-545', $sidLocal) + @((Get-LocalUser -Name $cfg.UsuarioDescargas -ErrorAction SilentlyContinue).SID.Value)
$mal = @()
foreach ($f in 'Ingesta-Media.ps1', 'Config-Media.ps1', 'config.local.json') {
  $p = Join-Path $PSScriptRoot $f
  if (-not (Test-Path -LiteralPath $p)) { continue }
  $w = @((Get-Acl -LiteralPath $p).Access | Where-Object { $_.AccessControlType -eq 'Allow' -and ($_.FileSystemRights -band $escritura) } |
      ForEach-Object { try { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } catch { '' } } | Where-Object { $_ -in $sidsAjenos })
  if ($w.Count) { $mal += $f }
}
if ($mal.Count) { Write-Host "  OJO: $($mal -join ', ') se pueden modificar desde otras cuentas. Ejecuta Proteger-Scripts.bat" -ForegroundColor Yellow }
else { Write-Host '  Ingesta-Media.ps1, Config-Media.ps1 y config.local.json: solo los modifican tu usuario y administradores (bien)' }

Paso "Tarea programada '$Tarea' (como $nombreLocal)"
$accion = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`""
$alIniciar = New-ScheduledTaskTrigger -AtStartup
$alIniciar.Delay = 'PT2M'                          # que Radarr y Sonarr ya esten arriba
# Red de seguridad: cada 15 minutos se intenta arrancar; si ya esta corriendo no se abre otra
$cada15 = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes 15)
$ajustes = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
  -ExecutionTimeLimit (New-TimeSpan -Seconds 0) -MultipleInstances IgnoreNew -RestartCount 10 -RestartInterval (New-TimeSpan -Minutes 1)
$quien = New-ScheduledTaskPrincipal -UserId $nombreLocal -LogonType ServiceAccount -RunLevel Limited
Register-ScheduledTask -TaskName $Tarea -Action $accion -Trigger @($alIniciar, $cada15) -Settings $ajustes -Principal $quien -Force `
  -Description "Ingesta: lo que se pega en $entrada pasa a la biblioteca via Radarr/Sonarr. Log en $base\logs\ingesta-*.log" | Out-Null
Write-Host '  creada'

Paso 'Arranque'
Stop-ScheduledTask -TaskName $Tarea -ErrorAction SilentlyContinue
Start-ScheduledTask -TaskName $Tarea
Start-Sleep -Seconds 8
$t = Get-ScheduledTask -TaskName $Tarea
Write-Host "  estado de la tarea: $($t.State)"
$estado = Get-Content -LiteralPath (Join-Path $base 'ingesta-estado.json') -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json
if ($estado -and $estado.servicio.pid) {
  Write-Host ("  ingesta corriendo como {0}, ultimo barrido {1}" -f $estado.servicio.cuenta, $estado.ultimoBarrido) -ForegroundColor Green
  if ($estado.error) { Write-Host "  aviso: $($estado.error)" -ForegroundColor Yellow }
}
else { Write-Host "  todavia no escribio su estado: mira $base\logs\ingesta-*.log en un minuto" -ForegroundColor Yellow }
Write-Host ''
Write-Host "Listo. Pega lo que bajes en $entrada (guia: docs\INGESTA.md del repo)." -ForegroundColor Green
