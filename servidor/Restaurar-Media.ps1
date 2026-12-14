<#
  Restaurar-Media.ps1 - Trae un respaldo (Respaldo-Media.ps1 o docker/respaldo.sh) y restaura cada app.
  Sirve para volver atras en esta PC o para migrar a otra PC recien instalada con Instalar.bat.
  Lo abre Restaurar-Media.bat (pide administrador) y la fase "Restaurar" del instalador.

    1. De donde: un destino de config.local.json (si esta PC ya tenia el respaldo configurado) o uno nuevo:
       Google Drive, OneDrive o una carpeta. Drive y OneDrive se autorizan en TU navegador; la passphrase la
       escribis vos. Con -Carpeta usa un respaldo ya bajado y descifrado.
    2. Baja la fecha elegida (por defecto la ultima), la descifra y la verifica.
    3. Restaura, con cada app detenida:
         Radarr, Sonarr, Prowlarr  base y clave de API del respaldo; la red (puerto, direccion) queda la de aca
         Bazarr                    base y configuracion; la red queda la de aca
         Jellyfin                  backup propio (usuarios, lo visto, claves; con "datos", tambien la metadata).
                                   Si cambian las rutas o el sistema (Windows -> Docker), se reescriben adentro
         Seerr                     base y settings.json, apuntando a las apps de aca
         Esta instalacion          secretos\ y las secciones Respaldo, Reporte, Espacio e Ingesta de config.local.json
    4. Re-apunta lo que cambio: carpetas raiz y rutas de peliculas y series (sin mover archivos), qBittorrent,
       Prowlarr -> Radarr/Sonarr. Y muestra cuantas peliculas, series, indexadores, usuarios y pedidos quedaron.

  -Desde <destino>      nombre de un destino de config.local.json (sin preguntar)
  -Carpeta <ruta>       respaldo ya descifrado (la carpeta aaaa-mm-dd)
  -Fecha aaaa-mm-dd     otra fecha que la ultima
  -SoloBajar            baja y descifra en -Bajar (por defecto C:\ProgramData\MediaStack\respaldo\restaurar) y termina
  -Apps radarr,...      solo esas (radarr, sonarr, prowlarr, bazarr, jellyfin, seerr, instalacion)
  -Prueba               SIMULACRO: restaura en contenedores Docker aparte (puertos 1xxxx, nombres mstest-*), sin
                        tocar el servidor; cuenta lo restaurado y los borra al final (-Conservar los deja)
  -Si                   no pide confirmacion
#>
param(
  [string]$Desde,
  [string]$Carpeta,
  [string]$Fecha,
  [switch]$SoloBajar,
  [Alias('A')][string]$Bajar = 'C:\ProgramData\MediaStack\respaldo\restaurar',
  [string[]]$Apps = @('prowlarr', 'radarr', 'sonarr', 'bazarr', 'jellyfin', 'seerr', 'instalacion'),
  [switch]$Prueba,
  [switch]$Conservar,
  [switch]$Si
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'Config-Media.ps1'); $cfg = Get-ConfigMedia
. (Join-Path $PSScriptRoot 'Respaldo-Lib.ps1')
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$Apps = @($Apps | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
$esAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $esAdmin -and -not ($Prueba -and $Carpeta)) { throw 'Hay que ejecutarlo como administrador (usa Restaurar-Media.bat).' }

function Titulo([string]$t) { Write-Host ''; Write-Host "== $t" -ForegroundColor Cyan }
function Bien([string]$t) { Write-Host "  [OK] $t" -ForegroundColor Green }
function Ojo([string]$t) { Write-Host "  [!] $t" -ForegroundColor Yellow; $script:Avisos.Add($t) }
function Preguntar([string]$texto, [string]$pred) {
  $r = Read-Host $(if ($pred) { "  $texto [$pred]" } else { "  $texto" })
  if ("$r".Trim()) { "$r".Trim() } else { $pred }
}
function Preguntar-SiNo([string]$texto, [bool]$pred = $true) {
  if ($Si) { return $true }
  $r = Read-Host ("  $texto " + $(if ($pred) { '[SI/no]' } else { '[si/NO]' }))
  if (-not "$r".Trim()) { return $pred }
  ("$r".Trim().Normalize('FormD') -replace '\p{Mn}', '').ToUpper() -in 'SI', 'S'
}
function Get-Plano([Security.SecureString]$s) {
  $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
  try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}
$script:Avisos = New-Object System.Collections.Generic.List[string]
$docker = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
if (-not (Test-Path -LiteralPath $docker)) { $docker = (Get-Command docker -ErrorAction SilentlyContinue).Source }
function Invoke-Docker {
  $ErrorActionPreference = 'Continue'
  $o = & $docker @args 2>&1
  $script:CodigoDocker = $LASTEXITCODE
  @($o | ForEach-Object { "$_" })
}

function Wait-UrlSimple([string]$url, [int]$seg = 120) {
  $fin = (Get-Date).AddSeconds($seg)
  while ((Get-Date) -lt $fin) {
    try { $null = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 5; return $true } catch { if ($_.Exception.Response) { return $true } }
    Start-Sleep -Seconds 3
  }
  $false
}
# ===================== 1 y 2: traer el respaldo =====================
New-Item -ItemType Directory -Force -Path $Bajar | Out-Null
if ($esAdmin -and $Bajar -like "$($script:DirRespaldo)*") {
  Initialize-DirRespaldo
  # Docker Desktop lee las carpetas que se montan (-v) con el usuario SIN elevar, que no entra a respaldo\
  # (solo SYSTEM y Administradores elevados). Esta subcarpeta la abre tambien quien restaura.
  Set-AclPrivada $Bajar -ConUsuarioActual
}

function Get-RespaldoRemoto {
  $conf = $script:RcloneConf; $clave = $null; $temporal = $false; $remoto = $null
  $destinos = @(); if (Test-Path -LiteralPath $script:ClaveConf) { try { $destinos = @(Get-DestinosRespaldo $cfg) } catch { } }
  if ($Desde) {
    $d = $destinos | Where-Object Nombre -eq $Desde | Select-Object -First 1
    if (-not $d) { throw "No hay un destino '$Desde' configurado en esta PC" }
    $remoto = Get-RemotoDatos $d
  }
  elseif ($destinos) {
    Titulo 'De donde restaurar'
    $i = 0; foreach ($d in $destinos) { $i++; Write-Host "  $i. $($d.Nombre) ($($d.Tipo) $($d.Ruta))" }
    Write-Host "  $($i + 1). otro (una cuenta o carpeta que esta PC no tiene configurada)"
    $n = [int](Preguntar 'Cual' '1')
    if ($n -ge 1 -and $n -le $destinos.Count) { $remoto = Get-RemotoDatos $destinos[$n - 1] }
  }
  if (-not $remoto) {
    # PC nueva: configuracion de rclone temporal, cifrada con una clave al azar que no se guarda
    Titulo 'Conectar con el respaldo'
    $null = Install-Rclone
    $temporal = $true
    $conf = Join-Path $Bajar 'rclone-temporal.conf'
    $bytes = New-Object byte[] 32; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes); $clave = [Convert]::ToBase64String($bytes)
    Set-Content -LiteralPath $conf -Value '' -Encoding ASCII
    $env:MS_CLAVE_TMP = $clave
    try { $null = & (Get-Rclone) --config $conf config encryption set --password-command 'powershell -NoProfile -Command [Environment]::GetEnvironmentVariable(''MS_CLAVE_TMP'')' 2>&1 }
    finally { Remove-Item Env:\MS_CLAVE_TMP -ErrorAction SilentlyContinue }
    do { $tipo = (Preguntar 'Donde esta: gdrive, onedrive o carpeta' 'gdrive').ToLower() } while ($tipo -notin 'gdrive', 'onedrive', 'carpeta')
    if ($tipo -eq 'carpeta') {
      $ruta = Preguntar 'Carpeta del respaldo (la que tiene LEEME.txt)' ''
      $cifrado = Test-Path -LiteralPath (Join-Path $ruta 'cifrado')
      $base = $(if ($cifrado) { Join-Path $ruta 'cifrado' } else { $ruta })
    }
    else {
      $ruta = Preguntar "Carpeta en $(if ($tipo -eq 'gdrive') { 'Google Drive' } else { 'OneDrive' })" 'MediaStack-Respaldo'
      Write-Host '  Se abre el navegador: inicia sesion vos y autoriza a rclone.' -ForegroundColor Yellow
      # Drive: solo lectura de todo el Drive. Con drive.file solo se ve lo que subio el mismo Client ID, y en una PC
      # nueva puede no ser el mismo; para bajar alcanza con leer.
      $extra = @()
      if ($tipo -eq 'gdrive') {
        $extra = @('scope=drive.readonly')
        Write-Host '  Si Google bloquea el acceso con "rate_limit_exceeded", usa tu propio Client ID (docs\RESPALDO.md).'
        do { $cid = Preguntar 'Client ID propio (Enter = el compartido de rclone)' '' } while ($cid -and $cid -notmatch '^[\w-]+\.apps\.googleusercontent\.com$')
        if ($cid) {
          do { $sec = Get-Plano (Read-Host '  Client secret' -AsSecureString) } while (-not $sec.Trim())
          $extra += @("client_id=$cid", "client_secret=$($sec.Trim())")
          $sec = $null
        }
      }
      $r = Invoke-Rclone -Argumentos (@('config', 'create', 'origen', $(if ($tipo -eq 'gdrive') { 'drive' } else { 'onedrive' })) + $extra) -Interactivo -CapturarSalida -Conf $conf -ClaveConf $clave
      if ($r.Codigo -ne 0) { throw 'No se pudo autorizar la cuenta' }
      $cifrado = $true; $base = "origen:$ruta/cifrado"
    }
    if ($cifrado) {
      $pass = Get-Plano (Read-Host '  Passphrase del respaldo' -AsSecureString)
      $psi = New-Object Diagnostics.ProcessStartInfo (Get-Rclone)
      $psi.Arguments = 'obscure -'; $psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.CreateNoWindow = $true
      $p = [Diagnostics.Process]::Start($psi); $p.StandardInput.WriteLine($pass); $p.StandardInput.Close()
      $ob = $p.StandardOutput.ReadToEnd().Trim(); $p.WaitForExit(); $pass = $null
      $null = Invoke-RcloneOk -Argumentos @('config', 'create', 'respaldo', 'crypt', "remote=$base", "password=$ob", 'filename_encryption=standard',
        'directory_name_encryption=true', '--non-interactive', '--no-obscure') -Conf $conf -ClaveConf $clave
      $remoto = 'respaldo:'
    }
    else { $remoto = $base }
  }
  try {
    $fechas = @(Get-FechasRespaldo $remoto -Conf $conf -ClaveConf $clave)
    if (-not $fechas) { throw "No hay respaldos en $remoto (si es cifrado: passphrase equivocada?)" }
    $f = $(if ($Fecha) { $Fecha } else { $fechas[0] })
    if ($fechas -notcontains $f) { throw "No hay respaldo del $f (hay: $($fechas -join ', '))" }
    Write-Host "  Respaldos: $($fechas -join ', ')"
    $local = Join-Path $Bajar $f
    Write-Host "  Bajando $f..."
    $null = Invoke-RcloneOk -Argumentos @('copy', (Join-Remoto $remoto $f), $local, '--exclude', 'biblioteca/**', '--stats=0') -Conf $conf -ClaveConf $clave
    $null = Invoke-RcloneOk -Argumentos @('check', (Join-Remoto $remoto $f), $local, '--exclude', 'biblioteca/**', '--one-way', '--download') -Conf $conf -ClaveConf $clave
    Bien "Bajado, descifrado y verificado en $local"
    $local
  }
  finally { if ($temporal) { Remove-Item -LiteralPath $conf -Force -ErrorAction SilentlyContinue } }
}

if ($Carpeta) { $origen = (Resolve-Path -LiteralPath $Carpeta).Path }
else { $origen = Get-RespaldoRemoto }
$manif = Get-Content -LiteralPath (Join-Path $origen 'manifiesto.json') -Raw -Encoding UTF8 | ConvertFrom-Json
Titulo "Respaldo del $($manif.Fecha) ($($manif.Plataforma), alcance $($manif.Alcance))"
foreach ($p in $manif.Partes) { Write-Host ('  {0,-22} {1}  {2}' -f $p.Que, $(if ($p.Ok) { 'OK   ' } else { 'FALLA' }), $p.Detalle) }
if ($SoloBajar) { Write-Host "  Quedo en $origen (adentro hay claves: borralo cuando termines)"; return }

# ===================== Objetivo: esta instalacion o un simulacro en Docker =====================
$PuertoInterno = @{ radarr = 7878; sonarr = 8989; prowlarr = 9696; bazarr = 6767; jellyfin = 8096; seerr = 5055 }
$Version = @{ radarr = 'v3'; sonarr = 'v3'; prowlarr = 'v1' }
$Db = @{ radarr = 'radarr.db'; sonarr = 'sonarr.db'; prowlarr = 'prowlarr.db' }

if ($Prueba) {
  if (-not $docker) { throw 'El simulacro necesita Docker' }
  # Cada app en la version que hizo el respaldo: una version mas vieja no abre la base de una mas nueva (Bazarr
  # 1.6.2 con un respaldo de 1.6.3 se reinicia sin parar). Si esa etiqueta no esta en el registro, la ultima.
  function Get-ImagenPrueba([string]$repo, [string[]]$tags) {
    foreach ($t in $tags) { if ($t) { $null = Invoke-Docker manifest inspect "$($repo):$t"; if (-not $script:CodigoDocker) { return "$($repo):$t" } } }
    "$($repo):latest"
  }
  $Imagen = @{ seerr = $cfg.Seerr.Imagen }
  foreach ($app in 'radarr', 'sonarr', 'prowlarr', 'bazarr') {
    $z = Get-ChildItem -LiteralPath $origen -Filter "$app-*.zip" | Sort-Object Name -Descending | Select-Object -First 1
    $v = $(if ($z -and $z.Name -match '_v(\d+\.\d+\.\d+)') { $Matches[1] } else { $null })
    $Imagen[$app] = Get-ImagenPrueba "lscr.io/linuxserver/$app" @($v)
  }
  $vJ = $null
  $zJ = Get-ChildItem -LiteralPath $origen -Filter 'jellyfin-*.zip' | Sort-Object Name -Descending | Select-Object -First 1
  if ($zJ) {
    $z = [IO.Compression.ZipFile]::OpenRead($zJ.FullName)
    try {
      $e = $z.Entries | Where-Object FullName -eq 'manifest.json' | Select-Object -First 1
      if ($e) { $sr = New-Object IO.StreamReader($e.Open()); try { $vJ = [string]($sr.ReadToEnd() | ConvertFrom-Json).ServerVersion } finally { $sr.Dispose() } }
    }
    finally { $z.Dispose() }
  }
  $tJ = @(); if ($vJ -match '^(\d+)\.(\d+)\.(\d+)') { $tJ = @("$($Matches[1]).$($Matches[2]).$($Matches[3])", "$($Matches[1]).$($Matches[2])") }
  $Imagen.jellyfin = Get-ImagenPrueba 'jellyfin/jellyfin' $tJ
  Write-Host "  Imagenes: $((('radarr', 'sonarr', 'prowlarr', 'bazarr', 'jellyfin') | ForEach-Object { $Imagen[$_] -replace '^.*/' }) -join ', ')"
  $PuertoPrueba = @{ radarr = 17878; sonarr = 18989; prowlarr = 19696; bazarr = 16767; jellyfin = 18096; seerr = 15055 }
  $obj = [pscustomobject]@{
    Tipo = 'docker'; Plataforma = 'linux'
    Rutas = [pscustomobject]@{ Peliculas = '/data/Movies'; Series = '/data/Shows'; Descargas = '/data/Descargas' }
    JellyfinDatos = '/config'; JellyfinCache = '/cache'
    Qbit = @{ Host = 'mstest-qbittorrent'; Puerto = 8080 }
  }
  function Get-NombreApp([string]$app) { "mstest-$app" }
  function Get-HostVisto([string]$app, [string]$desde) { "mstest-$app" }      # como ve una app a otra
  function Get-PuertoVisto([string]$app) { $PuertoInterno[$app] }
  Titulo 'Simulacro: contenedores aparte (mstest-*), red mstest, puertos 1xxxx en 127.0.0.1'
  $null = Invoke-Docker network create mstest
  $null = Invoke-Docker volume create mstest-datos
  $null = Invoke-Docker run --rm -v mstest-datos:/data alpine:3.20 sh -c 'mkdir -p /data/Movies /data/Shows /data/Descargas && chown -R 1000:1000 /data'
  foreach ($app in 'radarr', 'sonarr', 'prowlarr', 'bazarr', 'seerr') {
    $n = Get-NombreApp $app
    if (Invoke-Docker ps -a -q -f "name=^$n$") { continue }
    $vol = $(if ($app -eq 'seerr') { "mstest-$($app):/app/config" } else { "mstest-$($app):/config" })
    $extra = @(); if ($app -in 'radarr', 'sonarr', 'bazarr') { $extra = @('-v', 'mstest-datos:/data') }
    $o = Invoke-Docker run -d --name $n --network mstest -p "127.0.0.1:$($PuertoPrueba[$app]):$($PuertoInterno[$app])" -e PUID=1000 -e PGID=1000 -e TZ=$($cfg.ZonaHoraria) -v $vol @extra $Imagen[$app]
    if ($script:CodigoDocker) { throw "No pude crear $($n): $($o -join ' ')" }
  }
  Bien 'Contenedores de prueba creados'
}
else {
  $P = $cfg.Puertos
  $obj = [pscustomobject]@{
    Tipo = 'windows'; Plataforma = 'windows'
    Rutas = [pscustomobject]@{ Peliculas = $cfg.RutaPeliculas; Series = $cfg.RutaSeries; Descargas = $cfg.RutaDescargas }
    JellyfinDatos = 'C:\ProgramData\Jellyfin\Server'; JellyfinCache = 'C:\ProgramData\Jellyfin\Server\cache'
    Qbit = @{ Host = '127.0.0.1'; Puerto = $P.qBittorrent }
  }
  $Servicio = @{ radarr = 'Radarr'; sonarr = 'Sonarr'; prowlarr = 'Prowlarr'; bazarr = 'Bazarr'; jellyfin = 'JellyfinServer' }
  $DirApp = @{ radarr = 'C:\ProgramData\Radarr'; sonarr = 'C:\ProgramData\Sonarr'; prowlarr = 'C:\ProgramData\Prowlarr'; bazarr = 'C:\ProgramData\Bazarr' }
  function Get-NombreApp([string]$app) { $(if ($app -eq 'seerr') { $cfg.Seerr.Contenedor } else { $Servicio[$app] }) }
  # Seerr corre en Docker Desktop: ve a las apps de Windows por host.docker.internal
  function Get-HostVisto([string]$app, [string]$desde) { $(if ($desde -eq 'seerr') { 'host.docker.internal' } elseif ($desde -eq 'prowlarr') { 'localhost' } else { '127.0.0.1' }) }
  function Get-PuertoVisto([string]$app) { $cfg.Puertos.((Get-Culture).TextInfo.ToTitleCase($app)) }
  Titulo "Restaurar en ESTA PC ($($cfg.Raiz))"
  Write-Host '  Se reemplaza lo que hay en: ' -NoNewline; Write-Host ($Apps -join ', ') -ForegroundColor Yellow
  if (-not (Preguntar-SiNo 'Seguro? (lo actual se guarda antes en C:\ProgramData\MediaStack\respaldo\antes-de-restaurar)' $false)) { throw 'Cancelado' }
}
function Get-UrlApp2([string]$app) { $(if ($Prueba) { "http://127.0.0.1:$($PuertoPrueba[$app])" } else { "http://127.0.0.1:$((Get-PuertoVisto $app))" }) }
# Simulacro: que arranquen una vez (crean su configuracion de fabrica) antes de restaurar encima
if ($Prueba) { foreach ($app in 'radarr', 'sonarr', 'prowlarr', 'bazarr', 'seerr') { $null = Wait-UrlSimple (Get-UrlApp2 $app) 180 }; Start-Sleep -Seconds 10 }

function Stop-App([string]$app) {
  if ($obj.Tipo -eq 'docker' -or $app -eq 'seerr') { $null = Invoke-Docker stop -t 30 (Get-NombreApp $app); return }
  Stop-Service -Name $Servicio[$app] -Force
  (Get-Service -Name $Servicio[$app]).WaitForStatus('Stopped', [TimeSpan]::FromSeconds(60))
}
function Start-App([string]$app) {
  if ($obj.Tipo -eq 'docker' -or $app -eq 'seerr') { $null = Invoke-Docker start (Get-NombreApp $app); return }
  Start-Service -Name $Servicio[$app]
}

# Archivos de la app: en Windows, su carpeta; en Docker, por un contenedor auxiliar con el volumen montado
$tmpObj = Join-Path $Bajar 'objetivo'
function Read-ArchivoApp([string]$app, [string]$rel) {
  if ($obj.Tipo -eq 'windows') { $f = Join-Path $DirApp[$app] $rel; if (Test-Path -LiteralPath $f) { return [IO.File]::ReadAllText($f) } else { return $null } }
  $dst = Join-Path $tmpObj "$app-$(Split-Path $rel -Leaf)"
  New-Item -ItemType Directory -Force -Path $tmpObj | Out-Null
  $null = Invoke-Docker cp "$(Get-NombreApp $app):/config/$($rel -replace '\\','/')" $dst
  if ($script:CodigoDocker -or -not (Test-Path -LiteralPath $dst)) { return $null }
  [IO.File]::ReadAllText($dst)
}
# Pone los archivos de $origenDir (rutas relativas) en la app y borra antes los -wal/-shm de sus bases
function Write-ArchivosApp([string]$app, [string]$origenDir, [string[]]$rels) {
  if ($obj.Tipo -eq 'windows') {
    foreach ($rel in $rels) {
      $dst = Join-Path $DirApp[$app] $rel
      if ($rel -like '*.db') { Remove-Item -LiteralPath "$dst-wal", "$dst-shm" -Force -ErrorAction SilentlyContinue }
      New-Item -ItemType Directory -Force -Path (Split-Path $dst) | Out-Null
      Copy-Item -LiteralPath (Join-Path $origenDir $rel) -Destination $dst -Force
    }
    return
  }
  $cmd = @()
  foreach ($rel in $rels) {
    $r = $rel -replace '\\', '/'
    $cmd += "mkdir -p `"/config/$(Split-Path $r -Parent)`" && rm -f `"/config/$r-wal`" `"/config/$r-shm`" && cp `"/r/$r`" `"/config/$r`""
  }
  $cmd += 'chown -R 1000:1000 /config'
  $o = Invoke-Docker run --rm --volumes-from (Get-NombreApp $app) -v "$($origenDir):/r:ro" alpine:3.20 sh -c ($cmd -join ' && ')
  if ($script:CodigoDocker) { throw "no pude copiar los archivos: $($o -join ' ')" }
}

# Rutas del respaldo -> rutas de aca (las mas largas primero)
$src = $manif.Rutas
$srcJf = $(if ($manif.Plataforma -eq 'windows') { 'C:\ProgramData\Jellyfin\Server' } else { '/config' })
$srcJfCache = $(if ($manif.Plataforma -eq 'windows') { 'C:\ProgramData\Jellyfin\Server\cache' } else { '/cache' })
$Mapa = @(
  @($src.Peliculas, $obj.Rutas.Peliculas), @($src.Series, $obj.Rutas.Series), @($src.Descargas, $obj.Rutas.Descargas),
  @($srcJfCache, $obj.JellyfinCache), @($srcJf, $obj.JellyfinDatos)
) | Where-Object { $_[0] -and $_[1] } | Sort-Object { - $_[0].Length }
$cambiaSistema = ($manif.Plataforma -ne $obj.Plataforma)
$cambianRutas = $cambiaSistema -or @($Mapa | Where-Object { $_[0] -ne $_[1] }).Count -gt 0
$sep = $(if ($obj.Plataforma -eq 'windows') { '\' } else { '/' })
function Convert-Ruta([string]$p) {
  foreach ($m in $Mapa) {
    $viejo = $m[0].TrimEnd('\', '/')
    if ($p.Length -ge $viejo.Length -and $p.Substring(0, $viejo.Length) -eq $viejo -and ($p.Length -eq $viejo.Length -or $p[$viejo.Length] -in '\', '/')) {
      $resto = $p.Substring($viejo.Length) -replace '[\\/]', $sep
      return $m[1].TrimEnd('\', '/') + $resto
    }
  }
  if ($p -match '^%[A-Za-z]+%[\\/]') { return ($p -replace '[\\/]', $sep) }
  $p
}

# Copia de seguridad de lo que hay antes de pisarlo
$antes = Join-Path (Split-Path $Bajar) "antes-de-restaurar\$('{0:yyyyMMdd-HHmmss}' -f (Get-Date))"
function Save-Antes([string]$app) {
  if ($obj.Tipo -ne 'windows') { return }
  $d = Join-Path $antes $app; New-Item -ItemType Directory -Force -Path $d | Out-Null
  switch ($app) {
    { $_ -in 'radarr', 'sonarr', 'prowlarr' } { foreach ($f in 'config.xml', $Db[$app]) { $x = Join-Path $DirApp[$app] $f; if (Test-Path -LiteralPath $x) { Copy-Item -LiteralPath $x -Destination $d } } }
    'bazarr' { foreach ($f in 'db\bazarr.db', 'config\config.yaml') { $x = Join-Path $DirApp[$app] $f; if (Test-Path -LiteralPath $x) { Copy-Item -LiteralPath $x -Destination $d } } }
    'seerr' { $null = Invoke-Docker cp "$($cfg.Seerr.Contenedor):/app/config/db" $d; $null = Invoke-Docker cp "$($cfg.Seerr.Contenedor):/app/config/settings.json" $d }
  }
}

$resultado = [ordered]@{}
function Get-ZipApp([string]$prefijo) { Get-ChildItem -LiteralPath $origen -Filter "$prefijo-*.zip" | Sort-Object Name -Descending | Select-Object -First 1 }
function Get-KeyArrRespaldo([string]$app) {
  $z = [IO.Compression.ZipFile]::OpenRead((Get-ZipApp $app).FullName)
  try { ([xml](New-Object IO.StreamReader(($z.Entries | Where-Object FullName -eq 'config.xml').Open())).ReadToEnd()).Config.ApiKey } finally { $z.Dispose() }
}
function Invoke-Arr([string]$app, [string]$metodo, [string]$ruta, $cuerpo) {
  $p = @{ Uri = "$(Get-UrlApp2 $app)/api/$($Version[$app])/$ruta"; Method = $metodo; Headers = @{ 'X-Api-Key' = (Get-KeyArrRespaldo $app) }; TimeoutSec = 120 }
  if ($null -ne $cuerpo) { $p.Body = [Text.Encoding]::UTF8.GetBytes(($cuerpo | ConvertTo-Json -Depth 30)); $p.ContentType = 'application/json' }
  Invoke-RestMethod @p | ForEach-Object { $_ }
}

# ===================== 3. Restaurar =====================
$work = Join-Path $Bajar 'trabajo'
if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
New-Item -ItemType Directory -Force -Path $work | Out-Null

# --- Radarr, Sonarr, Prowlarr: base + clave del respaldo; la red (puerto, direccion, hosts permitidos) la de aca ---
foreach ($app in 'prowlarr', 'radarr', 'sonarr') {
  if ($Apps -notcontains $app) { continue }
  Titulo $app
  try {
    $zip = Get-ZipApp $app
    if (-not $zip) { throw 'no esta en el respaldo' }
    $d = Join-Path $work $app; New-Item -ItemType Directory -Force -Path $d | Out-Null
    [IO.Compression.ZipFile]::ExtractToDirectory($zip.FullName, $d)
    $xr = [xml](Get-Content -LiteralPath (Join-Path $d 'config.xml') -Raw)
    $actual = Read-ArchivoApp $app 'config.xml'
    if ($actual) {
      $xa = [xml]$actual
      foreach ($campo in 'Port', 'SslPort', 'EnableSsl', 'BindAddress', 'UrlBase', 'AllowedHosts', 'TrustedNetworks', 'SslCertPath', 'SslCertPassword', 'LaunchBrowser') {
        $na = $xa.Config.SelectSingleNode($campo); $nr = $xr.Config.SelectSingleNode($campo)
        if ($nr) { [void]$xr.Config.RemoveChild($nr) }
        if ($na) { [void]$xr.Config.AppendChild($xr.ImportNode($na, $true)) }
      }
      $xr.Save((Join-Path $d 'config.xml'))
    }
    Save-Antes $app
    Stop-App $app
    Write-ArchivosApp $app $d @('config.xml', $Db[$app])
    Start-App $app
    if (-not (Wait-UrlSimple "$(Get-UrlApp2 $app)/api/$($Version[$app])/system/status?apikey=$(Get-KeyArrRespaldo $app)" 240)) { throw 'no volvio a arrancar' }
    Start-Sleep -Seconds 5
    $resultado[$app] = 'restaurado'
    Bien "$app restaurado (base y clave del respaldo)"
  }
  catch { $resultado[$app] = "FALLA: $($_.Exception.Message)"; Ojo "${app}: $($_.Exception.Message)" }
}

# --- Bazarr: base y config.yaml; general.ip/port, radarr/sonarr ip/port de aca ---
function Set-YamlCampo([string]$yaml, [string]$seccion, [string]$clave, [string]$valor) {
  $rx = "(?m)(^$seccion\:\r?\n(?:[ \t]+.*\r?\n|\r?\n)*?[ \t]+$clave\:)[ \t]*.*$"
  if ($yaml -notmatch $rx) { return $yaml }
  [regex]::Replace($yaml, $rx, { param($m) "$($m.Groups[1].Value) $valor" }, 'Multiline')
}
function Get-YamlCampo([string]$yaml, [string]$seccion, [string]$clave) {
  $m = [regex]::Match($yaml, "(?m)^$seccion\:\r?\n(?:[ \t]+.*\r?\n|\r?\n)*?[ \t]+$clave\:[ \t]*(.*)$")
  if ($m.Success) { $m.Groups[1].Value.Trim() } else { $null }
}
if ($Apps -contains 'bazarr') {
  Titulo 'bazarr'
  try {
    $zip = Get-ZipApp 'bazarr'
    if (-not $zip) { throw 'no esta en el respaldo' }
    $d = Join-Path $work 'bazarr'; New-Item -ItemType Directory -Force -Path "$d\db", "$d\config" | Out-Null
    $z = [IO.Compression.ZipFile]::OpenRead($zip.FullName)
    try {
      foreach ($e in $z.Entries) {
        if ($e.Name -eq 'bazarr.db') { [IO.Compression.ZipFileExtensions]::ExtractToFile($e, "$d\db\bazarr.db", $true) }
        if ($e.Name -eq 'config.yaml') { [IO.Compression.ZipFileExtensions]::ExtractToFile($e, "$d\config\config.yaml", $true) }
      }
    }
    finally { $z.Dispose() }
    $y = [IO.File]::ReadAllText("$d\config\config.yaml")
    $actual = Read-ArchivoApp 'bazarr' 'config\config.yaml'
    if ($actual) { foreach ($c in 'ip', 'port', 'base_url') { $v = Get-YamlCampo $actual 'general' $c; if ($null -ne $v) { $y = Set-YamlCampo $y 'general' $c $v } } }
    # La carpeta de sus backups es una ruta de este equipo (si vino de otro sistema, la de alla no existe)
    $vB = if ($actual) { Get-YamlCampo $actual 'backup' 'folder' } else { $null }
    if (-not $vB) { $vB = if ($obj.Tipo -eq 'docker') { '/config/backup' } else { Join-Path $DirApp['bazarr'] 'backup' } }
    $y = Set-YamlCampo $y 'backup' 'folder' $vB
    foreach ($x in 'radarr', 'sonarr') { $y = Set-YamlCampo $y $x 'ip' (Get-HostVisto $x 'bazarr'); $y = Set-YamlCampo $y $x 'port' (Get-PuertoVisto $x) }
    [IO.File]::WriteAllText("$d\config\config.yaml", $y)
    Save-Antes 'bazarr'
    Stop-App 'bazarr'
    Write-ArchivosApp 'bazarr' $d @('db\bazarr.db', 'config\config.yaml')
    Start-App 'bazarr'
    if (-not (Wait-UrlSimple "$(Get-UrlApp2 'bazarr')/" 180)) { throw 'no volvio a arrancar' }
    $resultado['bazarr'] = 'restaurado'
    Bien 'bazarr restaurado (red de aca, conectado a Radarr y Sonarr de aca)'
  }
  catch { $resultado['bazarr'] = "FALLA: $($_.Exception.Message)"; Ojo "bazarr: $($_.Exception.Message)" }
}

# --- Jellyfin: su backup, con las rutas reescritas si cambian ---
# En el JSON de la base las rutas van con \\ ; en los .xml y .mblink, tal cual
function Convert-TextoJellyfin([string]$t, [bool]$json) {
  if ($json) {
    [regex]::Replace($t, '"((?:[^"\\]|\\.)*)"', {
        param($m)
        $s = $m.Groups[1].Value
        if ($s -notmatch '^(?:[A-Za-z]:|%[A-Za-z]+%|/)') { return $m.Value }
        $raw = $s -replace '\\\\', '\'
        $nuevo = Convert-Ruta $raw
        if ($nuevo -eq $raw) { return $m.Value }
        '"' + ($nuevo -replace '\\', '\\') + '"'
      })
  }
  else {
    [regex]::Replace($t, '(?<=^|>|\s)((?:[A-Za-z]:\\|/)[^<\r\n]*)', { param($m) Convert-Ruta $m.Groups[1].Value }, 'Multiline')
  }
}
function New-ZipJellyfin([string]$zipOrigen, [string]$zipDestino) {
  $zi = [IO.Compression.ZipFile]::OpenRead($zipOrigen)
  $fs = [IO.File]::Open($zipDestino, 'Create')
  $zo = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
  try {
    foreach ($e in $zi.Entries) {
      # Otro sistema: la configuracion del servidor (red, ffmpeg, aceleracion) queda la de aca
      if ($cambiaSistema -and $e.FullName -like 'Config/*') { continue }
      $n = $zo.CreateEntry($e.FullName, [IO.Compression.CompressionLevel]::Fastest)
      $ws = $n.Open(); $rs = $e.Open()
      try {
        if ($cambianRutas -and $e.FullName -match '\.(json|xml|mblink)$' -and $e.FullName -ne 'manifest.json') {
          $t = (New-Object IO.StreamReader($rs)).ReadToEnd()
          $b = (New-Object Text.UTF8Encoding($false)).GetBytes((Convert-TextoJellyfin $t ($e.FullName -like '*.json')))
          $ws.Write($b, 0, $b.Length)
        }
        else { $rs.CopyTo($ws) }
      }
      finally { $rs.Dispose(); $ws.Dispose() }
    }
  }
  finally { $zo.Dispose(); $fs.Dispose(); $zi.Dispose() }
}
if ($Apps -contains 'jellyfin') {
  Titulo 'jellyfin'
  try {
    $zj = Get-ChildItem -LiteralPath (Join-Path $origen 'datos') -Filter 'jellyfin-*.zip' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $zj) { $zj = Get-ZipApp 'jellyfin' }
    if (-not $zj) { throw 'no esta en el respaldo' }
    $nombreZip = "restaurar-$('{0:yyyyMMddHHmmss}' -f (Get-Date)).zip"
    $zipListo = Join-Path $work $nombreZip
    if ($cambianRutas) { New-ZipJellyfin $zj.FullName $zipListo; Bien "rutas reescritas ($(@($Mapa | ForEach-Object { "$($_[0]) -> $($_[1])" }) -join '; '))" }
    else { Copy-Item -LiteralPath $zj.FullName -Destination $zipListo }
    $keyJf = $(if (Test-Path -LiteralPath (Join-Path $origen 'instalacion\secretos\jellyfin-api.txt')) { (Get-Content -LiteralPath (Join-Path $origen 'instalacion\secretos\jellyfin-api.txt') -Raw).Trim() })
    if ($obj.Tipo -eq 'docker') {
      # Jellyfin nuevo (sin asistente): restaura al arrancar con --restore-archive
      $n = Get-NombreApp 'jellyfin'
      $null = Invoke-Docker rm -f $n
      $null = Invoke-Docker volume rm mstest-jellyfin
      $null = Invoke-Docker volume create mstest-jellyfin
      $o = Invoke-Docker run --rm -v mstest-jellyfin:/config -v "$($work):/r:ro" alpine:3.20 sh -c "mkdir -p /config/data/backups && cp /r/$nombreZip /config/data/backups/ && chown -R 1000:1000 /config"
      function New-JellyfinPrueba([string[]]$extra) {
        $null = Invoke-Docker rm -f $n
        $o = Invoke-Docker run -d --name $n --network mstest --user 1000:1000 -p "127.0.0.1:$($PuertoPrueba.jellyfin):8096" -v mstest-jellyfin:/config -v mstest-datos:/data:ro $Imagen.jellyfin @extra
        if ($script:CodigoDocker) { throw "no pude crear el contenedor: $($o -join ' ')" }
      }
      # Primero arranca vacio (crea la base), despues restaura encima y despues queda normal
      New-JellyfinPrueba @()
      if (-not (Wait-UrlSimple "$(Get-UrlApp2 'jellyfin')/System/Info/Public" 240)) { throw 'Jellyfin vacio no arranco' }
      Start-Sleep -Seconds 10
      $null = Invoke-Docker stop -t 30 $n
      New-JellyfinPrueba @('--restore-archive', "/config/data/backups/$nombreZip")
    }
    else {
      # Windows: el archivo va a la carpeta de backups de Jellyfin y se pide por API (con la clave de ESTA instalacion)
      $keyAca = (Get-Content -LiteralPath (Join-Path $cfg.Raiz 'secretos\jellyfin-api.txt') -Raw).Trim()
      $dirB = Join-Path $obj.JellyfinDatos 'data\backups'; New-Item -ItemType Directory -Force -Path $dirB | Out-Null
      Copy-Item -LiteralPath $zipListo -Destination (Join-Path $dirB $nombreZip) -Force
      $null = Invoke-RestMethod "$(Get-UrlApp2 'jellyfin')/Backup/Restore" -Method Post -Headers @{ Authorization = "MediaBrowser Token=`"$keyAca`"" } `
        -Body (@{ ArchiveFileName = (Join-Path $dirB $nombreZip) } | ConvertTo-Json) -ContentType 'application/json' -TimeoutSec 60
      Start-Sleep -Seconds 20
      if ((Get-Service JellyfinServer).Status -ne 'Running') { Start-Service JellyfinServer }
    }
    # Listo cuando responde con la clave del respaldo (la base restaurada trae sus claves)
    $fin = (Get-Date).AddMinutes(10); $okJf = $false
    while ((Get-Date) -lt $fin -and -not $okJf) {
      Start-Sleep -Seconds 5
      try { $null = Invoke-RestMethod "$(Get-UrlApp2 'jellyfin')/Users" -Headers @{ Authorization = "MediaBrowser Token=`"$keyJf`"" } -TimeoutSec 10; $okJf = $true } catch { }
    }
    if (-not $okJf) { throw 'no respondio con la clave del respaldo en 10 minutos (ver el log de Jellyfin)' }
    if ($obj.Tipo -eq 'docker') {
      $null = Invoke-Docker stop -t 30 $n
      New-JellyfinPrueba @()
      if (-not (Wait-UrlSimple "$(Get-UrlApp2 'jellyfin')/System/Info/Public" 240)) { throw 'no volvio a arrancar despues de restaurar' }
      Start-Sleep -Seconds 10
    }
    $resultado['jellyfin'] = 'restaurado'
    Bien 'jellyfin restaurado (usuarios, lo visto y claves del respaldo)'
  }
  catch { $resultado['jellyfin'] = "FALLA: $($_.Exception.Message)"; Ojo "jellyfin: $($_.Exception.Message) (lo visto tambien esta en lo-visto.json)" }
}

# --- Seerr: base y settings.json apuntando a las apps de aca ---
if ($Apps -contains 'seerr') {
  Titulo 'seerr'
  try {
    $dS = Join-Path $origen 'seerr'
    if (-not (Test-Path -LiteralPath (Join-Path $dS 'db\db.sqlite3'))) { throw 'no esta en el respaldo' }
    if (-not $docker -or -not (Invoke-Docker ps -a -q -f "name=^$(Get-NombreApp 'seerr')$")) { throw 'Seerr no esta instalado aca (instalarlo y volver a correr con -Apps seerr)' }
    $d = Join-Path $work 'seerr'; Copy-Item -LiteralPath $dS -Destination $d -Recurse -Force
    $st = Get-Content -LiteralPath (Join-Path $d 'settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $st.jellyfin.ip = Get-HostVisto 'jellyfin' 'seerr'; $st.jellyfin.port = [int](Get-PuertoVisto 'jellyfin')
    foreach ($ap in 'radarr', 'sonarr') {
      foreach ($x in @($st.$ap)) {
        if (-not $x) { continue }
        $x.hostname = Get-HostVisto $ap 'seerr'; $x.port = [int](Get-PuertoVisto $ap)
        if ($x.activeDirectory) { $x.activeDirectory = Convert-Ruta $x.activeDirectory }
        if ($x.PSObject.Properties.Name -contains 'activeAnimeDirectory' -and $x.activeAnimeDirectory) { $x.activeAnimeDirectory = Convert-Ruta $x.activeAnimeDirectory }
      }
    }
    [IO.File]::WriteAllText((Join-Path $d 'settings.json'), ($st | ConvertTo-Json -Depth 30), (New-Object Text.UTF8Encoding($false)))
    Save-Antes 'seerr'
    $n = Get-NombreApp 'seerr'
    $null = Invoke-Docker stop -t 30 $n
    $o = Invoke-Docker run --rm --volumes-from $n -v "$($d):/r:ro" alpine:3.20 sh -c 'rm -rf /app/config/db && cp -r /r/db /app/config/db && cp /r/settings.json /app/config/settings.json && chown -R 1000:1000 /app/config/db /app/config/settings.json'
    if ($script:CodigoDocker) { throw "no pude copiar: $($o -join ' ')" }
    $null = Invoke-Docker start $n
    if (-not (Wait-UrlSimple "$(Get-UrlApp2 'seerr')/api/v1/status" 180)) { throw 'no volvio a arrancar' }
    $resultado['seerr'] = 'restaurado'
    Bien 'seerr restaurado (pedidos y usuarios; apunta a Jellyfin, Radarr y Sonarr de aca)'
  }
  catch { $resultado['seerr'] = "FALLA: $($_.Exception.Message)"; Ojo "seerr: $($_.Exception.Message)" }
}

# --- Esta instalacion: claves y preferencias ---
if ($Apps -contains 'instalacion' -and -not $Prueba) {
  Titulo 'esta instalacion'
  try {
    $dI = Join-Path $origen 'instalacion'
    $sec = Join-Path $cfg.Raiz 'secretos'
    if (Test-Path -LiteralPath (Join-Path $dI 'secretos')) {
      New-Item -ItemType Directory -Force -Path $sec | Out-Null
      foreach ($f in Get-ChildItem -LiteralPath (Join-Path $dI 'secretos') -File) {
        $dst = Join-Path $sec $f.Name
        if (Test-Path -LiteralPath $dst) { New-Item -ItemType Directory -Force -Path (Join-Path $antes 'secretos') | Out-Null; Copy-Item -LiteralPath $dst -Destination (Join-Path $antes 'secretos') }
        # La clave de Jellyfin solo si se restauro Jellyfin (la base trae esa clave)
        if ($f.Name -eq 'jellyfin-api.txt' -and $resultado['jellyfin'] -ne 'restaurado') { continue }
        Copy-Item -LiteralPath $f.FullName -Destination $dst -Force
      }
    }
    $cv = Join-Path $dI 'config.local.json'
    if (Test-Path -LiteralPath $cv) {
      $viejo = Get-Content -LiteralPath $cv -Raw -Encoding UTF8 | ConvertFrom-Json
      $archivoCfg = Join-Path $cfg.Raiz 'config.local.json'
      Copy-Item -LiteralPath $cv -Destination (Join-Path $cfg.Raiz "config.respaldo-$($manif.Fecha.Substring(0,10)).json") -Force
      $j = Get-Content -LiteralPath $archivoCfg -Raw -Encoding UTF8 | ConvertFrom-Json
      foreach ($s in 'Respaldo', 'Reporte', 'Espacio', 'Ingesta') {
        if ($viejo.PSObject.Properties.Name -contains $s) { $j | Add-Member -NotePropertyName $s -NotePropertyValue $viejo.$s -Force }
      }
      $j | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $archivoCfg -Encoding UTF8
      Bien "config.local.json: Respaldo, Reporte, Espacio e Ingesta del respaldo (el resto queda el de aca; el anterior completo en config.respaldo-*.json)"
      if ($viejo.Respaldo.Destinos) { Ojo 'Respaldo: corre Configurar-Respaldo.bat para volver a autorizar los destinos (usa la MISMA passphrase)' }
      if ($viejo.Zrok.Habilitado -or $viejo.Panel.HostRemoto) { Ojo 'Acceso desde afuera (Tailscale/zrok): se configura de nuevo en esta PC (ver docs\ARQUITECTURA.md)' }
    }
    $resultado['instalacion'] = 'restaurado'
  }
  catch { $resultado['instalacion'] = "FALLA: $($_.Exception.Message)"; Ojo "instalacion: $($_.Exception.Message)" }
}

# ===================== 4. Re-apuntar lo que cambio =====================
Titulo 'Re-apuntar rutas y conexiones'
foreach ($app in 'radarr', 'sonarr') {
  if ($resultado[$app] -ne 'restaurado') { continue }
  try {
    $raiz = $(if ($app -eq 'radarr') { $obj.Rutas.Peliculas } else { $obj.Rutas.Series })
    $roots = @(Invoke-Arr $app GET 'rootfolder')
    if (-not ($roots | Where-Object { $_.path.TrimEnd('\', '/') -eq $raiz.TrimEnd('\', '/') })) { $null = Invoke-Arr $app POST 'rootfolder' @{ path = $raiz } }
    $items = @(Invoke-Arr $app GET $(if ($app -eq 'radarr') { 'movie' } else { 'series' }))
    $mover = @($items | Where-Object { $_.path -and -not $_.path.StartsWith($raiz.TrimEnd('\', '/') + $sep) } | ForEach-Object id)
    if ($mover) {
      $c = $(if ($app -eq 'radarr') { @{ movieIds = $mover; rootFolderPath = $raiz; moveFiles = $false } } else { @{ seriesIds = $mover; rootFolderPath = $raiz; moveFiles = $false } })
      $null = Invoke-Arr $app PUT $(if ($app -eq 'radarr') { 'movie/editor' } else { 'series/editor' }) $c
      Bien "${app}: $($mover.Count) rutas a $raiz (sin mover archivos)"
    }
    foreach ($r in @(Invoke-Arr $app GET 'rootfolder')) { if ($r.path.TrimEnd('\', '/') -ne $raiz.TrimEnd('\', '/')) { $null = Invoke-Arr $app DELETE "rootfolder/$($r.id)" } }
    foreach ($dc in @(Invoke-Arr $app GET 'downloadclient' | Where-Object implementation -eq 'QBittorrent')) {
      $h = ($dc.fields | Where-Object name -eq 'host'); $p = ($dc.fields | Where-Object name -eq 'port')
      if ($h.value -ne $obj.Qbit.Host -or [int]$p.value -ne [int]$obj.Qbit.Puerto) {
        $h.value = $obj.Qbit.Host; $p.value = $obj.Qbit.Puerto
        $null = Invoke-Arr $app PUT "downloadclient/$($dc.id)?forceSave=true" $dc
        Bien "${app}: qBittorrent en $($obj.Qbit.Host):$($obj.Qbit.Puerto)"
      }
    }
    if ($cambiaSistema) { Ojo "${app}: los clientes de descarga conservan usuario y clave del respaldo; si qBittorrent de aca tiene otra clave, actualizala" }
  }
  catch { Ojo "${app}: re-apuntar fallo: $($_.Exception.Message)" }
}
if ($resultado['prowlarr'] -eq 'restaurado') {
  try {
    foreach ($ap in @(Invoke-Arr prowlarr GET 'applications')) {
      $an = $ap.implementation.ToLower(); if ($an -notin 'radarr', 'sonarr') { continue }
      $pu = ($ap.fields | Where-Object name -eq 'prowlarrUrl'); $bu = ($ap.fields | Where-Object name -eq 'baseUrl')
      $nuevoP = "http://$(Get-HostVisto 'prowlarr' 'prowlarr'):$(Get-PuertoVisto 'prowlarr')"
      $nuevoB = "http://$(Get-HostVisto $an 'prowlarr'):$(Get-PuertoVisto $an)"
      if ($pu.value -ne $nuevoP -or $bu.value -ne $nuevoB) {
        $pu.value = $nuevoP; $bu.value = $nuevoB
        $null = Invoke-Arr prowlarr PUT "applications/$($ap.id)?forceSave=true" $ap
        Bien "prowlarr: $($ap.name) en $nuevoB"
      }
    }
  }
  catch { Ojo "prowlarr: re-apuntar fallo: $($_.Exception.Message)" }
}

# ===================== Que quedo =====================
Titulo 'Que quedo'
$cuentas = [ordered]@{}
try { $cuentas['Radarr: peliculas'] = @(Invoke-Arr radarr GET 'movie').Count } catch { }
try { $cuentas['Sonarr: series'] = @(Invoke-Arr sonarr GET 'series').Count } catch { }
try { $cuentas['Prowlarr: indexadores'] = @(Invoke-Arr prowlarr GET 'indexer').Count } catch { }
try {
  $kj = (Get-Content -LiteralPath (Join-Path $origen 'instalacion\secretos\jellyfin-api.txt') -Raw).Trim()
  $hj = @{ Authorization = "MediaBrowser Token=`"$kj`"" }
  $us = @(Invoke-RestMethod "$(Get-UrlApp2 'jellyfin')/Users" -Headers $hj -TimeoutSec 30 | ForEach-Object { $_ })
  $cuentas['Jellyfin: usuarios'] = $us.Count
  $vistos = 0; foreach ($u in $us) { $vistos += [int](Invoke-RestMethod "$(Get-UrlApp2 'jellyfin')/Items?userId=$($u.Id)&Recursive=true&Filters=IsPlayed&IncludeItemTypes=Movie,Episode&Limit=0" -Headers $hj -TimeoutSec 60).TotalRecordCount }
  $cuentas['Jellyfin: items vistos (con archivo presente)'] = $vistos
}
catch { }
try {
  $ks = (Get-Content -LiteralPath (Join-Path $origen 'seerr\settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json).main.apiKey
  $cuentas['Seerr: pedidos'] = (Invoke-RestMethod "$(Get-UrlApp2 'seerr')/api/v1/request?take=1" -Headers @{ 'X-Api-Key' = $ks } -TimeoutSec 30).pageInfo.results
}
catch { }
foreach ($k in $resultado.Keys) { Write-Host ('  {0,-12} {1}' -f $k, $resultado[$k]) -ForegroundColor $(if ($resultado[$k] -eq 'restaurado') { 'Green' } else { 'Yellow' }) }
foreach ($k in $cuentas.Keys) { Write-Host ('  {0,-46} {1}' -f $k, $cuentas[$k]) }
$informe = [ordered]@{ fecha = (Get-Date).ToString('s'); respaldo = $manif.Fecha; prueba = [bool]$Prueba; resultado = $resultado; cuentas = $cuentas; avisos = $script:Avisos.ToArray() }
$informe | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $Bajar 'ultimo-restaurar.json') -Encoding UTF8

if ($Prueba -and -not $Conservar) {
  Titulo 'Borrando el simulacro'
  foreach ($app in 'radarr', 'sonarr', 'prowlarr', 'bazarr', 'seerr', 'jellyfin') { $null = Invoke-Docker rm -f "mstest-$app"; $null = Invoke-Docker volume rm "mstest-$app" }
  $null = Invoke-Docker volume rm mstest-datos; $null = Invoke-Docker network rm mstest
  Bien 'Contenedores, volumenes y red mstest borrados'
}
Remove-Item -LiteralPath $work, $tmpObj -Recurse -Force -ErrorAction SilentlyContinue
# El simulacro no necesita la copia bajada y descifrada (tiene claves); con -Carpeta la carpeta es del usuario
if ($Prueba -and -not $Carpeta) {
  if ($Conservar) { Write-Host "  El respaldo bajado quedo en $origen (tiene claves: borralo cuando termines de mirar)" }
  else {
    Remove-Item -LiteralPath $origen -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $origen) { Ojo "No pude borrar el respaldo bajado ($origen): tiene claves, borralo a mano" }
    else { Bien "Respaldo bajado y descifrado borrado (queda solo el informe, $(Join-Path $Bajar 'ultimo-restaurar.json'))" }
  }
}
if ($script:Avisos.Count) { Titulo 'Para revisar'; foreach ($t in $script:Avisos) { Write-Host "  - $t" } }
if (-not $Carpeta -and -not $Prueba) { Write-Host "  El respaldo bajado quedo en $origen (tiene claves: borralo cuando confirmes que todo anda)" }
if ($resultado.Values | Where-Object { $_ -ne 'restaurado' }) { exit 1 }
