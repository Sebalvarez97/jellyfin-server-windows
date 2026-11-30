<#
  Instalar-RedVisible.ps1 - Crea la tarea "Media - Red visible", que corre Red-Visible.ps1 todo el tiempo como
  LocalService (nunca como SYSTEM): cada 2 minutos le hace ping a la red de la casa para que el celular, la tele
  y los demas aparatos no "pierdan" a la PC (ver el comentario de Red-Visible.ps1).
  Hay que ejecutarlo como administrador: Instalar-RedVisible.bat lo pide solo. Se puede volver a ejecutar.

  -Quitar  borra la tarea y nada mas
#>
param([switch]$Quitar)
$ErrorActionPreference = 'Stop'
$Tarea = 'Media - Red visible'
$script = Join-Path $PSScriptRoot 'Red-Visible.ps1'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw 'Hay que ejecutarlo como administrador (usa Instalar-RedVisible.bat).'
}
if ($Quitar) {
  Stop-ScheduledTask -TaskName $Tarea -ErrorAction SilentlyContinue
  Unregister-ScheduledTask -TaskName $Tarea -Confirm:$false -ErrorAction SilentlyContinue
  Write-Host "Tarea '$Tarea' borrada." -ForegroundColor Green
  return
}
if (-not (Test-Path -LiteralPath $script)) { throw "No encontre $script" }

$nombreLocal = (New-Object Security.Principal.SecurityIdentifier('S-1-5-19')).Translate([Security.Principal.NTAccount]).Value
# Si el log ya existe (por ejemplo de un -UnaVez a mano) LocalService tiene que poder seguir escribiendolo
foreach ($f in @(Get-ChildItem -LiteralPath 'C:\ProgramData\MediaStack\logs' -Filter 'red-visible-*.log' -ErrorAction SilentlyContinue)) {
  & icacls.exe $f.FullName /grant '*S-1-5-19:M' /c /q | Out-Null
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
  -Description 'Cada 2 minutos hace ping a la red de la casa para que los demas aparatos sigan encontrando a la PC. Log en C:\ProgramData\MediaStack\logs\red-visible-*.log' | Out-Null
Write-Host "Tarea '$Tarea' creada (como $nombreLocal)" -ForegroundColor Green

Stop-ScheduledTask -TaskName $Tarea -ErrorAction SilentlyContinue
Start-ScheduledTask -TaskName $Tarea
Start-Sleep -Seconds 6
Write-Host "  estado: $((Get-ScheduledTask -TaskName $Tarea).State)"
$log = Get-ChildItem 'C:\ProgramData\MediaStack\logs' -Filter 'red-visible-*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
if ($log) { Get-Content -LiteralPath $log.FullName -Tail 3 | ForEach-Object { Write-Host "  $_" } }
