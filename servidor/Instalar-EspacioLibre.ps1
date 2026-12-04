<#
  Instalar-EspacioLibre.ps1 - Crea la tarea "Media - Espacio libre", que corre Espacio-Libre.ps1 todo el tiempo como
  LocalService (nunca como SYSTEM): cada minuto revisa el espacio libre y, si las descargas estan por llenar el
  disco, las detiene en qBittorrent hasta que haya lugar (ver el comentario de Espacio-Libre.ps1).
  Hay que ejecutarlo como administrador: Instalar-EspacioLibre.bat lo pide solo. Se puede volver a ejecutar.

  -Quitar  borra la tarea y nada mas (si habia descargas detenidas por el guardian, quedan detenidas)
#>
param([switch]$Quitar)
$ErrorActionPreference = 'Stop'
$Tarea = 'Media - Espacio libre'
$script = Join-Path $PSScriptRoot 'Espacio-Libre.ps1'
$base = 'C:\ProgramData\MediaStack'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw 'Hay que ejecutarlo como administrador (usa Instalar-EspacioLibre.bat).'
}
if ($Quitar) {
  Stop-ScheduledTask -TaskName $Tarea -ErrorAction SilentlyContinue
  Unregister-ScheduledTask -TaskName $Tarea -Confirm:$false -ErrorAction SilentlyContinue
  Write-Host "Tarea '$Tarea' borrada." -ForegroundColor Green
  return
}
if (-not (Test-Path -LiteralPath $script)) { throw "No encontre $script" }

$nombreLocal = (New-Object Security.Principal.SecurityIdentifier('S-1-5-19')).Translate([Security.Principal.NTAccount]).Value
# Si el log o el estado ya existen, LocalService tiene que poder seguir escribiendolos
foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $base 'logs') -Filter 'espacio-*.log' -ErrorAction SilentlyContinue) + @(Get-Item -LiteralPath (Join-Path $base 'espacio-estado.json') -ErrorAction SilentlyContinue)) {
  if ($f) { & icacls.exe $f.FullName /grant '*S-1-5-19:M' /c /q | Out-Null }
}
$accion = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`""
$alIniciar = New-ScheduledTaskTrigger -AtStartup
$alIniciar.Delay = 'PT1M'
# Red de seguridad: cada 15 minutos se intenta arrancar; si ya esta corriendo no se abre otra
$cada15 = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes 15)
$ajustes = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
  -ExecutionTimeLimit (New-TimeSpan -Seconds 0) -MultipleInstances IgnoreNew -RestartCount 10 -RestartInterval (New-TimeSpan -Minutes 1)
$quien = New-ScheduledTaskPrincipal -UserId $nombreLocal -LogonType ServiceAccount -RunLevel Limited
Register-ScheduledTask -TaskName $Tarea -Action $accion -Trigger @($alIniciar, $cada15) -Settings $ajustes -Principal $quien -Force `
  -Description 'Si quedan pocos GB libres en el disco de la biblioteca, detiene las descargas de qBittorrent y las reanuda cuando vuelve a haber lugar. Log en C:\ProgramData\MediaStack\logs\espacio-*.log' | Out-Null
Write-Host "Tarea '$Tarea' creada (como $nombreLocal)" -ForegroundColor Green

Stop-ScheduledTask -TaskName $Tarea -ErrorAction SilentlyContinue
Start-ScheduledTask -TaskName $Tarea
Start-Sleep -Seconds 8
Write-Host "  estado: $((Get-ScheduledTask -TaskName $Tarea).State)"
$log = Get-ChildItem (Join-Path $base 'logs') -Filter 'espacio-*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
if ($log) { Get-Content -LiteralPath $log.FullName -Tail 3 | ForEach-Object { Write-Host "  $_" } }
