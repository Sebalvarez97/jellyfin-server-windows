<#
  Respaldo-Media.ps1 - Respalda el ESTADO del servidor (lo que no esta en el repositorio) y lo sube a cada destino.

  Alcance (config.local.json -> Respaldo.Alcance):
    configuracion  Radarr, Sonarr, Prowlarr y Bazarr (backup propio de cada app); Jellyfin (usuarios, lo visto y en
                   que minuto quedo cada cosa); Seerr (pedidos y usuarios); config.local.json y secretos\;
                   lo-visto.json (lo visto por usuario con ids de TMDB/IMDb/TVDB: sirve para migrar a Docker). ~12 MB
    datos          lo anterior + metadata de Jellyfin (imagenes, NFO, trickplay, subtitulos extraidos). ~0,5 GB
    todo           lo anterior + peliculas y series, como espejo incremental (biblioteca/). Cientos de GB

  Destinos (Respaldo.Destinos; los configura Configurar-Respaldo.bat): carpeta (disco o \\red), gdrive, onedrive y
  github. Fuera de esta PC todo va cifrado con rclone crypt y la passphrase del usuario. Cada destino guarda una
  carpeta por fecha (aaaa-mm-dd) y borra las que pasen de Copias. Al terminar verifica lo subido (cryptcheck).

  Lo corre la tarea "Media - Respaldo" (SYSTEM, el dia y la hora de Respaldo.Dia y Respaldo.Hora) y el boton
  "Respaldar ahora" del panel. A mano, como administrador:
    powershell -ExecutionPolicy Bypass -File .\Respaldo-Media.ps1 [-Alcance datos] [-Solo drive] [-SinSubir]
  -Destino <carpeta> [-Semanas n]: como antes, solo a esa carpeta y sin cifrar.
  -SinSubir [-Trabajo <carpeta>]: solo lo arma (en esa carpeta) y no toca el estado del panel; sirve para probar.
  Resultado: C:\ProgramData\MediaStack\respaldo-estado.json (sin secretos). Log: C:\ProgramData\MediaStack\logs
#>
param(
  [string]$Destino,
  [int]$Semanas,
  [ValidateSet('', 'configuracion', 'datos', 'todo')][string]$Alcance = '',
  [string[]]$Solo,
  [switch]$SinSubir,
  [string]$Trabajo
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'Config-Media.ps1'); $cfg = Get-ConfigMedia
. (Join-Path $PSScriptRoot 'Respaldo-Lib.ps1')
$P = $cfg.Puertos
if (-not $Alcance) { $Alcance = ([string]$cfg.Respaldo.Alcance).ToLower() }
if ($Alcance -notin 'configuracion', 'datos', 'todo') { $Alcance = 'configuracion' }

if ($Destino) {
  $destinos = @([pscustomobject]@{ Nombre = 'carpeta'; Tipo = 'carpeta'; Ruta = $Destino; Copias = [Math]::Max(1, $(if ($Semanas) { $Semanas } else { [int]$cfg.Respaldo.Semanas }))
      Cifrar = $false; Local = ($Destino -match '^[A-Za-z]:\\') })
}
else { $destinos = @(Get-DestinosRespaldo $cfg) }
if ($Solo) { $destinos = @($destinos | Where-Object { $_.Nombre -in $Solo }) }
if (-not $destinos -and -not $SinSubir) { throw 'No hay destinos de respaldo: corre Configurar-Respaldo.bat (o -Destino <carpeta>)' }

$dirLogs = 'C:\ProgramData\MediaStack\logs'
$log = Join-Path $dirLogs ('respaldo-{0:yyyyMMdd-HHmm}.log' -f (Get-Date))
if (-not $SinSubir) {
  New-Item -ItemType Directory -Force -Path $dirLogs | Out-Null
  try { Start-Transcript -LiteralPath $log -Force | Out-Null } catch { }
}

$inicioTotal = Get-Date
$fecha = '{0:yyyy-MM-dd}' -f $inicioTotal
if ($Trabajo) { $trabajo = Join-Path $Trabajo $fecha }
else { Initialize-DirRespaldo; $trabajo = Join-Path $script:DirRespaldo "trabajo\$fecha" }
if (Test-Path -LiteralPath $trabajo) { Remove-Item -LiteralPath $trabajo -Recurse -Force }
New-Item -ItemType Directory -Force -Path $trabajo | Out-Null

$previo = $null
if (Test-Path -LiteralPath $script:EstadoRespaldo) { try { $previo = Get-Content -LiteralPath $script:EstadoRespaldo -Raw -Encoding UTF8 | ConvertFrom-Json } catch { } }
$ultimoAnterior = $(if ($previo) { $previo.ultimo } else { $null })
$ultimoOkAnterior = $(if ($previo) { $previo.ultimoOk } else { $null })
if (-not $SinSubir) { Save-EstadoRespaldo ([ordered]@{ enCurso = $true; desde = $inicioTotal.ToString('s'); alcance = $Alcance; ultimo = $ultimoAnterior; ultimoOk = $ultimoOkAnterior }) }

$partes = New-Object System.Collections.Generic.List[object]
function Add-Hecho([string]$que, [bool]$ok, [string]$detalle) {
  $partes.Add([pscustomobject]@{ Que = $que; Ok = $ok; Detalle = $detalle })
  Write-Host ('  {0,-22} {1}  {2}' -f $que, $(if ($ok) { 'OK   ' } else { 'FALLA' }), $detalle)
}
function Get-ArrKey([string]$app) { ([xml](Get-Content -LiteralPath "C:\ProgramData\$app\config.xml")).Config.ApiKey }
$versiones = [ordered]@{}

Write-Host "== Armando el respaldo ($Alcance) en $trabajo"

# --- Radarr, Sonarr, Prowlarr: se pide un backup nuevo y se copia el zip mas reciente ---
foreach ($a in @(@('Radarr', $P.Radarr, 'v3'), @('Sonarr', $P.Sonarr, 'v3'), @('Prowlarr', $P.Prowlarr, 'v1'))) {
  $nombre = $a[0]
  try {
    $h = @{ 'X-Api-Key' = (Get-ArrKey $nombre) }; $u = "http://127.0.0.1:$($a[1])/api/$($a[2])"
    try { $versiones[$nombre] = (Invoke-RestMethod "$u/system/status" -Headers $h -TimeoutSec 20).version } catch { }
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
    Copy-Item -LiteralPath $zip.FullName -Destination (Join-Path $trabajo "$($nombre.ToLower())-$($zip.Name)") -Force
    Add-Hecho $nombre $true ('{0:N1} MB' -f ($zip.Length / 1MB))
  }
  catch { Add-Hecho $nombre $false $_.Exception.Message }
}

# --- Bazarr (si esta instalado) ---
if (Get-Service -Name Bazarr -ErrorAction SilentlyContinue) {
  try {
    $y = Get-Content -LiteralPath 'C:\ProgramData\Bazarr\config\config.yaml' -Raw
    $k = [regex]::Match($y, '(?m)^auth:\s*\r?\n(?:\s+.*\r?\n)*?\s+apikey:\s*(\S+)').Groups[1].Value.Trim("'")
    try { $versiones['Bazarr'] = (Invoke-RestMethod "http://127.0.0.1:$($P.Bazarr)/api/system/status" -Headers @{ 'X-API-KEY' = $k } -TimeoutSec 20).data.bazarr_version } catch { }
    $inicio = Get-Date
    $null = Invoke-WebRequest "http://127.0.0.1:$($P.Bazarr)/api/system/backups" -Method Post -Headers @{ 'X-API-KEY' = $k } -UseBasicParsing
    $zip = $null
    for ($i = 0; $i -lt 30 -and -not $zip; $i++) {
      Start-Sleep -Seconds 2
      $zip = Get-ChildItem -LiteralPath 'C:\ProgramData\Bazarr\backup' -Filter '*.zip' | Where-Object { $_.LastWriteTime -ge $inicio.AddMinutes(-1) } |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    }
    if (-not $zip) { throw 'no aparecio el zip nuevo' }
    Copy-Item -LiteralPath $zip.FullName -Destination (Join-Path $trabajo "bazarr-$($zip.Name)") -Force
    Add-Hecho 'Bazarr' $true ('{0:N1} MB' -f ($zip.Length / 1MB))
  }
  catch { Add-Hecho 'Bazarr' $false $_.Exception.Message }
}
else { Add-Hecho 'Bazarr' $true 'no esta instalado' }

# --- Jellyfin: backup propio. Siempre la base (usuarios, lo visto, progreso); con "datos", otro con la metadata ---
$jfKey = $null
try { $jfKey = (Get-Content -LiteralPath (Join-Path $cfg.Raiz 'secretos\jellyfin-api.txt') -Raw).Trim() } catch { }
$jfUrl = "http://127.0.0.1:$($P.Jellyfin)"
$jfH = @{ Authorization = "MediaBrowser Token=`"$jfKey`"" }
function New-BackupJellyfin([bool]$completo, [string]$carpeta, [string]$etiqueta) {
  $cuerpo = $(if ($completo) { '{"Metadata":true,"Trickplay":true,"Subtitles":true,"Database":true}' } else { '{"Metadata":false,"Trickplay":false,"Subtitles":false,"Database":true}' })
  $r = Invoke-RestMethod "$jfUrl/Backup/Create" -Method Post -Headers $jfH -TimeoutSec 3600 -Body $cuerpo -ContentType 'application/json'
  if (-not $r.Path -or -not (Test-Path -LiteralPath $r.Path)) { throw "Jellyfin no devolvio el archivo ($($r.Path))" }
  $f = Get-Item -LiteralPath $r.Path
  New-Item -ItemType Directory -Force -Path $carpeta | Out-Null
  Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $carpeta "jellyfin-$etiqueta$($f.Name)") -Force
  # En la carpeta de Jellyfin quedan solo los ultimos 2
  Get-ChildItem -LiteralPath $f.DirectoryName -Filter '*.zip' | Sort-Object LastWriteTime -Descending | Select-Object -Skip 2 | Remove-Item -Force -ErrorAction SilentlyContinue
  $f.Length
}
try {
  if (-not $jfKey) { throw 'falta secretos\jellyfin-api.txt' }
  try { $versiones['Jellyfin'] = (Invoke-RestMethod "$jfUrl/System/Info/Public" -TimeoutSec 20).Version } catch { }
  $n = New-BackupJellyfin $false $trabajo ''
  Add-Hecho 'Jellyfin' $true ('{0:N1} MB' -f ($n / 1MB))
}
catch { Add-Hecho 'Jellyfin' $false $_.Exception.Message }
if ($Alcance -in 'datos', 'todo') {
  try {
    if (-not $jfKey) { throw 'falta secretos\jellyfin-api.txt' }
    $n = New-BackupJellyfin $true (Join-Path $trabajo 'datos') 'completo-'
    Add-Hecho 'Jellyfin metadata' $true ('{0:N0} MB' -f ($n / 1MB))
  }
  catch { Add-Hecho 'Jellyfin metadata' $false $_.Exception.Message }
}

# --- Lo visto por usuario, con ids de TMDB/IMDb/TVDB: se aplica en otra instalacion aunque cambien las rutas ---
function Get-JfItems([string]$userId, [string]$tipos) {
  $u = "$jfUrl/Items?userId=$userId&Recursive=true&IncludeItemTypes=$tipos&Fields=ProviderIds&EnableImages=false&EnableTotalRecordCount=false"
  @((Invoke-RestMethod $u -Headers $jfH -TimeoutSec 600).Items)
}
try {
  if (-not $jfKey) { throw 'falta secretos\jellyfin-api.txt' }
  $usuarios = @(Invoke-RestMethod "$jfUrl/Users" -Headers $jfH -TimeoutSec 60 | ForEach-Object { $_ })
  $salida = New-Object System.Collections.Generic.List[object]
  $total = 0
  foreach ($us in $usuarios) {
    $series = @{}
    foreach ($s in (Get-JfItems $us.Id 'Series')) { $series[$s.Id] = $s }
    $items = New-Object System.Collections.Generic.List[object]
    foreach ($it in (Get-JfItems $us.Id 'Movie,Episode')) {
      $ud = $it.UserData
      if (-not $ud -or -not ($ud.Played -or $ud.PlaybackPositionTicks -gt 0 -or $ud.IsFavorite)) { continue }
      $o = [ordered]@{ Tipo = $it.Type; Nombre = $it.Name; Anio = $it.ProductionYear; Ids = $it.ProviderIds
        Visto = [bool]$ud.Played; Veces = [int]$ud.PlayCount; Posicion = [long]$ud.PlaybackPositionTicks; Favorito = [bool]$ud.IsFavorite; Ultima = $ud.LastPlayedDate }
      if ($it.Type -eq 'Episode') {
        $o.Serie = $it.SeriesName; $o.Temporada = $it.ParentIndexNumber; $o.Episodio = $it.IndexNumber
        $o.SerieIds = $(if ($series.ContainsKey($it.SeriesId)) { $series[$it.SeriesId].ProviderIds } else { $null })
      }
      $items.Add([pscustomobject]$o)
    }
    $favSeries = @($series.Values | Where-Object { $_.UserData.IsFavorite } | ForEach-Object { [ordered]@{ Nombre = $_.Name; Ids = $_.ProviderIds } })
    $salida.Add([ordered]@{ Nombre = $us.Name; EsAdmin = [bool]$us.Policy.IsAdministrator; Items = $items.ToArray(); SeriesFavoritas = $favSeries })
    $total += $items.Count
  }
  [ordered]@{ Version = 1; Generado = (Get-Date).ToString('s'); Usuarios = $salida.ToArray() } | ConvertTo-Json -Depth 8 -Compress |
    Set-Content -LiteralPath (Join-Path $trabajo 'lo-visto.json') -Encoding UTF8
  Add-Hecho 'Lo visto (portable)' $true ("{0} usuarios, {1} items" -f $usuarios.Count, $total)
}
catch { Add-Hecho 'Lo visto (portable)' $false $_.Exception.Message }

# --- Seerr: la base es SQLite con WAL; para que la copia sea coherente se detiene el contenedor unos segundos ---
$docker = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
if (-not (Test-Path -LiteralPath $docker)) { $docker = (Get-Command docker -ErrorAction SilentlyContinue).Source }
$cont = $cfg.Seerr.Contenedor
$estadoSeerr = $null
if ($docker) { $ErrorActionPreference = 'Continue'; $estadoSeerr = & $docker inspect -f '{{.State.Status}}' $cont 2>$null; $ErrorActionPreference = 'Stop' }
if (-not $estadoSeerr) { Add-Hecho 'Seerr' $true 'no esta instalado' }
else {
  try {
    $ErrorActionPreference = 'Continue'
    $versiones['Seerr'] = (& $docker inspect -f '{{.Config.Image}}' $cont 2>$null)
    $dSeerr = Join-Path $trabajo 'seerr'
    New-Item -ItemType Directory -Force -Path $dSeerr | Out-Null
    if ($estadoSeerr -eq 'running') { & $docker stop -t 30 $cont 2>&1 | Out-Null }
    try {
      & $docker cp "$($cont):/app/config/db" $dSeerr 2>&1 | Out-Null
      & $docker cp "$($cont):/app/config/settings.json" $dSeerr 2>&1 | Out-Null
    }
    finally { if ($estadoSeerr -eq 'running') { & $docker start $cont 2>&1 | Out-Null } }
    $ErrorActionPreference = 'Stop'
    if (-not (Test-Path -LiteralPath (Join-Path $dSeerr 'db\db.sqlite3'))) { throw 'no se copio db.sqlite3' }
    Add-Hecho 'Seerr' $true ('{0:N1} MB' -f ((Get-ChildItem -LiteralPath $dSeerr -Recurse -File | Measure-Object Length -Sum).Sum / 1MB))
  }
  catch { Add-Hecho 'Seerr' $false $_.Exception.Message }
  $ErrorActionPreference = 'Stop'
}

# --- Esta instalacion: configuracion local y claves ---
try {
  $dLocal = Join-Path $trabajo 'instalacion'
  New-Item -ItemType Directory -Force -Path $dLocal | Out-Null
  Copy-Item -LiteralPath (Join-Path $cfg.Raiz 'config.local.json') -Destination $dLocal -Force
  $sec = Join-Path $cfg.Raiz 'secretos'
  if (Test-Path -LiteralPath $sec) { Copy-Item -LiteralPath $sec -Destination $dLocal -Recurse -Force }
  Add-Hecho 'config y claves' $true 'config.local.json y secretos\'
}
catch { Add-Hecho 'config y claves' $false $_.Exception.Message }

$tamano = (Get-ChildItem -LiteralPath $trabajo -Recurse -File | Measure-Object Length -Sum).Sum
[ordered]@{
  Version = 1; Fecha = $inicioTotal.ToString('s'); Equipo = $env:COMPUTERNAME; Plataforma = 'windows'; Alcance = $Alcance
  Raiz = $cfg.Raiz; Rutas = [ordered]@{ Peliculas = $cfg.RutaPeliculas; Series = $cfg.RutaSeries; Descargas = $cfg.RutaDescargas }
  Puertos = $P; Versiones = $versiones; Partes = $partes.ToArray()
} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $trabajo 'manifiesto.json') -Encoding UTF8

# ===================== Subida a cada destino =====================
$resDestinos = New-Object System.Collections.Generic.List[object]
function Add-Destino($d, [bool]$ok, [string]$detalle) {
  $resDestinos.Add([pscustomobject]@{ Nombre = $d.Nombre; Tipo = $d.Tipo; Cifrado = $d.Cifrar; Ok = $ok; Detalle = $detalle })
  Write-Host ('  {0,-12} {1,-9} {2}  {3}' -f $d.Nombre, $d.Tipo, $(if ($ok) { 'OK   ' } else { 'FALLA' }), $detalle)
}
$rclone = Get-Rclone
$leeme = Join-Path $script:DirRespaldo 'trabajo\LEEME.txt'
$opcRclone = @('--retries', '5', '--low-level-retries', '20', '--drive-use-trash=false', '--stats=0')

# Carpeta sin cifrar y sin rclone (instalaciones viejas): como antes, con Copy-Item
function Send-CarpetaSimple($d) {
  New-Item -ItemType Directory -Force -Path $d.Ruta | Out-Null
  if (-not (Get-Acl -LiteralPath $d.Ruta).AreAccessRulesProtected) { Set-AclPrivada $d.Ruta -ConUsuarioActual }
  $dst = Join-Path $d.Ruta $fecha
  if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force }
  Copy-Item -LiteralPath $trabajo -Destination $dst -Recurse -Force
  Get-ChildItem -LiteralPath $d.Ruta -Directory | Where-Object { $_.Name -match '^\d{4}-\d{2}-\d{2}$' } | Sort-Object Name -Descending |
    Select-Object -Skip $d.Copias | Remove-Item -Recurse -Force
}

function Send-Github($d) {
  $git = "$env:ProgramFiles\Git\cmd\git.exe"
  if (-not (Test-Path -LiteralPath $git)) { throw 'no esta git (C:\Program Files\Git)' }
  $dir = Get-DirGithub $d; $repo = Join-Path $dir 'repo'
  if (-not (Test-Path -LiteralPath (Join-Path $repo '.git'))) { throw "falta la copia del repositorio ($repo): corre Configurar-Respaldo.bat" }
  # GitHub no acepta archivos de mas de 100 MB: a GitHub va solo la configuracion (sin datos\)
  $grandes = @(Get-ChildItem -LiteralPath $trabajo -Recurse -File | Where-Object { $_.FullName -notlike "$trabajo\datos\*" -and $_.Length -gt 95MB })
  if ($grandes) { throw "archivos de mas de 95 MB: $($grandes.Name -join ', ')" }
  $null = Invoke-RcloneOk -Argumentos (@('sync', $trabajo, "$($d.Nombre):$fecha", '--exclude', 'datos/**') + $opcRclone)
  $null = Invoke-RcloneOk -Argumentos @('cryptcheck', $trabajo, "$($d.Nombre):$fecha", '--exclude', 'datos/**', '--one-way')
  foreach ($f in (Get-FechasRespaldo "$($d.Nombre):" | Select-Object -Skip $d.Copias)) { $null = Invoke-RcloneOk -Argumentos @('purge', "$($d.Nombre):$f") }
  Copy-Item -LiteralPath $leeme -Destination (Join-Path $repo 'LEEME.txt') -Force
  # Un solo commit sin historia, forzado: el repositorio no crece con cada semana
  $key = Join-Path $dir 'deploy-key'
  $kh = Join-Path $dir 'known_hosts'
  $env:GIT_SSH_COMMAND = ('ssh -i "{0}" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="{1}"' -f ($key -replace '\\', '/'), ($kh -replace '\\', '/'))
  $g = @('-c', 'safe.directory=*', '-c', 'user.name=MediaStack', '-c', 'user.email=respaldo@localhost', '-C', $repo)
  $ErrorActionPreference = 'Continue'
  try {
    & $git @g checkout -q --orphan respaldo-nuevo 2>&1 | Out-Null
    & $git @g add -A 2>&1 | Out-Null
    & $git @g commit -q -m "Respaldo $fecha" 2>&1 | Out-Null
    & $git @g branch -M respaldo-nuevo main 2>&1 | Out-Null
    $o = & $git @g push -q -f origin main 2>&1
    if ($LASTEXITCODE) { throw "git push fallo: $($o -join ' ')" }
    & $git @g reflog expire --expire=now --all 2>&1 | Out-Null
    & $git @g gc -q --prune=now 2>&1 | Out-Null
  }
  finally { Remove-Item Env:\GIT_SSH_COMMAND -ErrorAction SilentlyContinue }
}

# Peliculas y series: espejo incremental en biblioteca/ (no una copia por fecha)
function Send-Biblioteca($d) {
  $datos = Get-RemotoDatos $d
  $origenes = @(@($cfg.RutaPeliculas, 'biblioteca/peliculas'), @($cfg.RutaSeries, 'biblioteca/series'))
  $falta = 0
  foreach ($o in $origenes) { if (Test-Path -LiteralPath $o[0]) { $falta += (Get-ChildItem -LiteralPath $o[0] -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } }
  $ya = 0
  try { $ya = [long]((Invoke-RcloneOk -Argumentos @('size', '--json', (Join-Remoto $datos 'biblioteca'))) | ConvertFrom-Json).bytes } catch { }
  $libre = $null
  if ($d.Local) { $libre = (Get-PSDrive -Name $d.Ruta.Substring(0, 1)).Free }
  else { try { $libre = [long]((Invoke-RcloneOk -Argumentos @('about', '--json', (Get-RemotoBase $d))) | ConvertFrom-Json).free } catch { } }
  if ($null -ne $libre -and ($falta - $ya) -gt ($libre - 1GB)) {
    throw ('no entra: la biblioteca pesa {0:N0} GB, ya hay {1:N0} GB y quedan {2:N0} GB libres' -f ($falta / 1GB), ($ya / 1GB), ($libre / 1GB))
  }
  foreach ($o in $origenes) {
    if (-not (Test-Path -LiteralPath $o[0])) { continue }
    $null = Invoke-RcloneOk -Argumentos (@('sync', $o[0], (Join-Remoto $datos $o[1]), '--transfers', '2') + $opcRclone)
  }
  '{0:N0} GB' -f ($falta / 1GB)
}

if (-not $SinSubir) {
  Write-Host "== Subiendo a $($destinos.Count) destino(s)"
  foreach ($d in $destinos) {
    try {
      if (-not $rclone) {
        if ($d.Tipo -eq 'carpeta' -and -not $d.Cifrar) { Send-CarpetaSimple $d; Add-Destino $d $true "$fecha (sin rclone)"; continue }
        throw 'no esta rclone (Configurar-Respaldo.bat lo instala)'
      }
      Set-Content -LiteralPath $leeme -Value (Get-TextoLeeme $d) -Encoding UTF8
      if ($d.Tipo -eq 'github') { Send-Github $d; Add-Destino $d $true "$fecha cifrado y verificado (sin datos\)"; continue }
      if ($d.Tipo -eq 'carpeta') {
        New-Item -ItemType Directory -Force -Path $d.Ruta | Out-Null
        if ($d.Local -and -not (Get-Acl -LiteralPath $d.Ruta).AreAccessRulesProtected) { Set-AclPrivada $d.Ruta -ConUsuarioActual }
      }
      $datos = Get-RemotoDatos $d
      $dst = Join-Remoto $datos $fecha
      # sync: si ya habia un respaldo de hoy (se corrio dos veces), queda solo el nuevo
      $null = Invoke-RcloneOk -Argumentos (@('sync', $trabajo, $dst) + $opcRclone)
      if ($d.Cifrar) { $null = Invoke-RcloneOk -Argumentos @('cryptcheck', $trabajo, $dst, '--one-way') }
      else { $null = Invoke-RcloneOk -Argumentos @('check', $trabajo, $dst, '--one-way') }
      $null = Invoke-RcloneOk -Argumentos (@('copyto', $leeme, (Join-Remoto (Get-RemotoBase $d) 'LEEME.txt')) + $opcRclone)
      $borradas = @(Get-FechasRespaldo $datos | Select-Object -Skip $d.Copias)
      foreach ($f in $borradas) { $null = Invoke-RcloneOk -Argumentos (@('purge', (Join-Remoto $datos $f)) + $opcRclone) }
      $det = "$fecha $(if ($d.Cifrar) { 'cifrado y verificado' } else { 'verificado' })"
      if ($borradas) { $det += ", borradas $($borradas.Count) viejas" }
      if ($Alcance -eq 'todo') { $det += ", biblioteca $(Send-Biblioteca $d)" }
      Add-Destino $d $true $det
    }
    catch { Add-Destino $d $false $_.Exception.Message }
  }
}

# --- Resultado ---
$fallasPartes = @($partes | Where-Object { -not $_.Ok }).Count
$fallasDest = @($resDestinos | Where-Object { -not $_.Ok }).Count
$ok = ($fallasPartes -eq 0 -and $fallasDest -eq 0)
$ultimo = [ordered]@{
  inicio = $inicioTotal.ToString('s'); fin = (Get-Date).ToString('s'); fecha = $fecha; ok = $ok; alcance = $Alcance
  tamanoMB = [Math]::Round($tamano / 1MB, 1); partes = $partes.ToArray(); destinos = $resDestinos.ToArray(); log = $log
}
if (-not $SinSubir) { Save-EstadoRespaldo ([ordered]@{ enCurso = $false; ultimo = $ultimo; ultimoOk = $(if ($ok) { $ultimo } else { $ultimoOkAnterior }) }) }
if (-not $SinSubir) { Remove-Item -LiteralPath $trabajo -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host ("Respaldo {0}: {1} partes ({2} con falla), {3} destinos ({4} con falla), {5:N1} MB" -f $fecha, $partes.Count, $fallasPartes,
  $resDestinos.Count, $fallasDest, ($tamano / 1MB))
if ($SinSubir) { Write-Host "Quedo armado en $trabajo" }
try { Stop-Transcript | Out-Null } catch { }
if (-not $ok) { exit 1 }
