<#
  Respaldo-Media.ps1 - Copia el ESTADO del servidor a otra carpeta (idealmente otro disco):
  lo que no esta en el repositorio y no se puede volver a armar con el instalador.

    Radarr, Sonarr, Prowlarr   backup propio de cada app (peliculas y series que seguis, indexadores, historial)
    Bazarr                     backup propio (historial de subtitulos y configuracion)
    Jellyfin                   backup propio, solo la base: usuarios, lo visto y en que minuto quedo cada cosa
    Seerr                      base y settings.json (pedidos y usuarios); se detiene unos segundos para copiarla
    Esta instalacion           config.local.json y secretos\ (claves de API)

  La receta (como se configura todo) esta en el repositorio; con esto mas el repositorio se rearma el servidor igual.
  Deja una carpeta por fecha (<Destino>\aaaa-mm-dd) y borra las mas viejas que -Semanas.
  Lo corre "Media - Mantenimiento" (domingos, como SYSTEM) si config.local.json tiene Respaldo.Carpeta.
  A mano (como administrador):  powershell -ExecutionPolicy Bypass -File .\Respaldo-Media.ps1
#>
param(
  [string]$Destino,
  [int]$Semanas
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Config-Media.ps1'); $cfg = Get-ConfigMedia
$P = $cfg.Puertos
if (-not $Destino) { $Destino = [string]$cfg.Respaldo.Carpeta }
if (-not $Semanas) { $Semanas = [int]$cfg.Respaldo.Semanas }
if (-not $Destino) { throw 'Falta la carpeta de respaldo (config.local.json: Respaldo.Carpeta, o -Destino)' }
if ([IO.Path]::GetPathRoot($Destino) -eq [IO.Path]::GetPathRoot($cfg.Raiz)) {
  Write-Host "Aviso: $Destino esta en el mismo disco que el servidor; si ese disco se rompe se pierde todo junto" -ForegroundColor Yellow
}

$hoy = Join-Path $Destino ('{0:yyyy-MM-dd}' -f (Get-Date))
New-Item -ItemType Directory -Force -Path $hoy | Out-Null
# Hay claves adentro: solo SYSTEM, Administradores y quien lo corre (la primera vez)
if ((Get-Acl -LiteralPath $Destino).AreAccessRulesProtected -eq $false) {
  $yo = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  & icacls.exe $Destino /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' "*$($yo):(OI)(CI)F" /c /q | Out-Null
}
$resultados = New-Object System.Collections.Generic.List[object]
function Add-Hecho([string]$que, [bool]$ok, [string]$detalle) {
  $resultados.Add([pscustomobject]@{ Que = $que; Ok = $ok; Detalle = $detalle })
  Write-Host ('  {0,-22} {1}  {2}' -f $que, $(if ($ok) { 'OK   ' } else { 'FALLA' }), $detalle)
}
function Get-ArrKey([string]$app) { ([xml](Get-Content -LiteralPath "C:\ProgramData\$app\config.xml")).Config.ApiKey }

# --- Radarr, Sonarr, Prowlarr: se pide un backup nuevo y se copia el zip mas reciente ---
foreach ($a in @(@('Radarr', $P.Radarr, 'v3'), @('Sonarr', $P.Sonarr, 'v3'), @('Prowlarr', $P.Prowlarr, 'v1'))) {
  $nombre = $a[0]
  try {
    $h = @{ 'X-Api-Key' = (Get-ArrKey $nombre) }; $u = "http://127.0.0.1:$($a[1])/api/$($a[2])"
    $inicio = Get-Date
    $c = Invoke-RestMethod "$u/command" -Method Post -Headers $h -Body '{"name":"Backup"}' -ContentType 'application/json'
    for ($i = 0; $i -lt 60; $i++) {
      $s = Invoke-RestMethod "$u/command/$($c.id)" -Headers $h
      if ($s.status -in 'completed', 'failed', 'aborted') { break }
      Start-Sleep -Seconds 2
    }
    if ($s.status -ne 'completed') { throw "el backup termino en '$($s.status)'" }
    $zip = Get-ChildItem -LiteralPath "C:\ProgramData\$nombre\Backups" -Recurse -Filter '*.zip' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $zip -or $zip.LastWriteTime -lt $inicio.AddMinutes(-1)) { throw 'no aparecio el zip nuevo' }
    Copy-Item -LiteralPath $zip.FullName -Destination (Join-Path $hoy "$($nombre.ToLower())-$($zip.Name)") -Force
    Add-Hecho $nombre $true ('{0:N1} MB' -f ($zip.Length / 1MB))
  }
  catch { Add-Hecho $nombre $false $_.Exception.Message }
}

# --- Bazarr ---
try {
  $y = Get-Content -LiteralPath 'C:\ProgramData\Bazarr\config\config.yaml' -Raw
  $k = [regex]::Match($y, '(?m)^auth:\s*\r?\n(?:\s+.*\r?\n)*?\s+apikey:\s*(\S+)').Groups[1].Value.Trim("'")
  $inicio = Get-Date
  $null = Invoke-WebRequest "http://127.0.0.1:$($P.Bazarr)/api/system/backups" -Method Post -Headers @{ 'X-API-KEY' = $k } -UseBasicParsing
  $zip = $null
  for ($i = 0; $i -lt 30 -and -not $zip; $i++) {
    Start-Sleep -Seconds 2
    $zip = Get-ChildItem -LiteralPath 'C:\ProgramData\Bazarr\backup' -Filter '*.zip' | Where-Object { $_.LastWriteTime -ge $inicio.AddMinutes(-1) } |
      Sort-Object LastWriteTime -Descending | Select-Object -First 1
  }
  if (-not $zip) { throw 'no aparecio el zip nuevo' }
  Copy-Item -LiteralPath $zip.FullName -Destination (Join-Path $hoy "bazarr-$($zip.Name)") -Force
  Add-Hecho 'Bazarr' $true ('{0:N1} MB' -f ($zip.Length / 1MB))
}
catch { Add-Hecho 'Bazarr' $false $_.Exception.Message }

# --- Jellyfin: backup propio, solo la base (usuarios, lo visto, progreso); la metadata se vuelve a bajar sola ---
try {
  $k = (Get-Content -LiteralPath (Join-Path $cfg.Raiz 'secretos\jellyfin-api.txt') -Raw).Trim()
  $h = @{ Authorization = "MediaBrowser Token=`"$k`"" }
  $r = Invoke-RestMethod "http://127.0.0.1:$($P.Jellyfin)/Backup/Create" -Method Post -Headers $h -TimeoutSec 600 `
    -Body '{"Metadata":false,"Trickplay":false,"Subtitles":false,"Database":true}' -ContentType 'application/json'
  if (-not $r.Path -or -not (Test-Path -LiteralPath $r.Path)) { throw "Jellyfin no devolvio el archivo ($($r.Path))" }
  $f = Get-Item -LiteralPath $r.Path
  Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $hoy "jellyfin-$($f.Name)") -Force
  # El de Jellyfin queda en su carpeta: se guardan ahi solo los ultimos 2
  Get-ChildItem -LiteralPath $f.DirectoryName -Filter '*.zip' | Sort-Object LastWriteTime -Descending | Select-Object -Skip 2 | Remove-Item -Force
  Add-Hecho 'Jellyfin' $true ('{0:N1} MB' -f ($f.Length / 1MB))
}
catch { Add-Hecho 'Jellyfin' $false $_.Exception.Message }

# --- Seerr: la base es SQLite con WAL; para que la copia sea coherente se detiene el contenedor unos segundos ---
$docker = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
if (-not (Test-Path -LiteralPath $docker)) { $docker = (Get-Command docker -ErrorAction SilentlyContinue).Source }
$cont = $cfg.Seerr.Contenedor
try {
  if (-not $docker) { throw 'no encontre docker' }
  $estado = & $docker inspect -f '{{.State.Status}}' $cont 2>$null
  if (-not $estado) { throw "no existe el contenedor $cont" }
  $dSeerr = Join-Path $hoy 'seerr'
  New-Item -ItemType Directory -Force -Path $dSeerr | Out-Null
  if ($estado -eq 'running') { & $docker stop -t 30 $cont 2>&1 | Out-Null }
  try {
    & $docker cp "$($cont):/app/config/db" $dSeerr 2>&1 | Out-Null
    & $docker cp "$($cont):/app/config/settings.json" $dSeerr 2>&1 | Out-Null
  }
  finally { if ($estado -eq 'running') { & $docker start $cont 2>&1 | Out-Null } }
  if (-not (Test-Path -LiteralPath (Join-Path $dSeerr 'db\db.sqlite3'))) { throw 'no se copio db.sqlite3' }
  Add-Hecho 'Seerr' $true ('{0:N1} MB' -f ((Get-ChildItem -LiteralPath $dSeerr -Recurse -File | Measure-Object Length -Sum).Sum / 1MB))
}
catch { Add-Hecho 'Seerr' $false $_.Exception.Message }

# --- Esta instalacion: configuracion local y claves ---
try {
  $dLocal = Join-Path $hoy 'instalacion'
  New-Item -ItemType Directory -Force -Path $dLocal | Out-Null
  Copy-Item -LiteralPath (Join-Path $cfg.Raiz 'config.local.json') -Destination $dLocal -Force
  $sec = Join-Path $cfg.Raiz 'secretos'
  if (Test-Path -LiteralPath $sec) { Copy-Item -LiteralPath $sec -Destination $dLocal -Recurse -Force }
  Add-Hecho 'config y claves' $true 'config.local.json y secretos\'
}
catch { Add-Hecho 'config y claves' $false $_.Exception.Message }

# --- Que hay en el respaldo y limpieza de los viejos ---
[pscustomobject]@{ Fecha = (Get-Date).ToString('s'); Equipo = $env:COMPUTERNAME; Raiz = $cfg.Raiz; Resultados = $resultados } |
  ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $hoy 'LEEME-respaldo.json') -Encoding UTF8
Get-ChildItem -LiteralPath $Destino -Directory | Where-Object { $_.Name -match '^\d{4}-\d{2}-\d{2}$' } | Sort-Object Name -Descending |
  Select-Object -Skip ([Math]::Max(1, $Semanas)) | Remove-Item -Recurse -Force
$fallas = @($resultados | Where-Object { -not $_.Ok }).Count
Write-Host ("Respaldo en {0}: {1} partes, {2} con falla ({3:N1} MB)" -f $hoy, $resultados.Count, $fallas,
  ((Get-ChildItem -LiteralPath $hoy -Recurse -File | Measure-Object Length -Sum).Sum / 1MB))
if ($fallas) { exit 1 }
