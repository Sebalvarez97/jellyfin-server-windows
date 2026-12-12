<#
  Nombres-Episodios.ps1 - Pone en Jellyfin el titulo de Sonarr a los capitulos que Jellyfin no encontro.

  Cuando TMDB (la fuente de Jellyfin) numera las temporadas distinto que TVDB (la de Sonarr), Jellyfin
  no encuentra esos capitulos y los muestra como "Episode #2.1" o con el nombre del archivo. Pasa sobre
  todo con anime. Este script busca los capitulos sin id de TMDB ni TVDB, toma el titulo que tiene Sonarr
  para esa temporada y capitulo, y se lo pone en Jellyfin con el nombre bloqueado, asi Jellyfin no lo pisa
  al actualizar. No toca lo visto ni el progreso.

  Lo corre la tarea "Media - Nombres de capitulos" (SYSTEM, todos los dias 06:00), que crea
  Instalar-Mantenimiento.bat.

    -SoloMostrar   Muestra que cambiaria, sin cambiar nada.
#>
param([switch]$SoloMostrar)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Config-Media.ps1')
$cfg = Get-ConfigMedia
$P = $cfg.Puertos

$dirLogs = 'C:\ProgramData\MediaStack\logs'
$log = Join-Path $dirLogs ('nombres-episodios-{0:yyyy-MM}.log' -f (Get-Date))
function Log([string]$t) {
  $linea = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $t
  Write-Host $linea
  if (-not $SoloMostrar) { try { Add-Content -LiteralPath $log -Value $linea -Encoding UTF8 } catch { } }
}

$jfKey = (Get-Content -LiteralPath (Join-Path $cfg.Raiz 'secretos\jellyfin-api.txt') -Raw).Trim()
$jf = "http://127.0.0.1:$($P.Jellyfin)"
$hj = @{ Authorization = "MediaBrowser Token=`"$jfKey`"" }
$sonKey = ([xml](Get-Content -LiteralPath 'C:\ProgramData\Sonarr\config.xml' -Raw)).Config.ApiKey
$so = "http://127.0.0.1:$($P.Sonarr)/api/v3"
$hs = @{ 'X-Api-Key' = $sonKey }

$admin = (Invoke-RestMethod "$jf/Users" -Headers $hj) | Where-Object { $_.Policy.IsAdministrator } | Select-Object -First 1
if (-not $admin) { throw 'No hay un usuario administrador en Jellyfin' }
$uid = $admin.Id

# Capitulos que Jellyfin no pudo identificar
$eps = (Invoke-RestMethod "$jf/Users/$uid/Items?Recursive=true&IncludeItemTypes=Episode&Fields=ProviderIds,Path" -Headers $hj).Items |
  Where-Object { -not $_.ProviderIds.Tmdb -and -not $_.ProviderIds.Tvdb -and $_.Path -and $null -ne $_.IndexNumber -and $null -ne $_.ParentIndexNumber }
if (-not $eps) { Log 'Sin capitulos sin identificar.'; exit 0 }

# Series de Sonarr por carpeta
$series = Invoke-RestMethod "$so/series" -Headers $hs
function Find-SerieSonarr([string]$ruta) {
  foreach ($s in $series) {
    $base = $s.path.TrimEnd('\') + '\'
    if ($ruta.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) { return $s }
  }
  $null
}

# Campos que acepta POST /Items/{id} sin romper la deserializacion (el DTO completo da error 500)
$campos = 'Id', 'Name', 'OriginalTitle', 'Overview', 'PremiereDate', 'ProductionYear', 'IndexNumber', 'ParentIndexNumber',
  'IndexNumberEnd', 'CommunityRating', 'OfficialRating', 'DateCreated', 'ProviderIds', 'Genres', 'Tags', 'Studios',
  'Taglines', 'People', 'PreferredMetadataLanguage', 'PreferredMetadataCountryCode', 'LockData'

$cache = @{}
$cambios = 0; $errores = 0
foreach ($e in $eps) {
  $s = Find-SerieSonarr $e.Path
  if (-not $s) { continue }
  if (-not $cache.ContainsKey($s.id)) {
    $m = @{}
    foreach ($x in (Invoke-RestMethod "$so/episode?seriesId=$($s.id)" -Headers $hs)) { $m["$($x.seasonNumber)-$($x.episodeNumber)"] = $x }
    $cache[$s.id] = $m
  }
  $x = $cache[$s.id]["$($e.ParentIndexNumber)-$($e.IndexNumber)"]
  if (-not $x -or -not $x.title -or $x.title -match '^(TBA|TBD)$') { continue }

  $full = Invoke-RestMethod "$jf/Users/$uid/Items/$($e.Id)" -Headers $hj
  if (@($full.LockedFields) -contains 'Name' -or $full.LockData) { continue }
  if ($full.Name -eq $x.title) { continue }

  $que = '{0} T{1}E{2}: "{3}" -> "{4}"' -f $s.title, $e.ParentIndexNumber, $e.IndexNumber, $full.Name, $x.title
  if ($SoloMostrar) { Write-Host "  (cambiaria) $que"; $cambios++; continue }

  $o = [ordered]@{}
  foreach ($c in $campos) { if ($full.PSObject.Properties[$c]) { $o[$c] = $full.$c } }
  $o.Name = $x.title
  if (-not $o.Overview -and $x.overview) { $o.Overview = $x.overview }
  if (-not $o.PremiereDate -and $x.airDateUtc) { $o.PremiereDate = $x.airDateUtc }
  foreach ($c in 'Genres', 'Tags', 'Taglines', 'Studios') { if ($null -eq $o[$c]) { $o[$c] = @() } }
  if ($null -eq $o.ProviderIds) { $o.ProviderIds = @{} }
  $o.LockedFields = @(@($full.LockedFields) + 'Name' | Where-Object { $_ } | Select-Object -Unique)
  try {
    $cuerpo = [Text.Encoding]::UTF8.GetBytes((New-Object PSObject -Property $o | ConvertTo-Json -Depth 10))
    $null = Invoke-WebRequest "$jf/Items/$($e.Id)" -Method Post -Headers $hj -ContentType 'application/json; charset=utf-8' -Body $cuerpo -UseBasicParsing
    Log $que; $cambios++
  }
  catch { Log "ERROR $que : $($_.Exception.Message)"; $errores++ }
}

if ($cambios -or $errores) { Log ("Listo: {0} {1}, {2} errores." -f $cambios, $(if ($SoloMostrar) { 'para cambiar' } else { 'cambiados' }), $errores) }
else { Write-Host 'Nada para cambiar.' }
if ($errores) { exit 1 }
