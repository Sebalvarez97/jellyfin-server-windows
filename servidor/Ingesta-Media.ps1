<#
  Ingesta-Media.ps1 - Servicio de ingesta: lo que se pega en <Raiz>\input (bajado por fuera de Seerr)
  termina en la biblioteca con el nombre que Jellyfin espera. El renombrado lo hacen Radarr y Sonarr
  (API de Manual Import), igual que con lo que piden por Seerr.

  Corre todo el tiempo como LocalService (tarea "Media - Ingesta", la crea Instalar-Ingesta.bat).
  NUNCA ejecuta, abre con otro programa ni descomprime nada: solo lee el tamano, la fecha y los primeros
  bytes de cada video (para saber si de verdad es un video) y mueve archivos dentro del mismo disco.

    input\<entrada>        carpeta o archivo tal cual se bajo
      | espera a que deje de crecer y no este bloqueado (copia en curso)
      +- extension peligrosa o "video" que en realidad es un .exe/.zip --> input\_cuarentena  (amenaza)
      +- no se puede identificar con confianza ---------------------------> input\_revisar     (+ motivo)
      +- Radarr/Sonarr la identifica -> se agrega si no estaba (sin buscar) -> Manual Import (mover)
                                         +- lo que sobra (.nfo, .txt, samples) -> input\_importado
  Si la pelicula o el episodio YA tiene archivo en la biblioteca, no se reemplaza (seria borrar el
  anterior): va a _revisar. Los sueltos ("Peli.mkv" + "Peli.es.srt") se juntan antes en una carpeta.

  Log: C:\ProgramData\MediaStack\logs\ingesta-<anio-mes>.log
  Estado (para el panel): C:\ProgramData\MediaStack\ingesta-estado.json

  -UnaVez       un solo barrido y sale (para probar a mano)
  -EsperaSegundos  pisa Ingesta.EsperaSegundos (cuanto tiene que estar quieta una entrada)
  -TamanoMinimoMB  pisa Ingesta.TamanoMinimoMB
#>
param(
  [switch]$UnaVez,
  [int]$EsperaSegundos = -1,
  [int]$TamanoMinimoMB = -1
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Config-Media.ps1'); $cfg = Get-ConfigMedia
$I = $cfg.Ingesta
$PuertosApp = $cfg.Puertos

$Espera = $(if ($EsperaSegundos -ge 0) { $EsperaSegundos } else { [int]$I.EsperaSegundos })
$MinMB = $(if ($TamanoMinimoMB -ge 0) { $TamanoMinimoMB } else { [int]$I.TamanoMinimoMB })
$Barrido = [Math]::Max(30, [int]$I.BarridoSegundos)
$ModoImport = $(if ([string]$I.Modo -eq 'copiar') { 'copy' } else { 'move' })
$Protegidas = @(@($I.SeriesProtegidas) | ForEach-Object { $_ } | Where-Object { "$_" -match '^\d+$' } | ForEach-Object { [int]$_ })

$Entrada = [string]$I.Carpeta
if (-not [IO.Path]::IsPathRooted($Entrada)) { $Entrada = Join-Path $cfg.Raiz $Entrada }
$Entrada = $Entrada.TrimEnd('\')
$DirCuarentena = Join-Path $Entrada '_cuarentena'
$DirRevisar = Join-Path $Entrada '_revisar'
$DirImportado = Join-Path $Entrada '_importado'
$Propias = @('_cuarentena', '_revisar', '_importado')
$script:UltimoMotivo = ''

$Base = 'C:\ProgramData\MediaStack'
$DirLogs = Join-Path $Base 'logs'
$ArchEstado = Join-Path $Base 'ingesta-estado.json'

# Extensiones
$ExtVideo = @('.mkv', '.mp4', '.avi', '.m4v', '.ts')
$ExtSub = @('.srt', '.ass', '.ssa', '.sub', '.idx')
$ExtPeligrosa = @('.exe', '.scr', '.lnk', '.bat', '.cmd', '.com', '.pif', '.vbs', '.js', '.msi', '.zip', '.zipx', '.rar', '.7z',
  '.iso', '.ps1', '.hta', '.jar',
  # ademas de la lista pedida: otros que Windows ejecuta o monta, y comprimidos
  '.vbe', '.jse', '.wsf', '.wsh', '.cpl', '.dll', '.msp', '.msix', '.appx', '.appxbundle', '.reg', '.scf', '.url', '.inf',
  '.chm', '.psm1', '.cab', '.img', '.vhd', '.vhdx', '.gz', '.tgz', '.tar', '.bz2', '.xz', '.apk', '.sh', '.application', '.gadget')
$ExtSobrante = @('.nfo', '.txt', '.jpg', '.jpeg', '.png', '.gif', '.webp', '.sfv', '.md5', '.sha1', '.srr', '.nzb', '.xml', '.json')
$ExtTemporal = @('.!qb', '.part', '.crdownload', '.partial', '.!ut', '.tmp', '.downloading', '.opdownload')
$Ignorar = @('desktop.ini', 'thumbs.db', '.ds_store')
$CarpetasExtra = '^(sample|samples|extras?|featurettes?|trailers?|behind the scenes|deleted scenes|interviews|shorts|other|otros)$'
$ReEpisodio = '(?i)(\bS\d{1,2}[ ._-]*E\d{1,4}|\bS\d{1,2}\b|\b\d{1,2}x\d{2,3}\b|\b(season|temporada|temp)[ ._-]*\d{1,2}\b|\bcap(itulo)?[ ._-]*\d{1,4}\b)'

# ===================== Utilidades =====================
function Log([string]$t, [string]$nivel = 'INFO') {
  $linea = '{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date), $nivel, $t
  try {
    if (-not (Test-Path -LiteralPath $DirLogs)) { New-Item -ItemType Directory -Force -Path $DirLogs | Out-Null }
    [IO.File]::AppendAllText((Join-Path $DirLogs ('ingesta-{0:yyyy-MM}.log' -f (Get-Date))), $linea + "`r`n", [Text.Encoding]::UTF8)
  }
  catch { }
  Write-Host $linea
}

function Normalizar([string]$t) {
  if (-not $t) { return '' }
  $t = $t -replace '\s*\(\d{4}\)\s*$', ''
  $d = $t.Normalize([Text.NormalizationForm]::FormD)
  $sb = New-Object Text.StringBuilder
  foreach ($c in $d.ToCharArray()) {
    if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($c) -ne [Globalization.UnicodeCategory]::NonSpacingMark) { [void]$sb.Append($c) }
  }
  (($sb.ToString().ToLowerInvariant() -replace '&', 'and') -replace '[^a-z0-9]', '')
}

$Claves = @{}
function Get-Clave([string]$app) {
  if (-not $Claves[$app]) {
    $nombre = $(if ($app -eq 'radarr') { 'Radarr' } else { 'Sonarr' })
    $Claves[$app] = ([xml](Get-Content -LiteralPath "C:\ProgramData\$nombre\config.xml" -Raw)).Config.ApiKey
  }
  $Claves[$app]
}

function Api([string]$app, [string]$ruta, [string]$metodo = 'GET', $cuerpo = $null, [int]$segs = 60) {
  $puerto = $(if ($app -eq 'radarr') { $PuertosApp.Radarr } else { $PuertosApp.Sonarr })
  $url = "http://127.0.0.1:$puerto/api/v3/$ruta"
  $arg = @{ Uri = $url; Method = $metodo; Headers = @{ 'X-Api-Key' = (Get-Clave $app) }; TimeoutSec = $segs; UseBasicParsing = $true }
  if ($null -ne $cuerpo) {
    $arg.Body = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $cuerpo -Depth 12 -Compress))
    $arg.ContentType = 'application/json; charset=utf-8'
  }
  try { Invoke-RestMethod @arg }
  catch {
    $det = ''
    if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $det = ' ' + ($_.ErrorDetails.Message -replace '\s+', ' ') }
    if ($det.Length -gt 400) { $det = $det.Substring(0, 400) }
    throw "$app $metodo $($ruta -replace '\?.*$', ''): $($_.Exception.Message)$det"
  }
}
function ApiLista([string]$app, [string]$ruta) { , @(Api $app $ruta | ForEach-Object { $_ }) }
function Q([string]$t) { [uri]::EscapeDataString($t) }

# Id explicito en el nombre, con la convencion de Jellyfin/Sonarr/Radarr: "Serie [tvdbid-157521]",
# "Peli (2019) [tmdbid-123]", "[imdbid-tt0063350]" (tambien {tvdb-123}). Con el id no hay que adivinar.
$ReIds = @{
  tvdb = '(?i)[\[{(]\s*tvdb(?:id)?\s*[-:= ]\s*(\d{1,9})\s*[\]})]'
  tmdb = '(?i)[\[{(]\s*tmdb(?:id)?\s*[-:= ]\s*(\d{1,9})\s*[\]})]'
  imdb = '(?i)[\[{(]\s*imdb(?:id)?\s*[-:= ]\s*(tt\d{5,10})\s*[\]})]'
}
function Get-IdNombre([string]$texto, [string]$tipo) {
  $mt = [regex]::Match([string]$texto, $ReIds[$tipo])
  $(if ($mt.Success) { $mt.Groups[1].Value } else { '' })
}
# Busca el id en el nombre de la entrada y en las carpetas/archivos de sus videos
function Get-IdEntrada([string]$nombreEntrada, $videos, [string]$tipo) {
  foreach ($texto in @($nombreEntrada) + @($videos | ForEach-Object { $_.Rel })) {
    $valor = Get-IdNombre $texto $tipo
    if ($valor) { return $valor }
  }
  ''
}

# Nombre libre dentro de una carpeta: "x", "x (2)", "x (3)"...
function Get-Libre([string]$dir, [string]$nombre) {
  $base = $nombre; $ext = ''
  if (Test-Path -LiteralPath (Join-Path $dir $nombre) -PathType Leaf) { $base = [IO.Path]::GetFileNameWithoutExtension($nombre); $ext = [IO.Path]::GetExtension($nombre) }
  $dest = Join-Path $dir $nombre
  $n = 2
  while (Test-Path -LiteralPath $dest) { $dest = Join-Path $dir ('{0} ({1}){2}' -f $base, $n, $ext); $n++ }
  $dest
}

# Mueve un archivo o carpeta (mismo disco: instantaneo). Devuelve la ruta final.
function Mover([string]$origen, [string]$dirDestino, [string]$nombre = '') {
  if (-not $nombre) { $nombre = Split-Path -Leaf $origen }
  if (-not (Test-Path -LiteralPath $dirDestino)) { New-Item -ItemType Directory -Force -Path $dirDestino | Out-Null }
  $dest = Get-Libre $dirDestino $nombre
  if (Test-Path -LiteralPath $origen -PathType Container) { [IO.Directory]::Move($origen, $dest) } else { [IO.File]::Move($origen, $dest) }
  $dest
}

function Escribir-Texto([string]$ruta, [string]$texto) { [IO.File]::WriteAllText($ruta, $texto, (New-Object Text.UTF8Encoding($true))) }

# Lista los archivos de una entrada SIN seguir junctions ni enlaces simbolicos
function Get-Archivos([string]$ruta) {
  $res = New-Object System.Collections.Generic.List[object]
  $enlaces = New-Object System.Collections.Generic.List[string]
  $raizLen = $(if (Test-Path -LiteralPath $ruta -PathType Container) { $ruta.Length + 1 } else { (Split-Path -Parent $ruta).Length + 1 })
  $pila = New-Object System.Collections.Generic.Stack[object]
  $it = Get-Item -LiteralPath $ruta -Force
  if ($it.Attributes -band [IO.FileAttributes]::ReparsePoint) { $enlaces.Add($ruta) }
  elseif ($it.PSIsContainer) { $pila.Push($it) }
  else { $res.Add($it) }
  while ($pila.Count) {
    $d = $pila.Pop()
    foreach ($x in $d.EnumerateFileSystemInfos()) {
      if ($x.Attributes -band [IO.FileAttributes]::ReparsePoint) { $enlaces.Add($x.FullName); continue }
      if ($x.Attributes -band [IO.FileAttributes]::Directory) { $pila.Push($x) } else { $res.Add($x) }
    }
  }
  [pscustomobject]@{
    Archivos = @($res | ForEach-Object {
        [pscustomobject]@{ Ruta = $_.FullName; Rel = $_.FullName.Substring([Math]::Min($raizLen, $_.FullName.Length)); Nombre = $_.Name
          Ext = $_.Extension.ToLowerInvariant(); Tam = [int64]$_.Length; Fecha = $_.LastWriteTimeUtc }
      })
    Enlaces = @($enlaces)
  }
}

# Lee los primeros bytes (sin ejecutar ni abrir con otro programa) y dice que es en realidad
function Get-Contenido([string]$ruta) {
  $buf = New-Object byte[] 400
  $n = 0
  $fs = [IO.File]::Open($ruta, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
  try { $n = $fs.Read($buf, 0, $buf.Length) } finally { $fs.Close() }
  if ($n -lt 4) { return 'vacio' }
  $asc = [Text.Encoding]::ASCII.GetString($buf, 0, [Math]::Min($n, 16))
  if ($buf[0] -eq 0x4D -and $buf[1] -eq 0x5A) { return 'ejecutable' }                                     # MZ
  if ($buf[0] -eq 0x50 -and $buf[1] -eq 0x4B -and $buf[2] -in 3, 5, 7) { return 'comprimido' }            # PK (zip)
  if ($asc.StartsWith('Rar!') -or $asc.StartsWith('MSCF') -or $asc.StartsWith('ITSF')) { return 'comprimido' }
  if ($buf[0] -eq 0x37 -and $buf[1] -eq 0x7A -and $buf[2] -eq 0xBC -and $buf[3] -eq 0xAF) { return 'comprimido' }  # 7z
  if ($buf[0] -eq 0x1F -and $buf[1] -eq 0x8B) { return 'comprimido' }                                     # gzip
  if ($buf[0] -eq 0xD0 -and $buf[1] -eq 0xCF -and $buf[2] -eq 0x11 -and $buf[3] -eq 0xE0) { return 'instalador' }  # OLE (msi)
  if ($buf[0] -eq 0x4C -and $buf[1] -eq 0x00 -and $buf[2] -eq 0x00 -and $buf[3] -eq 0x00 -and $buf[4] -eq 0x01 -and $buf[5] -eq 0x14) { return 'acceso-directo' }
  if ($asc.StartsWith('#!') -or $asc -match '^\s*<(html|script|\?xml|hta)') { return 'script' }
  if ($buf[0] -eq 0x1A -and $buf[1] -eq 0x45 -and $buf[2] -eq 0xDF -and $buf[3] -eq 0xA3) { return 'video' } # Matroska
  if ($n -ge 8) {
    $caja = [Text.Encoding]::ASCII.GetString($buf, 4, 4)
    if ($caja -in 'ftyp', 'moov', 'mdat', 'free', 'wide', 'skip') { return 'video' }                       # MP4/M4V
  }
  if ($asc.StartsWith('RIFF') -and $n -ge 12 -and [Text.Encoding]::ASCII.GetString($buf, 8, 3) -eq 'AVI') { return 'video' }
  if ($n -ge 189 -and $buf[0] -eq 0x47 -and $buf[188] -eq 0x47) { return 'video' }                         # MPEG-TS
  if ($n -ge 197 -and $buf[4] -eq 0x47 -and $buf[196] -eq 0x47) { return 'video' }                         # M2TS
  'desconocido'
}

function Test-Bloqueado([string]$ruta) {
  try { $fs = [IO.File]::Open($ruta, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read); $fs.Close(); $false }
  catch { $true }
}

# ===================== Estado (para el panel) =====================
$Estado = [ordered]@{
  version = 1; generado = $null; ok = $true; error = ''
  servicio = [ordered]@{ inicio = (Get-Date).ToString('s'); pid = $PID; cuenta = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    carpeta = $Entrada; modo = [string]$I.Modo; agregarNuevos = [bool]$I.AgregarNuevos; seguirSeriesNuevas = [bool]$I.SeguirSeriesNuevas
    esperaSegundos = $Espera; barridoSegundos = $Barrido }
  ultimoBarrido = $null; proximoBarrido = $null
  pendientes = @(); cuarentena = @(); revisar = @(); ultimas = @()
  totales = [ordered]@{ importados = 0; revisar = 0; cuarentena = 0; errores = 0 }
}
$Ultimas = New-Object System.Collections.Generic.List[object]
# Lo anterior (si el servicio se reinicia no se pierden las ultimas entradas ni los totales)
try {
  if (Test-Path -LiteralPath $ArchEstado) {
    $ant = Get-Content -LiteralPath $ArchEstado -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($u in @($ant.ultimas | ForEach-Object { $_ })) { if ($u) { $Ultimas.Add($u) } }
    foreach ($k in @('importados', 'revisar', 'cuarentena', 'errores')) { if ($ant.totales.$k) { $Estado.totales[$k] = [int]$ant.totales.$k } }
  }
}
catch { }

function Add-Resultado([string]$nomEntrada, [string]$resultado, [string]$detalle, [hashtable]$extra = @{}) {
  $r = [ordered]@{ fecha = (Get-Date).ToString('s'); entrada = $nomEntrada; resultado = $resultado; tipo = ''; titulo = ''; detalle = $detalle; agregado = $false; archivos = @() }
  foreach ($k in $extra.Keys) { $r[$k] = $extra[$k] }
  $Ultimas.Insert(0, [pscustomobject]$r)
  while ($Ultimas.Count -gt 50) { $Ultimas.RemoveAt($Ultimas.Count - 1) }
  switch ($resultado) {
    'importado' { $Estado.totales.importados++ }
    'parcial' { $Estado.totales.importados++; $Estado.totales.revisar++ }
    'revisar' { $Estado.totales.revisar++ }
    'cuarentena' { $Estado.totales.cuarentena++ }
    default { $Estado.totales.errores++ }
  }
  Log ("{0}: {1} - {2}" -f $resultado.ToUpper(), $nomEntrada, $detalle) $(if ($resultado -eq 'importado') { 'INFO' } else { 'WARN' })
}

function Leer-Motivo([string]$archivo, [int]$lineas = 20) {
  if (-not (Test-Path -LiteralPath $archivo)) { return '' }
  try { ((@(Get-Content -LiteralPath $archivo -Encoding UTF8 -TotalCount 20) | Where-Object { $_.Trim() } | Select-Object -First $lineas) -join '; ').Trim() -replace '^Motivo: ', '' } catch { '' }
}

function Guardar-Estado {
  $Estado.generado = (Get-Date).ToString('s')
  $Estado.ultimas = [object[]]$Ultimas.ToArray()
  # Cuarentena y revisar se leen de las carpetas: si las vacias a mano, el panel se entera
  $Estado.cuarentena = @(if (Test-Path -LiteralPath $DirCuarentena) {
      Get-ChildItem -LiteralPath $DirCuarentena -Directory -Force | Sort-Object LastWriteTime -Descending | Select-Object -First 100 | ForEach-Object {
        $mot = Join-Path $_.FullName 'MOTIVO.txt'
        $arch = @(Get-ChildItem -LiteralPath $_.FullName -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'MOTIVO.txt' })
        [ordered]@{ amenaza = $true; nombre = $_.Name; ruta = $_.FullName; fecha = $_.CreationTime.ToString('s'); motivo = (Leer-Motivo $mot)
          archivos = @($arch | Select-Object -First 20 | ForEach-Object { $_.Name }) }
      } })
  $Estado.revisar = @(if (Test-Path -LiteralPath $DirRevisar) {
      Get-ChildItem -LiteralPath $DirRevisar -Force | Where-Object { $_.Name -notlike '* - MOTIVO.txt' } |
        Sort-Object LastWriteTime -Descending | Select-Object -First 100 | ForEach-Object {
          $mot = Join-Path $DirRevisar "$($_.Name) - MOTIVO.txt"
          $fecha = $(if (Test-Path -LiteralPath $mot) { (Get-Item -LiteralPath $mot).LastWriteTime } else { $_.LastWriteTime })
          [ordered]@{ nombre = $_.Name; ruta = $_.FullName; fecha = $fecha.ToString('s'); motivo = (Leer-Motivo $mot 1) }
        } })
  $Estado.pendientes = @($Vistos.Keys | Sort-Object | ForEach-Object {
      $v = $Vistos[$_]
      [ordered]@{ entrada = $_; desde = $v.Primero.ToString('s'); estado = $v.Estado; detalle = $v.Detalle }
    })
  $txt = $Estado | ConvertTo-Json -Depth 8
  $tmp = "$ArchEstado.tmp"
  try {
    [IO.File]::WriteAllText($tmp, $txt, (New-Object Text.UTF8Encoding($false)))
    if (Test-Path -LiteralPath $ArchEstado) { [IO.File]::Replace($tmp, $ArchEstado, [NullString]::Value) } else { [IO.File]::Move($tmp, $ArchEstado) }
  }
  catch {
    # Si no se puede reemplazar (permisos), se escribe directo
    try { [IO.File]::WriteAllText($ArchEstado, $txt, (New-Object Text.UTF8Encoding($false))); Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    catch { Log "No pude escribir $ArchEstado`: $($_.Exception.Message)" 'ERROR' }
  }
}

# ===================== Destinos: cuarentena, revisar, importado =====================
function Fecha-Carpeta { '{0:yyyy-MM-dd HHmm}' -f (Get-Date) }

# Mueve UN archivo peligroso a _cuarentena\<fecha> <entrada>\ con ".bloqueado" al final (asi no se abre con doble clic)
function A-Cuarentena([string]$nomEntrada, $archivo, [string]$motivo, [ref]$carpeta) {
  if (-not $carpeta.Value) {
    $carpeta.Value = Get-Libre $DirCuarentena ('{0} {1}' -f (Fecha-Carpeta), $nomEntrada)
    New-Item -ItemType Directory -Force -Path $carpeta.Value | Out-Null
  }
  $relDir = Split-Path -Parent $archivo.Rel
  $dest = $(if ($relDir) { Join-Path $carpeta.Value $relDir } else { $carpeta.Value })
  $final = Mover $archivo.Ruta $dest ($archivo.Nombre + '.bloqueado')
  Add-Content -LiteralPath (Join-Path $carpeta.Value 'MOTIVO.txt') -Value ('{0}: {1}' -f $archivo.Rel, $motivo) -Encoding UTF8
  $final
}

function A-Revisar([string]$ruta, [string]$motivo) {
  if (-not (Test-Path -LiteralPath $ruta)) { return '' }
  $final = Mover $ruta $DirRevisar
  $texto = "Motivo: $motivo`r`n`r`nQue hacer: corregilo (por ejemplo renombra la carpeta como 'Titulo (Anio)' o 'Serie S01E02'," +
  " o agrega el titulo en Radarr/Sonarr) y volve a mover la carpeta a input. Si no la queres, borrala vos.`r`n" +
  "Original: $ruta`r`nFecha: $((Get-Date).ToString('s'))"
  Escribir-Texto (Join-Path $DirRevisar ((Split-Path -Leaf $final) + ' - MOTIVO.txt')) $texto
  $final
}

function A-Importado([string]$ruta) {
  if (-not (Test-Path -LiteralPath $ruta)) { return '' }
  Mover $ruta $DirImportado
}

# ===================== Identificacion =====================
$Perfiles = @{}
function Get-PerfilId([string]$app, [string]$nombre) {
  $k = "$app|$nombre"
  if (-not $Perfiles[$k]) {
    $p = (ApiLista $app 'qualityprofile') | Where-Object { $_.name -eq $nombre } | Select-Object -First 1
    if (-not $p) { throw "No existe el perfil de calidad '$nombre' en $app" }
    $Perfiles[$k] = [int]$p.id
  }
  $Perfiles[$k]
}

function Es-Extra($a) {
  if ($a.Nombre -match '(?i)(^|[\W_])(sample|trailer|featurette)([\W_]|$)') { return $true }
  foreach ($parte in @((Split-Path -Parent $a.Rel) -split '\\' | Where-Object { $_ })) { if ($parte -match "(?i)$CarpetasExtra") { return $true } }
  $false
}

function Parece-Episodio([string]$nombreEntrada, $video) {
  if (Get-IdEntrada $nombreEntrada @($video) 'tvdb') { return $true }
  if ((Get-IdEntrada $nombreEntrada @($video) 'tmdb') -or (Get-IdEntrada $nombreEntrada @($video) 'imdb')) { return $false }
  if ($video.Rel -match $ReEpisodio -or $nombreEntrada -match $ReEpisodio) { return $true }
  # Anime y otros con numeracion absoluta: Sonarr reconoce una serie que ya tenes y Radarr no reconoce una pelicula
  $base = [IO.Path]::GetFileNameWithoutExtension($video.Nombre)
  $s = Api 'sonarr' "parse?title=$(Q $base)"
  if ($s.series -and @($s.episodes).Count) {
    $r = Api 'radarr' "parse?title=$(Q $base)"
    if (-not $r.movie) { return $true }
  }
  $false
}

# Pelicula: devuelve @{ Ok; Movie (de Radarr, puede no tener id); Motivo }
function Buscar-Pelicula([string]$nombreEntrada, $video, [bool]$esCarpeta) {
  $script:UltimoMotivo = ''
  # Con [tmdbid-N] o [imdbid-ttN] en el nombre se usa ese id y no se busca por titulo
  $idTmdb = Get-IdEntrada $nombreEntrada @($video) 'tmdb'
  $idImdb = Get-IdEntrada $nombreEntrada @($video) 'imdb'
  if ($idTmdb -or $idImdb) {
    $etiqueta = $(if ($idTmdb) { "tmdbid-$idTmdb" } else { "imdbid-$idImdb" })
    try { $mv = Api 'radarr' $(if ($idTmdb) { "movie/lookup/tmdb?tmdbId=$idTmdb" } else { "movie/lookup/imdb?imdbId=$idImdb" }) }
    catch { return @{ Ok = $false; Motivo = "no encontre en TMDB una pelicula con [$etiqueta]: revisa el id del nombre ($($_.Exception.Message))" } }
    $mv = @($mv | ForEach-Object { $_ }) | Where-Object { $_.tmdbId } | Select-Object -First 1
    if (-not $mv) { return @{ Ok = $false; Motivo = "no encontre en TMDB una pelicula con [$etiqueta]: revisa el id del nombre" } }
    $enBib = (ApiLista 'radarr' "movie?tmdbId=$($mv.tmdbId)") | Where-Object { [int]$_.tmdbId -eq [int]$mv.tmdbId } | Select-Object -First 1
    return @{ Ok = $true; Movie = $(if ($enBib) { $enBib } else { $mv }); PorId = $true }
  }
  $nombres = @()
  if ($esCarpeta) { $nombres += $nombreEntrada }
  $nombres += [IO.Path]::GetFileNameWithoutExtension($video.Nombre)
  $encontradas = @{}
  $sinAnio = @()
  foreach ($n in $nombres) {
    $p = Api 'radarr' "parse?title=$(Q $n)"
    if ($p.movie -and $p.movie.id) { $encontradas["id:$($p.movie.id)"] = $p.movie; continue }
    $info = $p.parsedMovieInfo
    if (-not $info -or -not $info.primaryMovieTitle) { continue }
    if (-not [int]$info.year) { $sinAnio += $info.primaryMovieTitle; continue }
    $titulos = @($info.movieTitles | ForEach-Object { $_ }) + @($info.primaryMovieTitle) | Select-Object -Unique
    $buscados = @($titulos | ForEach-Object { Normalizar $_ })
    $cand = ApiLista 'radarr' "movie/lookup?term=$(Q ("{0} {1}" -f $info.primaryMovieTitle, $info.year))"
    $ok = @($cand | Where-Object {
        $m = $_
        if ([int]$m.year -ne [int]$info.year) { return $false }
        $nombresM = @($m.title, $m.originalTitle) + @($m.alternateTitles | ForEach-Object { $_.title })
        @($nombresM | Where-Object { $_ -and ((Normalizar $_) -in $buscados) }).Count -gt 0
      })
    foreach ($m in $ok) { $encontradas[$(if ($m.id) { "id:$($m.id)" } else { "tmdb:$($m.tmdbId)" })] = $m }
    if (-not $ok.Count) {
      $parecidas = @($cand | Select-Object -First 3 | ForEach-Object { '{0} ({1}) tmdb {2}' -f $_.title, $_.year, $_.tmdbId }) -join ', '
      $top = @($cand) | Select-Object -First 1
      $script:UltimoMotivo = "no encontre en TMDB una pelicula '$($info.primaryMovieTitle)' de $($info.year)$(if ($parecidas) { " (parecidas: $parecidas)" })" +
        $(if ($top) { ". Si es '$($top.title) ($($top.year))', agregale [tmdbid-$($top.tmdbId)] al nombre de la carpeta (por ejemplo '$($info.primaryMovieTitle) ($($info.year)) [tmdbid-$($top.tmdbId)]') y volve a moverla a input" } else { '' })
    }
  }
  # La de la biblioteca y la de TMDB pueden ser la misma
  $porTmdb = @{}
  foreach ($m in $encontradas.Values) { if (-not $porTmdb.ContainsKey([string]$m.tmdbId) -or $m.id) { $porTmdb[[string]$m.tmdbId] = $m } }
  if ($porTmdb.Count -eq 1) { return @{ Ok = $true; Movie = @($porTmdb.Values)[0] } }
  if ($porTmdb.Count -gt 1) {
    return @{ Ok = $false; Motivo = 'el nombre coincide con mas de una pelicula: ' + ((@($porTmdb.Values) | ForEach-Object { '{0} ({1}) tmdb {2}' -f $_.title, $_.year, $_.tmdbId }) -join '; ') }
  }
  if ($script:UltimoMotivo) { $m = $script:UltimoMotivo; $script:UltimoMotivo = ''; return @{ Ok = $false; Motivo = $m } }
  if ($sinAnio) { return @{ Ok = $false; Motivo = "el nombre no tiene el anio ('$($sinAnio[0])'): renombralo como 'Titulo (Anio)'" } }
  @{ Ok = $false; Motivo = "Radarr no pudo sacar titulo y anio del nombre: renombra la carpeta como 'Titulo (Anio)', por ejemplo 'Volver al futuro (1985)'" }
}

# Serie: devuelve @{ Ok; Series; Motivo }
function Buscar-Serie([string]$nombreEntrada, $videos, [bool]$esCarpeta) {
  # Con [tvdbid-N] en el nombre se usa ese id y no se busca por titulo (series con titulo en otro idioma en TVDB)
  $idTvdb = Get-IdEntrada $nombreEntrada $videos 'tvdb'
  if ($idTvdb) {
    $sr = (ApiLista 'sonarr' "series?tvdbId=$idTvdb") | Where-Object { [string]$_.tvdbId -eq $idTvdb } | Select-Object -First 1
    if (-not $sr) { $sr = (ApiLista 'sonarr' "series/lookup?term=$(Q "tvdb:$idTvdb")") | Where-Object { [string]$_.tvdbId -eq $idTvdb } | Select-Object -First 1 }
    if (-not $sr) { return @{ Ok = $false; Motivo = "no encontre en TVDB una serie con [tvdbid-$idTvdb]: revisa el id del nombre" } }
    return @{ Ok = $true; Series = $sr; PorId = $true }
  }
  $series = @{}
  $sinSerie = @(); $sinLeer = @()
  foreach ($v in $videos) {
    $p = $null
    foreach ($n in @([IO.Path]::GetFileNameWithoutExtension($v.Nombre)) + @(if ($esCarpeta) { $nombreEntrada })) {
      $p = Api 'sonarr' "parse?title=$(Q $n)"
      if ($p.series -or ($p.parsedEpisodeInfo -and $p.parsedEpisodeInfo.seriesTitle)) { break }
    }
    if ($p.series) { $series["id:$($p.series.id)"] = $p.series }
    elseif ($p.parsedEpisodeInfo -and $p.parsedEpisodeInfo.seriesTitle) { $sinSerie += [pscustomobject]@{ Video = $v.Nombre; Info = $p.parsedEpisodeInfo } }
    else { $sinLeer += $v.Nombre }
  }
  if ($sinLeer.Count) { return @{ Ok = $false; Motivo = "Sonarr no pudo leer la serie ni el episodio de: $($sinLeer -join ', ')" } }
  if ($series.Count -gt 1) { return @{ Ok = $false; Motivo = 'la entrada mezcla episodios de varias series: ' + ((@($series.Values) | ForEach-Object { $_.title }) -join ', ') } }
  if ($series.Count -eq 1) {
    $s = @($series.Values)[0]
    # Todos los videos tienen que ser de esa serie: si alguno dice otra cosa, no se fuerza
    if ($sinSerie.Count) { return @{ Ok = $false; Motivo = "$($sinSerie[0].Video) no se reconoce como episodio de $($s.title) (dice '$($sinSerie[0].Info.seriesTitle)')" } }
    return @{ Ok = $true; Series = $s }
  }
  $sinSerie = @($sinSerie | ForEach-Object { $_.Info })
  $titulos = @($sinSerie | ForEach-Object { Normalizar $_.seriesTitleInfo.titleWithoutYear } | Select-Object -Unique)
  if ($titulos.Count -gt 1) { return @{ Ok = $false; Motivo = 'los archivos parecen de series distintas: ' + ((@($sinSerie | ForEach-Object { $_.seriesTitle } | Select-Object -Unique)) -join ', ') } }
  $info = $sinSerie[0]
  $titulo = [string]$info.seriesTitleInfo.titleWithoutYear
  if (-not $titulo) { $titulo = [string]$info.seriesTitle }
  $anio = [int]$info.seriesTitleInfo.year
  $cand = ApiLista 'sonarr' "series/lookup?term=$(Q $(if ($anio) { "$titulo $anio" } else { $titulo }))"
  $ok = @($cand | Where-Object { ((Normalizar $_.title) -eq (Normalizar $titulo)) -and (-not $anio -or [int]$_.year -eq $anio) })
  $ok = @($ok | Group-Object tvdbId | ForEach-Object { $_.Group[0] })
  if ($ok.Count -eq 1) { return @{ Ok = $true; Series = $ok[0] } }
  if ($ok.Count -gt 1) {
    return @{ Ok = $false; Motivo = "'$titulo' coincide con varias series: " + (($ok | ForEach-Object { '{0} ({1}) tvdb {2}' -f $_.title, $_.year, $_.tvdbId }) -join '; ') + '. Agrega el anio al nombre, por ejemplo "Serie (2024) S01E01"' }
  }
  $parecidas = @($cand | Select-Object -First 3 | ForEach-Object { '{0} ({1}) tvdb {2}' -f $_.title, $_.year, $_.tvdbId }) -join ', '
  $top = @($cand) | Select-Object -First 1
  $sugerencia = $(if ($top) { ". Si es '$($top.title) ($($top.year))', junta los episodios en una carpeta '$titulo [tvdbid-$($top.tvdbId)]' y volve a moverla a input" } else { '' })
  @{ Ok = $false; Motivo = "no encontre en TVDB una serie '$titulo'$(if ($anio) { " de $anio" })$(if ($parecidas) { " (parecidas: $parecidas)" })$sugerencia" }
}

function Esperar-Comando([string]$app, $cmd, [int]$segundos = 900) {
  $limite = (Get-Date).AddSeconds($segundos)
  do {
    Start-Sleep -Seconds 2
    $c = Api $app "command/$($cmd.id)"
    if ($c.status -in 'completed', 'failed', 'aborted', 'cancelled', 'orphaned') { return $c }
  } while ((Get-Date) -lt $limite)
  $c
}

function Agregar-Pelicula($m) {
  $raiz = (ApiLista 'radarr' 'rootfolder') | Where-Object { $_.path.TrimEnd('\') -eq $cfg.RutaPeliculas.TrimEnd('\') } | Select-Object -First 1
  if (-not $raiz) { throw "Radarr no tiene la carpeta raiz $($cfg.RutaPeliculas)" }
  $m | Add-Member -NotePropertyName qualityProfileId -NotePropertyValue (Get-PerfilId 'radarr' $I.PerfilPeliculas) -Force
  $m | Add-Member -NotePropertyName rootFolderPath -NotePropertyValue $raiz.path -Force
  $m | Add-Member -NotePropertyName monitored -NotePropertyValue $false -Force
  $m | Add-Member -NotePropertyName minimumAvailability -NotePropertyValue 'released' -Force
  $m | Add-Member -NotePropertyName addOptions -NotePropertyValue ([ordered]@{ searchForMovie = $false; monitor = 'none' }) -Force
  $m.PSObject.Properties.Remove('folder')
  $nueva = Api 'radarr' 'movie' 'POST' $m
  Log "Radarr: agregada $($nueva.title) ($($nueva.year)) tmdb $($nueva.tmdbId), sin monitorear ni buscar"
  $nueva
}

function Agregar-Serie($s) {
  $raiz = (ApiLista 'sonarr' 'rootfolder') | Where-Object { $_.path.TrimEnd('\') -eq $cfg.RutaSeries.TrimEnd('\') } | Select-Object -First 1
  if (-not $raiz) { throw "Sonarr no tiene la carpeta raiz $($cfg.RutaSeries)" }
  $seguir = [bool]$I.SeguirSeriesNuevas
  $s | Add-Member -NotePropertyName qualityProfileId -NotePropertyValue (Get-PerfilId 'sonarr' $I.PerfilSeries) -Force
  $s | Add-Member -NotePropertyName languageProfileId -NotePropertyValue 1 -Force
  $s | Add-Member -NotePropertyName rootFolderPath -NotePropertyValue $raiz.path -Force
  $s | Add-Member -NotePropertyName seasonFolder -NotePropertyValue $true -Force
  $s | Add-Member -NotePropertyName monitored -NotePropertyValue $seguir -Force
  $s | Add-Member -NotePropertyName monitorNewItems -NotePropertyValue $(if ($seguir) { 'all' } else { 'none' }) -Force
  $s | Add-Member -NotePropertyName addOptions -NotePropertyValue ([ordered]@{ monitor = $(if ($seguir) { 'future' } else { 'none' })
      searchForMissingEpisodes = $false; searchForCutoffUnmetEpisodes = $false; ignoreEpisodesWithFiles = $false; ignoreEpisodesWithoutFiles = $false }) -Force
  $s.PSObject.Properties.Remove('folder')
  $nueva = Api 'sonarr' 'series' 'POST' $s
  Log "Sonarr: agregada $($nueva.title) ($($nueva.year)) tvdb $($nueva.tvdbId), $(if ($seguir) { 'siguiendo episodios futuros' } else { 'sin monitorear' }), sin buscar"
  # Sonarr baja la lista de episodios en segundo plano: se espera a que este
  $limite = (Get-Date).AddMinutes(3)
  do { Start-Sleep -Seconds 3; $eps = ApiLista 'sonarr' "episode?seriesId=$($nueva.id)" } while (-not $eps.Count -and (Get-Date) -lt $limite)
  if (-not $eps.Count) { throw "Sonarr agrego $($nueva.title) pero no bajo la lista de episodios" }
  $nueva
}

# ===================== Importar =====================
# Devuelve @{ Resultado; Detalle; Extra }
function Importar-Pelicula([string]$nombre, [string]$ruta, $video, [bool]$esCarpeta) {
  $b = Buscar-Pelicula $nombre $video $esCarpeta
  if (-not $b.Ok) { return @{ Resultado = 'revisar'; Detalle = $b.Motivo } }
  $m = $b.Movie
  $extra = @{ tipo = 'pelicula'; titulo = ('{0} ({1})' -f $m.title, $m.year) }
  if (-not $m.id) {
    if (-not [bool]$I.AgregarNuevos) { return @{ Resultado = 'revisar'; Detalle = "no esta en Radarr: agrega '$($m.title) ($($m.year))' (tmdb $($m.tmdbId)) y volve a moverla a input"; Extra = $extra } }
    $m = Agregar-Pelicula $m
    $extra.agregado = $true
  }
  else {
    $m = Api 'radarr' "movie/$($m.id)"
    if ($m.hasFile) {
      return @{ Resultado = 'revisar'; Extra = $extra
        Detalle = "ya esta en la biblioteca ($($m.movieFile.relativePath), $($m.movieFile.quality.quality.name)). No se reemplaza solo: si esta es mejor, importala a mano desde Radarr (Importacion manual)" }
    }
  }
  # OJO: con movieId Radarr lista los archivos de la BIBLIOTECA de esa pelicula; solo folder, y se controla que sea la misma
  $items = ApiLista 'radarr' "manualimport?folder=$(Q $video.Ruta)&filterExistingFiles=false"
  $it = $items | Where-Object { $_.path -eq $video.Ruta } | Select-Object -First 1
  if (-not $it) { return @{ Resultado = 'revisar'; Detalle = 'Radarr no reconocio el archivo como video importable'; Extra = $extra } }
  if (-not $it.movie -and $b.PorId) {
    # Radarr no reconoce el titulo, pero el [tmdbid]/[imdbid] del nombre dice que pelicula es. Radarr necesita leer
    # titulo y anio del nombre, asi que el video (y sus subtitulos) se renombra dentro de input: "Titulo (Anio) <nombre original>"
    $limpio = ('{0} ({1})' -f $m.title, $m.year) -replace '[\\/:*?"<>|]', ''
    $baseVieja = [IO.Path]::GetFileNameWithoutExtension($video.Nombre)
    $baseNueva = "$limpio $baseVieja"
    $dirVideo = Split-Path -Parent $video.Ruta
    foreach ($f in @(Get-ChildItem -LiteralPath $dirVideo -File | Where-Object { $_.FullName -eq $video.Ruta -or ($_.Extension.ToLowerInvariant() -in $ExtSub -and $_.Name.StartsWith($baseVieja + '.', [StringComparison]::OrdinalIgnoreCase)) })) {
      [IO.File]::Move($f.FullName, (Join-Path $dirVideo ($baseNueva + $f.Name.Substring($baseVieja.Length))))
    }
    $video.Ruta = Join-Path $dirVideo ($baseNueva + $video.Ext)
    $video.Nombre = Split-Path -Leaf $video.Ruta
    Log "Renombrado para Radarr: $baseVieja -> $baseNueva"
    $items = ApiLista 'radarr' "manualimport?folder=$(Q $video.Ruta)&filterExistingFiles=false"
    $it = $items | Where-Object { $_.path -eq $video.Ruta } | Select-Object -First 1
    if (-not $it -or -not $it.movie) { return @{ Resultado = 'revisar'; Detalle = "Radarr no acepto el archivo como $($m.title) ($($m.year)) ni renombrado"; Extra = $extra } }
  }
  if ($it.movie -and [int]$it.movie.id -ne [int]$m.id) { return @{ Resultado = 'revisar'; Detalle = "Radarr lo asocia a otra pelicula ($($it.movie.title) $($it.movie.year)) que la identificada ($($m.title) $($m.year))"; Extra = $extra } }
  $rech = @($it.rejections | ForEach-Object { $_.reason } | Where-Object { $_ })
  if ($rech.Count) { return @{ Resultado = 'revisar'; Detalle = 'Radarr lo rechazo: ' + ($rech -join '; '); Extra = $extra } }
  if ([int]$it.customFormatScore -le -5000) {
    return @{ Resultado = 'revisar'; Detalle = 'tiene un formato marcado como no deseado: ' + ((@($it.customFormats) | ForEach-Object { $_.name }) -join ', '); Extra = $extra }
  }
  $archivo = [ordered]@{ path = $it.path; movieId = $m.id; quality = $it.quality; languages = @($it.languages | ForEach-Object { $_ })
    releaseGroup = $it.releaseGroup; indexerFlags = [int]$it.indexerFlags; downloadId = '' }
  $cmd = Api 'radarr' 'command' 'POST' ([ordered]@{ name = 'ManualImport'; files = @($archivo); importMode = $ModoImport })
  $fin = Esperar-Comando 'radarr' $cmd
  $m2 = Api 'radarr' "movie/$($m.id)"
  if (-not $m2.hasFile) {
    return @{ Resultado = 'error'; Detalle = "Radarr no lo importo (comando $($fin.status) $($fin.result) $($fin.message)). Mira el log de Radarr."; Extra = $extra }
  }
  $extra.archivos = @([ordered]@{ origen = $video.Rel; destino = $m2.movieFile.path })
  @{ Resultado = 'importado'; Detalle = "-> $($m2.movieFile.path)"; Extra = $extra }
}

# Episodios de la serie que corresponden a un video, por el SxxEyy (o numero absoluto) de su nombre o de su carpeta
function Get-EpisodiosPorNumero($v, $todos) {
  foreach ($n in @([IO.Path]::GetFileNameWithoutExtension($v.Nombre), (Split-Path -Leaf (Split-Path -Parent $v.Ruta)))) {
    $pe = (Api 'sonarr' "parse?title=$(Q $n)").parsedEpisodeInfo
    if (-not $pe) { continue }
    $nums = @($pe.episodeNumbers | ForEach-Object { [int]$_ })
    if ($nums.Count -and $null -ne $pe.seasonNumber) {
      $r = @($todos | Where-Object { [int]$_.seasonNumber -eq [int]$pe.seasonNumber -and [int]$_.episodeNumber -in $nums })
      if ($r.Count -eq $nums.Count) { return , $r }
      return , @()
    }
    $abs = @($pe.absoluteEpisodeNumbers | ForEach-Object { [int]$_ })
    if ($abs.Count) {
      $r = @($todos | Where-Object { $_.absoluteEpisodeNumber -and [int]$_.absoluteEpisodeNumber -in $abs })
      if ($r.Count -eq $abs.Count) { return , $r }
      return , @()
    }
  }
  , @()
}

function Importar-Serie([string]$nombre, [string]$ruta, $videos, [bool]$esCarpeta) {
  $b = Buscar-Serie $nombre $videos $esCarpeta
  if (-not $b.Ok) { return @{ Resultado = 'revisar'; Detalle = $b.Motivo } }
  $s = $b.Series
  $extra = @{ tipo = 'serie'; titulo = ('{0} ({1})' -f $s.title, $s.year) }
  if ([int]$s.tvdbId -in $Protegidas) {
    return @{ Resultado = 'revisar'; Extra = $extra; Detalle = "$($s.title) esta en Ingesta.SeriesProtegidas (no se renombra ni organiza sola): importala a mano" }
  }
  if (-not $s.id) {
    if (-not [bool]$I.AgregarNuevos) { return @{ Resultado = 'revisar'; Detalle = "no esta en Sonarr: agrega '$($s.title) ($($s.year))' (tvdb $($s.tvdbId)) y volve a moverla a input"; Extra = $extra } }
    $s = Agregar-Serie $s
    $extra.agregado = $true
  }
  # OJO: con seriesId Sonarr lista los archivos de la BIBLIOTECA de esa serie; solo folder, y se controla que sea la misma
  $items = ApiLista 'sonarr' "manualimport?folder=$(Q $ruta)&filterExistingFiles=false"
  $porRuta = @{}
  foreach ($it in $items) { $porRuta[$it.path] = $it }
  $todos = $null
  $aImportar = @(); $problemas = @(); $episodios = @()
  foreach ($v in $videos) {
    $it = $porRuta[$v.Ruta]
    if (-not $it) { $problemas += "$($v.Nombre): Sonarr no lo reconocio como episodio"; continue }
    if (-not $it.series -and $b.PorId) {
      # Sonarr no reconoce el titulo, pero el [tvdbid] del nombre dice que serie es: se le indica la serie
      # y el episodio (por el SxxEyy del nombre) y Sonarr vuelve a evaluar el archivo con eso
      if ($null -eq $todos) { $todos = ApiLista 'sonarr' "episode?seriesId=$($s.id)" }
      $epsNum = @(Get-EpisodiosPorNumero $v $todos)
      if (-not $epsNum.Count) { $problemas += "$($v.Nombre): no pude saber que episodio es (o no existe en TVDB para $($s.title))"; continue }
      try {
        $re = Api 'sonarr' 'manualimport' 'POST' @([ordered]@{ id = $it.id; path = $it.path; seriesId = $s.id; seasonNumber = $epsNum[0].seasonNumber
            episodeIds = @($epsNum | ForEach-Object { [int]$_.id }); quality = $it.quality; languages = @($it.languages | ForEach-Object { $_ })
            releaseGroup = $it.releaseGroup; indexerFlags = [int]$it.indexerFlags; releaseType = $it.releaseType; downloadId = '' })
      }
      catch { $problemas += "$($v.Nombre): Sonarr no acepto asociarlo a $($s.title) ($($_.Exception.Message))"; continue }
      $it2 = @($re | ForEach-Object { $_ }) | Select-Object -First 1
      if ($it2) { $it = $it2 }
    }
    if (-not $it.series -or [int]$it.series.id -ne [int]$s.id) { $problemas += "$($v.Nombre): Sonarr no lo asocia a $($s.title)$(if ($it.series) { " sino a $($it.series.title)" })"; continue }
    $eps = @($it.episodes | ForEach-Object { $_ })
    $rech = @($it.rejections | ForEach-Object { $_.reason } | Where-Object { $_ })
    if (-not $eps.Count) { $problemas += "$($v.Nombre): no pude saber que episodio es"; continue }
    if ($rech.Count) { $problemas += "$($v.Nombre): Sonarr lo rechazo ($($rech -join '; '))"; continue }
    $conArchivo = @($eps | Where-Object { $_.hasFile })
    if ($conArchivo.Count) { $problemas += "$($v.Nombre): $(($conArchivo | ForEach-Object { 'S{0:00}E{1:00}' -f $_.seasonNumber, $_.episodeNumber }) -join ',') ya esta en la biblioteca (no se reemplaza solo)"; continue }
    if ([int]$it.customFormatScore -le -5000) { $problemas += "$($v.Nombre): formato no deseado ($((@($it.customFormats) | ForEach-Object { $_.name }) -join ', '))"; continue }
    $aImportar += [ordered]@{ path = $it.path; seriesId = $s.id; seasonNumber = $it.seasonNumber; episodeIds = @($eps | ForEach-Object { [int]$_.id })
      quality = $it.quality; languages = @($it.languages | ForEach-Object { $_ }); releaseGroup = $it.releaseGroup
      indexerFlags = [int]$it.indexerFlags; releaseType = $it.releaseType; downloadId = '' }
    $episodios += @($eps | ForEach-Object { [int]$_.id })
  }
  if (-not $aImportar.Count) { return @{ Resultado = 'revisar'; Detalle = ($problemas -join ' | '); Extra = $extra } }
  $cmd = Api 'sonarr' 'command' 'POST' ([ordered]@{ name = 'ManualImport'; files = $aImportar; importMode = $ModoImport })
  $fin = Esperar-Comando 'sonarr' $cmd
  $ok = @(); $fallados = @()
  foreach ($id in $episodios) {
    $e = Api 'sonarr' "episode/$id"
    $tag = 'S{0:00}E{1:00}' -f $e.seasonNumber, $e.episodeNumber
    if ($e.hasFile) { $ok += $tag } else { $fallados += $tag }
  }
  if (-not $ok.Count) { return @{ Resultado = 'error'; Detalle = "Sonarr no los importo (comando $($fin.status) $($fin.result) $($fin.message)). Mira el log de Sonarr."; Extra = $extra } }
  $extra.archivos = @($aImportar | ForEach-Object { [ordered]@{ origen = $_.path.Substring([Math]::Min($Entrada.Length + 1, $_.path.Length)); destino = '' } })
  $det = "importados $($ok -join ', ') en $($s.path)"
  if ($fallados.Count) { $problemas += "no se importaron $($fallados -join ', ')" }
  if ($problemas.Count) { return @{ Resultado = 'parcial'; Detalle = "$det. Pendiente: $($problemas -join ' | ')"; Extra = $extra } }
  @{ Resultado = 'importado'; Detalle = $det; Extra = $extra }
}

# ===================== Una entrada =====================
function Procesar-Entrada([string]$nombre) {
  $ruta = Join-Path $Entrada $nombre
  $esCarpeta = Test-Path -LiteralPath $ruta -PathType Container
  $lista = Get-Archivos $ruta

  # 1) Seguridad: enlaces, extensiones peligrosas y "videos" que no son videos
  if ($lista.Enlaces.Count) {
    $d = A-Revisar $ruta "contiene un enlace o junction ($($lista.Enlaces[0])): por seguridad no se sigue"
    Add-Resultado $nombre 'revisar' 'contiene un enlace o junction: no se sigue' @{ archivos = @([ordered]@{ origen = $nombre; destino = $d }) }
    return
  }
  $archivos = @($lista.Archivos | Where-Object { $_.Nombre.ToLowerInvariant() -notin $Ignorar })
  $carpetaQ = ''
  $amenazas = @()
  foreach ($a in $archivos) {
    $motivo = ''
    if ($a.Ext -in $ExtPeligrosa) { $motivo = "extension peligrosa $($a.Ext)" }
    elseif ($a.Ext -in $ExtVideo -or $a.Ext -in $ExtSub) {
      $c = Get-Contenido $a.Ruta
      if ($c -in 'ejecutable', 'comprimido', 'instalador', 'acceso-directo', 'script') { $motivo = "dice ser $($a.Ext) pero por dentro es un $c" }
    }
    if ($motivo) {
      $final = A-Cuarentena $nombre $a $motivo ([ref]$carpetaQ)
      $amenazas += [ordered]@{ archivo = $a.Rel; motivo = $motivo; destino = $final }
      Log "AMENAZA: $($a.Rel) ($motivo) -> $final" 'WARN'
    }
  }
  if ($amenazas.Count) {
    $resto = ''
    if (Test-Path -LiteralPath $ruta) {
      $resto = A-Revisar $ruta "venia junto con $($amenazas.Count) archivo(s) peligroso(s) que quedaron en $carpetaQ. Probablemente es un release falso: revisalo antes de importarlo"
    }
    Add-Resultado $nombre 'cuarentena' ("{0} archivo(s) peligroso(s) en cuarentena: {1}{2}" -f $amenazas.Count, (($amenazas | ForEach-Object { "$($_.archivo) ($($_.motivo))" }) -join '; '), $(if ($resto) { '. El resto quedo en _revisar' } else { '' })) `
      @{ amenaza = $true; archivos = @($amenazas) }
    return
  }

  # 2) Que hay para importar
  $videos = @($archivos | Where-Object { $_.Ext -in $ExtVideo -and -not (Es-Extra $_) })
  $raros = @($archivos | Where-Object { $_.Ext -notin $ExtVideo -and $_.Ext -notin $ExtSub -and $_.Ext -notin $ExtSobrante } | ForEach-Object { $(if ($_.Ext) { $_.Ext } else { '(sin extension)' }) } | Select-Object -Unique)
  if ($raros.Count) {
    $d = A-Revisar $ruta "trae archivos de un tipo que la ingesta no maneja: $($raros -join ', ')"
    Add-Resultado $nombre 'revisar' "tipos de archivo no manejados: $($raros -join ', ')" @{ archivos = @([ordered]@{ origen = $nombre; destino = $d }) }
    return
  }
  if (-not $videos.Count) {
    $d = A-Revisar $ruta 'no hay ningun video (mkv, mp4, avi, m4v, ts) para importar'
    Add-Resultado $nombre 'revisar' 'no hay videos para importar' @{ archivos = @([ordered]@{ origen = $nombre; destino = $d }) }
    return
  }
  foreach ($v in $videos) {
    $c = Get-Contenido $v.Ruta
    $motivo = ''
    if ($c -ne 'video') { $motivo = "$($v.Rel) no parece un video (contenido $c)" }
    elseif ($v.Tam -lt ($MinMB * 1MB)) { $motivo = "$($v.Rel) pesa $([Math]::Round($v.Tam / 1MB, 1)) MB: muy chico para ser una pelicula o episodio" }
    if ($motivo) {
      $d = A-Revisar $ruta $motivo
      Add-Resultado $nombre 'revisar' $motivo @{ archivos = @([ordered]@{ origen = $nombre; destino = $d }) }
      return
    }
  }

  # 3) Pelicula o serie
  $tipos = @($videos | ForEach-Object { if (Parece-Episodio $nombre $_) { 'serie' } else { 'pelicula' } } | Select-Object -Unique)
  if ($tipos.Count -gt 1) { $r = @{ Resultado = 'revisar'; Detalle = 'mezcla peliculas y episodios en la misma entrada' } }
  elseif ($tipos[0] -eq 'serie') { $r = Importar-Serie $nombre $ruta $videos $esCarpeta }
  elseif ($videos.Count -gt 1) {
    $r = @{ Resultado = 'revisar'; Detalle = "hay $($videos.Count) videos y no parecen episodios: si es una pelicula en partes o varias peliculas, separalas o importalas a mano" }
  }
  else { $r = Importar-Pelicula $nombre $ruta $videos[0] $esCarpeta }

  # 4) Lo que queda de la entrada
  $extra = $(if ($r.Extra) { $r.Extra } else { @{} })
  $quedo = ''
  if ($r.Resultado -in 'importado') {
    if (Test-Path -LiteralPath $ruta) { $quedo = A-Importado $ruta }
    $r.Detalle += $(if ($quedo) { ". Lo que sobro quedo en $quedo" } else { '' })
  }
  elseif ($r.Resultado -in 'parcial', 'revisar', 'error') {
    if (Test-Path -LiteralPath $ruta) { $quedo = A-Revisar $ruta $r.Detalle }
  }
  if ($quedo) { $extra.quedo = $quedo }
  Add-Resultado $nombre $r.Resultado $r.Detalle $extra
}

# Archivos sueltos en input: el video y sus subtitulos ("Peli.mkv" + "Peli.es.srt") se juntan en una carpeta propia
function Agrupar-Sueltos($items) {
  $sueltos = @($items | Where-Object { -not $_.PSIsContainer -and $_.Extension.ToLowerInvariant() -in $ExtVideo })
  foreach ($v in $sueltos) {
    $base = [IO.Path]::GetFileNameWithoutExtension($v.Name)
    $dir = Get-Libre $Entrada $base
    New-Item -ItemType Directory -Path $dir | Out-Null
    [IO.File]::Move($v.FullName, (Join-Path $dir $v.Name))
    foreach ($s in @($items | Where-Object { -not $_.PSIsContainer -and $_.FullName -ne $v.FullName -and $_.Name.StartsWith($base + '.', [StringComparison]::OrdinalIgnoreCase) -and $_.Extension.ToLowerInvariant() -in $ExtSub })) {
      if (Test-Path -LiteralPath $s.FullName) { [IO.File]::Move($s.FullName, (Join-Path $dir $s.Name)) }
    }
    Log "Archivo suelto $($v.Name): lo junte con sus subtitulos en $(Split-Path -Leaf $dir)"
  }
  $sueltos.Count
}

# ===================== Barrido =====================
$Vistos = @{}       # entrada -> @{ Firma; Desde; Primero; Estado; Detalle; Reintento }

function Get-Firma([string]$ruta) {
  $l = Get-Archivos $ruta
  $tam = 0; $max = [datetime]::MinValue; $temp = $false
  foreach ($a in $l.Archivos) { $tam += $a.Tam; if ($a.Fecha -gt $max) { $max = $a.Fecha }; if ($a.Ext -in $ExtTemporal) { $temp = $true } }
  [pscustomobject]@{ Texto = "$($l.Archivos.Count)|$tam|$($max.Ticks)|$($l.Enlaces.Count)"; Temporal = $temp; Lista = $l }
}

function Barrer {
  foreach ($d in $DirCuarentena, $DirRevisar, $DirImportado) { if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null } }
  $items = @(Get-ChildItem -LiteralPath $Entrada -Force | Where-Object { $_.Name -notin $Propias -and $_.Name.ToLowerInvariant() -notin $Ignorar })
  # Los sueltos se agrupan recien cuando dejaron de cambiar (si no, se mueve algo que se esta copiando)
  $sueltosQuietos = @($items | Where-Object { -not $_.PSIsContainer -and $_.Extension.ToLowerInvariant() -in $ExtVideo -and $Vistos[$_.Name] -and
      ((Get-Date) - $Vistos[$_.Name].Desde).TotalSeconds -ge $Espera -and $Vistos[$_.Name].Firma -eq (Get-Firma $_.FullName).Texto -and -not (Test-Bloqueado $_.FullName) })
  if ($sueltosQuietos.Count) {
    foreach ($v in $sueltosQuietos) { $Vistos.Remove($v.Name) }
    [void](Agrupar-Sueltos @($items | Where-Object { $_.PSIsContainer -or $sueltosQuietos.FullName -contains $_.FullName -or $_.Extension.ToLowerInvariant() -in $ExtSub }))
    $items = @(Get-ChildItem -LiteralPath $Entrada -Force | Where-Object { $_.Name -notin $Propias -and $_.Name.ToLowerInvariant() -notin $Ignorar })
  }
  $nombres = @($items | ForEach-Object { $_.Name })
  foreach ($k in @($Vistos.Keys)) { if ($k -notin $nombres) { $Vistos.Remove($k) } }   # lo sacaron a mano

  foreach ($it in $items) {
    $n = $it.Name
    try {
      $f = Get-Firma $it.FullName
      $ahora = Get-Date
      $v = $Vistos[$n]
      if (-not $v -or $v.Firma -ne $f.Texto) {
        $Vistos[$n] = @{ Firma = $f.Texto; Desde = $ahora; Primero = $(if ($v) { $v.Primero } else { $ahora }); Estado = 'esperando'; Detalle = 'esperando que termine de copiarse'; Reintento = $(if ($v) { $v.Reintento } else { $null }) }
        continue
      }
      if ($f.Temporal) { $v.Estado = 'esperando'; $v.Detalle = 'tiene archivos a medio bajar (.!qB, .part...)'; continue }
      if (($ahora - $v.Desde).TotalSeconds -lt $Espera) { continue }
      if ($v.Reintento -and $ahora -lt $v.Reintento) { continue }
      # Archivo suelto de video: se agrupa en el proximo barrido (arriba)
      if (-not $it.PSIsContainer -and $it.Extension.ToLowerInvariant() -in $ExtVideo) { continue }
      # Un subtitulo suelto espera un poco a su video
      if (-not $it.PSIsContainer -and $it.Extension.ToLowerInvariant() -in $ExtSub -and ($ahora - $v.Desde).TotalSeconds -lt ($Espera * 3)) { $v.Detalle = 'subtitulo suelto: esperando su video'; continue }
      $bloq = @($f.Lista.Archivos | Where-Object { ($_.Ext -in $ExtVideo -or $_.Ext -in $ExtSub) -and (Test-Bloqueado $_.Ruta) })
      if ($bloq.Count) { $v.Estado = 'esperando'; $v.Detalle = "$($bloq[0].Nombre) esta en uso (copia en curso)"; $v.Desde = $ahora; continue }
      $v.Estado = 'procesando'; $v.Detalle = ''
      Guardar-Estado
      Log "Procesando: $n"
      Procesar-Entrada $n
      $Vistos.Remove($n)
    }
    catch {
      $msg = $_.Exception.Message
      Log "Error con $n`: $msg" 'ERROR'
      if ($Vistos[$n]) { $Vistos[$n].Estado = 'reintentando'; $Vistos[$n].Detalle = "error: $msg (reintenta en 5 minutos)"; $Vistos[$n].Reintento = (Get-Date).AddMinutes(5) }
      $Estado.ok = $false; $Estado.error = "$n`: $msg"
    }
  }
  $Estado.ultimoBarrido = (Get-Date).ToString('s')
}

# ===================== Principal =====================
$mutex = $null
try {
  $creado = $false
  try { $mutex = New-Object Threading.Mutex($true, 'Global\MediaStack-Ingesta', [ref]$creado) } catch { $mutex = New-Object Threading.Mutex($true, 'MediaStack-Ingesta', [ref]$creado) }
  if (-not $creado) { Log 'Ya hay otra ingesta corriendo: salgo' 'WARN'; return }

  if (-not (Test-Path -LiteralPath $Entrada)) { New-Item -ItemType Directory -Force -Path $Entrada | Out-Null }
  foreach ($dest in $cfg.RutaPeliculas, $cfg.RutaSeries) {
    if ([IO.Path]::GetPathRoot($dest) -ne [IO.Path]::GetPathRoot($Entrada)) { throw "La carpeta de ingesta ($Entrada) tiene que estar en el mismo disco que $dest" }
  }
  Log "Ingesta iniciada como $($Estado.servicio.cuenta): $Entrada (modo $($I.Modo), espera $Espera s, barrido $Barrido s)"

  $fsw = New-Object IO.FileSystemWatcher($Entrada)
  $fsw.IncludeSubdirectories = $true
  $fsw.InternalBufferSize = 65536
  $fsw.NotifyFilter = [IO.NotifyFilters]'FileName, DirectoryName, Size, LastWrite'
  foreach ($ev in 'Created', 'Changed', 'Renamed', 'Deleted') { Register-ObjectEvent -InputObject $fsw -EventName $ev -SourceIdentifier "ingesta.$ev" | Out-Null }
  $fsw.EnableRaisingEvents = $true

  $vueltas = 0
  while ($true) {
    $Estado.ok = $true; $Estado.error = ''
    try { Barrer } catch { Log "Error en el barrido: $($_.Exception.Message)" 'ERROR'; $Estado.ok = $false; $Estado.error = $_.Exception.Message }
    # Con algo esperando se vuelve a mirar seguido; si no, hasta que haya un cambio o pase el barrido periodico
    $pausa = $(if ($Vistos.Count) { [Math]::Max(5, [Math]::Min(15, $Espera)) } else { $Barrido })
    $Estado.proximoBarrido = (Get-Date).AddSeconds($pausa).ToString('s')
    Guardar-Estado
    # -UnaVez: barre hasta que no quede nada esperando (como mucho 30 vueltas) y sale
    if ($UnaVez -and (-not $Vistos.Count -or ++$vueltas -ge 30)) { break }
    $e = Wait-Event -Timeout $pausa
    if ($e) {
      Start-Sleep -Seconds 3
      Get-Event | Remove-Event
    }
  }
}
catch {
  Log "La ingesta se detuvo: $($_.Exception.Message) $($_.ScriptStackTrace -replace '\s+', ' ')" 'ERROR'
  $Estado.ok = $false; $Estado.error = $_.Exception.Message
  try { Guardar-Estado } catch { }
  exit 1
}
finally {
  if ($mutex) { try { $mutex.ReleaseMutex() } catch { }; $mutex.Dispose() }
}
