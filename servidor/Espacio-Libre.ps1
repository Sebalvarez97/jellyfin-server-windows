<#
  Espacio-Libre.ps1 - Guardian de espacio: que las descargas nunca llenen el disco del servidor.

  El espacio se gasta mientras qBittorrent descarga (importar a la biblioteca es un hardlink y no ocupa nada),
  asi que la unica forma de frenar a tiempo es pausar las descargas. Cada -Segundos:
    - Si el espacio libre del disco de la biblioteca baja de Espacio.PausarGB (50), detiene en qBittorrent las
      descargas sin terminar y anota cuales detuvo. Lo que ya termino sigue compartiendo (no ocupa mas lugar).
      Mientras siga bajo, detiene tambien lo nuevo que agreguen Radarr y Sonarr.
    - Cuando vuelve a haber Espacio.ReanudarGB (60) libres, reanuda solo las que detuvo el. Las que pausaste
      vos a mano quedan como estaban.
  El estado queda en C:\ProgramData\MediaStack\espacio-estado.json (lo muestra el panel y avisa en Windows).

  Lo corre la tarea "Media - Espacio libre" como LocalService (Instalar-EspacioLibre.bat). qBittorrent atiende
  sin clave a 127.0.0.1 (la misma API que usa el panel).
    -UnaVez   una revision y sale, mostrando lo que ve (no cambia nada si hay espacio de sobra)
#>
param(
  [int]$Segundos = 60,
  [switch]$UnaVez
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Config-Media.ps1')
$cfg = Get-ConfigMedia
$Base = 'C:\ProgramData\MediaStack'
$logDir = Join-Path $Base 'logs'
$ArchEstado = Join-Path $Base 'espacio-estado.json'
$Api = "http://127.0.0.1:$($cfg.Puertos.qBittorrent)/api/v2"
$GB = [double]1GB

$PausarGB = [double]$cfg.Espacio.PausarGB
$ReanudarGB = [double]$cfg.Espacio.ReanudarGB
if ($PausarGB -lt 1) { $PausarGB = 50 }
if ($ReanudarGB -le $PausarGB) { $ReanudarGB = $PausarGB + 10 }   # margen para no pausar y reanudar cada minuto
if ($cfg.Espacio.Segundos -and -not $PSBoundParameters.ContainsKey('Segundos')) { $Segundos = [Math]::Max(15, [int]$cfg.Espacio.Segundos) }

# Descargas sin terminar que siguen ocupando lugar (en cola tambien: arrancarian solas)
$EstadosDetenidos = 'stoppedDL', 'pausedDL', 'error', 'missingFiles'

function Write-Log([string]$t) {
  $linea = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $t
  if ($UnaVez) { Write-Host $linea; return }
  try {
    if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
    Add-Content -LiteralPath (Join-Path $logDir ('espacio-{0:yyyy-MM}.log' -f (Get-Date))) -Value $linea -Encoding UTF8
  } catch { }
}

function Get-Libre {
  $d = New-Object IO.DriveInfo($cfg.Raiz.Substring(0, 1))
  [pscustomobject]@{ Libre = [double]$d.AvailableFreeSpace; Total = [double]$d.TotalSize; Unidad = $d.Name }
}

# qBittorrent 5 usa stop/start; el 4.x, pause/resume
function Invoke-Qbit([string]$accion, [string[]]$hashes) {
  if (-not $hashes.Count) { return }
  $viejo = @{ stop = 'pause'; start = 'resume' }[$accion]
  $cuerpo = @{ hashes = ($hashes -join '|') }
  try { Invoke-RestMethod -Uri "$Api/torrents/$accion" -Method Post -Body $cuerpo -TimeoutSec 15 | Out-Null }
  catch {
    if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) {
      Invoke-RestMethod -Uri "$Api/torrents/$viejo" -Method Post -Body $cuerpo -TimeoutSec 15 | Out-Null
    } else { throw }
  }
}

function Read-Estado {
  $e = [ordered]@{ pausado = $false; desde = $null; torrents = @() }
  if (Test-Path -LiteralPath $ArchEstado) {
    try {
      $j = Get-Content -LiteralPath $ArchEstado -Raw -Encoding UTF8 | ConvertFrom-Json
      $e.pausado = [bool]$j.pausado; $e.desde = $j.desde
      $e.torrents = @($j.torrents | Where-Object { $_ -and $_.hash } | ForEach-Object { [ordered]@{ hash = [string]$_.hash; nombre = [string]$_.nombre } })
    } catch { }
  }
  $e
}

function Save-Estado($e, $disco, [bool]$okQbit, [string]$errorTxt) {
  $o = [ordered]@{
    fecha = (Get-Date).ToString('s'); unidad = $disco.Unidad
    libre = $disco.Libre; total = $disco.Total; pausarGB = $PausarGB; reanudarGB = $ReanudarGB; segundos = $Segundos
    pausado = $e.pausado; desde = $e.desde; torrents = @($e.torrents); okQbit = $okQbit; error = $errorTxt
  }
  if ($UnaVez) { return }   # a mano no pisa el estado de la tarea (y el archivo no queda con tu usuario de dueno)
  $tmp = "$ArchEstado.tmp"
  try {
    [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $o -Depth 5 -Compress), (New-Object Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $ArchEstado -Force
  } catch { Write-Log "no pude guardar el estado: $($_.Exception.Message)" }
}

function Invoke-Revision {
  $e = Read-Estado
  $disco = Get-Libre
  $libreGB = [math]::Round($disco.Libre / $GB, 1)
  $okQbit = $true; $errorTxt = ''
  try {
    $todos = @(Invoke-RestMethod -Uri "$Api/torrents/info" -TimeoutSec 15)
    if ($disco.Libre -lt $PausarGB * $GB) {
      $activos = @($todos | Where-Object { $_.progress -lt 1 -and $_.state -notin $EstadosDetenidos })
      if ($activos.Count) {
        Invoke-Qbit 'stop' @($activos | ForEach-Object { [string]$_.hash })
        $ya = @{}; foreach ($t in $e.torrents) { $ya[$t.hash] = $true }
        foreach ($t in $activos) { if (-not $ya.ContainsKey([string]$t.hash)) { $e.torrents += [ordered]@{ hash = [string]$t.hash; nombre = [string]$t.name } } }
        $nombres = ($activos | Select-Object -First 3 | ForEach-Object { $_.name }) -join '; '
        Write-Log ("quedan {0} GB libres (minimo {1}): detuve {2} descarga(s): {3}{4}" -f $libreGB, $PausarGB, $activos.Count, $nombres, $(if ($activos.Count -gt 3) { '...' }))
      }
      if (-not $e.pausado) {
        $e.pausado = $true; $e.desde = (Get-Date).ToString('s')
        if (-not $activos.Count) { Write-Log ("quedan {0} GB libres (minimo {1}): no habia descargas activas" -f $libreGB, $PausarGB) }
      }
    }
    elseif ($e.pausado -and $disco.Libre -ge $ReanudarGB * $GB) {
      $porHash = @{}; foreach ($t in $todos) { $porHash[[string]$t.hash] = $t }
      $reanudar = @($e.torrents | Where-Object { $porHash.ContainsKey($_.hash) -and $porHash[$_.hash].state -in 'stoppedDL', 'pausedDL' } | ForEach-Object { $_.hash })
      Invoke-Qbit 'start' $reanudar
      Write-Log ("hay {0} GB libres (reanudo con {1}): reanude {2} descarga(s)" -f $libreGB, $ReanudarGB, $reanudar.Count)
      $e.pausado = $false; $e.desde = $null; $e.torrents = @()
    }
    elseif ($e.pausado) {
      # Entre los dos umbrales todavia no se reanuda (si baja otra vez del minimo, se vuelve a frenar lo que arranco).
      # Se olvidan los torrents que ya no existen.
      $e.torrents = @($e.torrents | Where-Object { $h = $_.hash; $todos | Where-Object { [string]$_.hash -eq $h } })
    }
  }
  catch { $okQbit = $false; $errorTxt = $_.Exception.Message; Write-Log "qBittorrent no respondio: $errorTxt" }
  Save-Estado $e $disco $okQbit $errorTxt
  if ($UnaVez) {
    Write-Host ("Libre en {0} {1} GB de {2} GB. Pausa bajo {3} GB, reanuda desde {4} GB." -f $disco.Unidad, $libreGB, [math]::Round($disco.Total / $GB), $PausarGB, $ReanudarGB)
    Write-Host ("Estado: {0}{1}" -f $(if ($e.pausado) { 'descargas detenidas por falta de espacio' } else { 'descargas normales' }), $(if ($e.torrents.Count) { " ($($e.torrents.Count) detenidas por el guardian)" }))
  }
  [pscustomobject]@{ LibreGB = $libreGB; Pausado = $e.pausado }
}

$cuenta = [Security.Principal.WindowsIdentity]::GetCurrent().Name
Write-Log "inicio (cuenta $cuenta, cada $Segundos s, pausa bajo $PausarGB GB y reanuda desde $ReanudarGB GB)"
$ultimoResumen = [datetime]::MinValue
do {
  try {
    $r = Invoke-Revision
    if (-not $UnaVez -and ((Get-Date) - $ultimoResumen).TotalHours -ge 6) {
      Write-Log ("sigo andando: {0} GB libres{1}" -f $r.LibreGB, $(if ($r.Pausado) { ', descargas detenidas' }))
      $ultimoResumen = Get-Date
    }
  }
  catch { Write-Log "error: $($_.Exception.Message)" }
  if (-not $UnaVez) { Start-Sleep -Seconds $Segundos }
} while (-not $UnaVez)
