<#
  Panel-Media.ps1 - Panel del servidor de medios en una sola pantalla, siempre activo.
  Lo arranca la tarea "Media - Panel" al iniciar sesion (Instalar-Panel.bat), con tu usuario y sin
  administrador, sin ventana de consola, y queda en la bandeja de Windows. Panel-Media.bat y el
  acceso directo abren la ventana (y levantan el panel si no estaba corriendo).
  Los datos de la instalacion (rutas, IP, red, puertos, zrok, frecuencias) salen de
  <Raiz>\config.local.json via <Raiz>\Config-Media.ps1; si no existen, se usan los valores por defecto.

  - Escucha SOLO en 127.0.0.1, en el puerto fijo Panel.Puerto (8099): nada queda expuesto a la red.
  - Cada arranque genera un token secreto; sin el, el panel no responde. El token queda en
    panel\estado\instancia.json (carpeta que solo leen tu usuario, Administradores y SYSTEM).
  - Las API keys se leen del disco y nunca se mandan al navegador.
  - Los chequeos corren en segundo plano (dos runspaces) y el resultado queda guardado en
    panel\estado\datos-*.json: la pagina lo muestra al instante y se actualiza sola (sondeo cada 2 s).
      estado (servicios, descargas, red)   cada 10 s con la pagina abierta, cada 60 s sin ella
      salud y amenazas                      cada Panel.MinutosSalud (5)
      diagnostico                           cada Panel.MinutosDiagnostico (15)
      espacio (disco y carpetas)            cada Panel.MinutosEspacio (30)
      reporte de candidatos                 cada Panel.MinutosReporte (60), con Reporte-Espacio.ps1
      ingesta                               cada 30 s (lee C:\ProgramData\MediaStack\ingesta-estado.json)
      respaldo                              cada 60 s (lee C:\ProgramData\MediaStack\respaldo-estado.json)
  - Avisa con una notificacion de Windows si se cae un servicio o aparece una amenaza (Panel.Avisos).
  - Lo que necesita administrador (iniciar o reiniciar servicios y tareas, correr el mantenimiento)
    lo hace Panel-Accion.ps1, y Windows pide permiso (UAC) cada vez.
  - Borrar candidatos usa Borrar-Candidatos.ps1 (borra tambien el torrent, por los hardlinks).

  Esta carpeta (panel) tiene que tener permisos propios: solo tu usuario, Administradores y SYSTEM,
  asi qBittorrent (usuario de descargas) y los servicios no pueden modificar el panel.
  Log y archivos de la sesion: panel\estado\
#>
param(
  [switch]$Servicio,       # arranque en segundo plano (tarea al iniciar sesion): no abre la ventana
  [int]$Puerto = 0,        # 0 = el de config.local.json (Panel.Puerto)
  [switch]$SinNavegador,
  [switch]$SoloFunciones   # lo usan los trabajos en segundo plano: carga las funciones y vuelve
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Panel = $PSScriptRoot
$ScriptPanel = $PSCommandPath
$Web = Join-Path $Panel 'web'
$DirEstado = Join-Path $Panel 'estado'
New-Item -ItemType Directory -Force -Path $DirEstado | Out-Null
$LogPanel = Join-Path $DirEstado 'panel.log'
$ArchInstancia = Join-Path $DirEstado 'instancia.json'
$Docker = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
$DockerDesktop = 'C:\Program Files\Docker\Docker\Docker Desktop.exe'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Log([string]$t) {
  try { Add-Content -LiteralPath $LogPanel -Value ('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $t) -Encoding UTF8 } catch {}
}

# --- Configuracion de esta instalacion: el panel vive en <Raiz>\panel ---
$ArchConfig = Join-Path (Split-Path -Parent $Panel) 'Config-Media.ps1'
if (Test-Path -LiteralPath $ArchConfig) { . $ArchConfig; $cfg = Get-ConfigMedia (Join-Path (Split-Path -Parent $Panel) 'config.local.json') }
else {
  # Sin Config-Media.ps1: los mismos valores por defecto que trae ese archivo
  $r = Split-Path -Parent $Panel
  $cfg = [pscustomobject]@{
    Raiz = $r; RutaPeliculas = (Join-Path $r 'Movies'); RutaSeries = (Join-Path $r 'Shows'); RutaDescargas = (Join-Path $r 'Descargas')
    IpServidor = ''; RedLocal = ''; UsuarioDescargas = 'media'
    Puertos = [pscustomobject]@{ Jellyfin = 8096; Seerr = 5055; Radarr = 7878; Sonarr = 8989; Prowlarr = 9696; Bazarr = 6767; qBittorrent = 8080 }
    Seerr = [pscustomobject]@{ Contenedor = 'seerr' }
    Zrok = [pscustomobject]@{ Habilitado = $false; NombreJellyfin = ''; NombreSeerr = '' }
    Reporte = [pscustomobject]@{ DiasVisto = 60; UmbralPct = 80 }
    Panel = [pscustomobject]@{ Puerto = 8099; MinutosSalud = 5; MinutosDiagnostico = 15; MinutosEspacio = 30; MinutosReporte = 60; Avisos = $true }
  }
  function Test-EnRed([string]$Ip, [string]$Red) { $false }
}
$Raiz = $cfg.Raiz
$P = $cfg.Puertos
$ArchCsv = Join-Path $Raiz 'candidatos-borrar.csv'
$UmbralDisco = [int]$cfg.Reporte.UmbralPct
$IpFija = [string]$cfg.IpServidor
$TareaQbit = "qBittorrent ($($cfg.UsuarioDescargas))"
# Panel siempre activo: puerto fijo y frecuencias (en minutos, con un minimo para no saturar las apps)
$Pc = $cfg.Panel
if (-not $Puerto) { $Puerto = [int]$Pc.Puerto }
if ($Puerto -lt 1 -or $Puerto -gt 65535) { $Puerto = 8099 }   # Config-Media.ps1 viejo, sin la seccion Panel
function Get-Minutos($v, [int]$def, [int]$min) { $n = 0; if (-not [int]::TryParse("$v", [ref]$n)) { $n = $def }; [Math]::Max($min, $n) }
$MinSalud = Get-Minutos $Pc.MinutosSalud 5 1
$MinDiag = Get-Minutos $Pc.MinutosDiagnostico 15 5
$MinEspacio = Get-Minutos $Pc.MinutosEspacio 30 10
$MinReporte = Get-Minutos $Pc.MinutosReporte 60 10
$AvisosOn = -not ("$($Pc.Avisos)" -match '^(false|0|no)$')
# Acceso desde afuera (opcional): un segundo puerto que solo atiende lo que llega por el tunel (tailscale serve o zrok).
# HostRemoto vacio = apagado. Lo prende panel\Panel-Remoto.ps1 (reserva la URL en Windows y pone el nombre).
# PuertoPublico: el puerto HTTPS que ve el navegador (443 con zrok, 8443 con tailscale serve); va en Host y Origin.
$PuertoRemoto = [int]$Pc.PuertoRemoto
if ($PuertoRemoto -lt 1 -or $PuertoRemoto -gt 65535 -or $PuertoRemoto -eq $Puerto) { $PuertoRemoto = 8098 }
$PuertoPublico = [int]$Pc.PuertoPublico
if ($PuertoPublico -lt 1 -or $PuertoPublico -gt 65535) { $PuertoPublico = 443 }
$HostRemoto = ([string]$Pc.HostRemoto).Trim().ToLower()
if ($HostRemoto -ne 'localhost' -and $HostRemoto -notmatch '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$') { $HostRemoto = '' }
$HostPublico = $(if ($PuertoPublico -eq 443) { $HostRemoto } else { "$($HostRemoto):$PuertoPublico" })
function Get-Local([int]$puerto, [string]$ruta = '') { "http://127.0.0.1:$puerto$ruta" }

# --- Que hay en el stack (mismas cuentas que Mantenimiento-Media.ps1) ---
$Servicios = @(
  @{ Id = 'jellyfin'; Nombre = 'Jellyfin'; Servicio = 'JellyfinServer'; Cuenta = 'NT AUTHORITY\NetworkService'; Url = (Get-Local $P.Jellyfin '/health'); Web = (Get-Local $P.Jellyfin) },
  @{ Id = 'radarr';   Nombre = 'Radarr';   Servicio = 'Radarr';         Cuenta = 'NT AUTHORITY\LocalService';   Url = (Get-Local $P.Radarr '/ping');     Web = (Get-Local $P.Radarr) },
  @{ Id = 'sonarr';   Nombre = 'Sonarr';   Servicio = 'Sonarr';         Cuenta = 'NT AUTHORITY\LocalService';   Url = (Get-Local $P.Sonarr '/ping');     Web = (Get-Local $P.Sonarr) },
  @{ Id = 'prowlarr'; Nombre = 'Prowlarr'; Servicio = 'Prowlarr';       Cuenta = 'NT AUTHORITY\LocalService';   Url = (Get-Local $P.Prowlarr '/ping');   Web = (Get-Local $P.Prowlarr) },
  @{ Id = 'bazarr';   Nombre = 'Bazarr';   Servicio = 'Bazarr';         Cuenta = 'NT AUTHORITY\LocalService';   Url = (Get-Local $P.Bazarr '/');         Web = (Get-Local $P.Bazarr) }
)
# Contenedores de Docker que el panel puede iniciar o reiniciar (FlareSolverr es opcional y lo arma
# cada uno: el panel solo lo mira y lo reinicia, no cambia su configuracion)
$Contenedores = @(
  @{ Id = 'seerr';        Docker = [string]$cfg.Seerr.Contenedor; Nombre = 'Seerr';        Url = (Get-Local $P.Seerr '/api/v1/status'); Web = (Get-Local $P.Seerr); Opcional = $false },
  @{ Id = 'flaresolverr'; Docker = 'flaresolverr';                Nombre = 'FlareSolverr'; Url = (Get-Local 8191 '/');                  Web = $null;                Opcional = $true }
)
# Puertos que tienen que escuchar solo en la PC (Jellyfin y Seerr se abren a la red a proposito)
$PuertosLocales = @(
  @{ P = $P.Radarr; App = 'Radarr' }, @{ P = $P.Sonarr; App = 'Sonarr' }, @{ P = $P.Prowlarr; App = 'Prowlarr' },
  @{ P = $P.qBittorrent; App = 'qBittorrent' }, @{ P = $P.Bazarr; App = 'Bazarr' }
)

# --- Credenciales: se leen del disco y quedan solo en este proceso ---
function Get-ArrKey([string]$app) {
  try { ([xml](Get-Content -LiteralPath "C:\ProgramData\$app\config.xml" -Raw)).Config.ApiKey } catch { '' }
}
function Get-BazarrKey {
  $enAuth = $false
  foreach ($l in @(Get-Content -LiteralPath 'C:\ProgramData\Bazarr\config\config.yaml' -ErrorAction SilentlyContinue)) {
    if ($l -match '^(\S[^:]*):') { $enAuth = ($matches[1] -eq 'auth') }
    elseif ($enAuth -and $l -match '^\s+apikey:\s*(.+)$') { return $matches[1].Trim().Trim("'", '"') }
  }
  ''
}
function Get-JellyfinKey {
  $f = Join-Path $Raiz 'secretos\jellyfin-api.txt'
  if (Test-Path -LiteralPath $f) { (Get-Content -LiteralPath $f -Raw).Trim() } else { '' }
}

$Apps = @{
  radarr   = @{ Url = (Get-Local $P.Radarr '/api/v3');      H = @{ 'X-Api-Key' = (Get-ArrKey 'Radarr') } }
  sonarr   = @{ Url = (Get-Local $P.Sonarr '/api/v3');      H = @{ 'X-Api-Key' = (Get-ArrKey 'Sonarr') } }
  prowlarr = @{ Url = (Get-Local $P.Prowlarr '/api/v1');    H = @{ 'X-Api-Key' = (Get-ArrKey 'Prowlarr') } }
  bazarr   = @{ Url = (Get-Local $P.Bazarr '/api');         H = @{ 'X-API-KEY' = (Get-BazarrKey) } }
  # Jellyfin 12 ya no acepta X-Emby-Token: va en el encabezado Authorization
  jellyfin = @{ Url = (Get-Local $P.Jellyfin);              H = @{ Authorization = ('MediaBrowser Token="{0}"' -f (Get-JellyfinKey)) } }
  qbit     = @{ Url = (Get-Local $P.qBittorrent '/api/v2'); H = @{} }
  seerr    = @{ Url = (Get-Local $P.Seerr '/api/v1');       H = @{} }
}

# Invoke-RestMethod de PowerShell 5.1 devuelve los arrays JSON como un solo objeto: se desarman aca
function Api([string]$app, [string]$ruta, [string]$metodo = 'GET', $cuerpo = $null, [int]$timeout = 10) {
  $a = $Apps[$app]
  $p = @{ Uri = "$($a.Url)/$ruta"; Method = $metodo; Headers = $a.H; TimeoutSec = $timeout; UseBasicParsing = $true }
  if ($null -ne $cuerpo) { $p.ContentType = 'application/json'; $p.Body = [Text.Encoding]::UTF8.GetBytes(($cuerpo | ConvertTo-Json -Depth 20)) }
  Invoke-RestMethod @p | ForEach-Object { $_ }
}

# Mensaje de error de una API (Servarr devuelve una lista de validaciones)
function Get-MensajeError($err) {
  $txt = "$($err.ErrorDetails.Message)"
  if ($txt) {
    try {
      $j = $txt | ConvertFrom-Json
      $m = @($j | ForEach-Object { $_ } | ForEach-Object { if ($_.errorMessage) { $_.errorMessage } elseif ($_.message) { $_.message } }) | Where-Object { $_ }
      if ($m) { return ($m -join ' | ') }
    } catch {}
    return $txt.Substring(0, [Math]::Min(400, $txt.Length))
  }
  $err.Exception.Message
}

function Test-Url([string]$url, [int]$seg = 3) {
  try { $null = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec $seg; $true }
  catch {
    # Una respuesta 401/403 tambien significa que la app esta viva
    [bool]($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -in 401, 403)
  }
}

function Invoke-Docker {
  $ErrorActionPreference = 'Continue'
  if (-not (Test-Path -LiteralPath $Docker)) { return [pscustomobject]@{ Ok = $false; Salida = 'docker.exe no esta instalado' } }
  $salida = & $Docker @args 2>&1 | ForEach-Object { "$_" }
  [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Salida = (($salida -join "`n").Trim()) }
}

function Get-Duenio($proc) {
  try { $o = Invoke-CimMethod -InputObject $proc -MethodName GetOwner; if ($o.ReturnValue -eq 0) { "$($o.Domain)\$($o.User)" } } catch {}
}

# Copias de qBittorrent abiertas con tu usuario (desde el menu Inicio) en vez de la tarea del usuario media
function Get-QbitPropias {
  @(Get-CimInstance Win32_Process -Filter "Name='qbittorrent.exe'" | Where-Object { (Get-Duenio $_) -like "*\$env:USERNAME" } | ForEach-Object { [int]$_.ProcessId })
}

# Tuneles de zrok (los arma Tunel-zrok.ps1: tarea "zrok <App>", log en C:\ProgramData\zrok\home)
function Get-Tuneles {
  if (-not $cfg.Zrok.Habilitado) { return }
  foreach ($t in @(@{ App = 'Jellyfin'; Nombre = [string]$cfg.Zrok.NombreJellyfin; Prueba = '/health' },
                   @{ App = 'Seerr';    Nombre = [string]$cfg.Zrok.NombreSeerr;    Prueba = '/api/v1/status' })) {
    if (-not $t.Nombre) { continue }
    $log = Join-Path 'C:\ProgramData\zrok\home' "zrok-$($t.Nombre).log"
    # La primera version del tunel de Jellyfin escribia en zrok.log
    if (-not (Test-Path -LiteralPath $log) -and $t.App -eq 'Jellyfin') { $log = 'C:\ProgramData\zrok\home\zrok.log' }
    [pscustomobject]@{ App = $t.App; Nombre = $t.Nombre; Url = "https://$($t.Nombre).shares.zrok.io"; Prueba = $t.Prueba; Log = $log; Tarea = "zrok $($t.App)" }
  }
}
$Tuneles = @(Get-Tuneles)
# Interruptor (Tunel-zrok.ps1 -Interruptor): el tunel solo se publica mientras su archivo de control diga encendido
# y no haya pasado 'hasta'. Lo escribe el panel (sin administrador); el tunel (LocalService) solo lo lee.
$DirControlZrok = 'C:\ProgramData\MediaStack\control'
function Get-Interruptor([string]$app) {
  $f = Join-Path $DirControlZrok "zrok-$($app.ToLower()).json"
  if (-not (Test-Path -LiteralPath $f)) { return $null }
  $c = $null; try { $c = Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
  $hasta = [datetime]::MinValue; try { $hasta = [datetime]$c.hasta } catch {}
  [ordered]@{ prendido = [bool]($c -and $c.encendido -and $hasta -gt (Get-Date)); hasta = $hasta.ToString('s') }
}
function Set-Interruptor([string]$app, [bool]$prender, [int]$horas) {
  $ahora = Get-Date
  $hasta = $(if ($prender) { $ahora.AddHours($horas) } else { $ahora })
  $o = [ordered]@{ encendido = $prender; hasta = $hasta.ToString('s'); cambio = $ahora.ToString('s') }
  [IO.File]::WriteAllText((Join-Path $DirControlZrok "zrok-$($app.ToLower()).json"), (ConvertTo-Json -InputObject $o), (New-Object Text.UTF8Encoding($false)))
  $hasta
}

function Test-Tuneles {
  $r = @{}
  foreach ($t in $Tuneles) {
    $i = Get-Interruptor $t.App
    if ($i -and -not $i.prendido) { $r[$t.Nombre] = @{ ok = $null; apagado = $true; codigo = 0; ms = $null; fecha = (Get-Date).ToString('s') }; continue }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $ok = $false; $codigo = 0
    try { $resp = Invoke-WebRequest -Uri ($t.Url + $t.Prueba) -UseBasicParsing -TimeoutSec 15; $ok = $true; $codigo = [int]$resp.StatusCode }
    catch { if ($_.Exception.Response) { $codigo = [int]$_.Exception.Response.StatusCode } }
    $r[$t.Nombre] = @{ ok = $ok; codigo = $codigo; ms = $sw.ElapsedMilliseconds; fecha = (Get-Date).ToString('s') }
  }
  $r
}

# --- Cache simple: lo caro (tuneles, tamano de carpetas) no se recalcula cada vez ---
# Es la misma tabla (sincronizada) en el proceso principal y en los trabajos de segundo plano
if ($null -eq $Cache) { $Cache = [hashtable]::Synchronized(@{}) }
function Get-Cacheado([string]$clave, [int]$segundos, [scriptblock]$calcular, [bool]$forzar = $false) {
  $c = $Cache[$clave]
  if (-not $forzar -and $c -and ((Get-Date) - $c.Fecha).TotalSeconds -lt $segundos) { return $c.Valor }
  $v = & $calcular
  $Cache[$clave] = @{ Fecha = Get-Date; Valor = $v }
  $v
}

# ===================== Estado (cada 10 s) =====================
# Get-Volume y Get-NetAdapter tardan 1-2 s cada uno: aca se usa .NET directo
function Get-Disco {
  $d = New-Object IO.DriveInfo($Raiz.Substring(0, 1))
  [pscustomobject]@{ Size = [double]$d.TotalSize; Libre = [double]$d.AvailableFreeSpace }
}
# Guardian de espacio (Espacio-Libre.ps1, tarea "Media - Espacio libre"): deja su estado en un json chico
$ArchGuardian = 'C:\ProgramData\MediaStack\espacio-estado.json'
function Get-Guardian {
  if (-not (Test-Path -LiteralPath $ArchGuardian)) { return [ordered]@{ instalado = $false } }
  try { $j = Get-Content -LiteralPath $ArchGuardian -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return [ordered]@{ instalado = $false } }
  $seg = [Math]::Max(15, [int]$j.segundos)
  [ordered]@{
    instalado = $true
    alDia = (((Get-Date) - [datetime]$j.fecha).TotalSeconds -lt 3 * $seg + 120)
    fecha = $j.fecha; pausado = [bool]$j.pausado; desde = $j.desde; detenidas = @($j.torrents | Where-Object { $_ }).Count
    nombres = @($j.torrents | Where-Object { $_ } | Select-Object -First 5 | ForEach-Object { [string]$_.nombre })
    pausarGB = $j.pausarGB; reanudarGB = $j.reanudarGB; okQbit = [bool]$j.okQbit
  }
}
function Get-Placa {
  $nics = @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object {
      $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -in 'Wireless80211', 'Ethernet', 'GigabitEthernet' -and $_.Description -notmatch 'Hyper-V|Virtual|VPN|TAP|WSL' })
  # La de la IP fija primero
  $fija = $nics | Where-Object { $_.GetIPProperties().UnicastAddresses | Where-Object { $_.Address.ToString() -eq $IpFija } } | Select-Object -First 1
  if ($fija) { $fija } else { $nics | Select-Object -First 1 }
}
$RedPrevia = @{}
function Get-Estado {
  $wmi = @{}
  Get-CimInstance Win32_Service -Filter (($Servicios | ForEach-Object { "Name='$($_.Servicio)'" }) -join ' OR ') | ForEach-Object { $wmi[$_.Name] = $_ }
  $filas = New-Object System.Collections.Generic.List[object]
  foreach ($s in $Servicios) {
    $w = $wmi[$s.Servicio]
    $filas.Add([ordered]@{
      id = $s.Id; nombre = $s.Nombre; tipo = 'servicio'
      estado = $(if ($w) { [string]$w.State } else { 'NoExiste' })
      cuenta = $(if ($w) { [string]$w.StartName } else { '' })
      cuentaEsperada = $s.Cuenta
      cuentaOk = [bool]($w -and $w.StartName -eq $s.Cuenta)
      arranque = $(if ($w) { [string]$w.StartMode } else { '' })
      responde = $(if ($w -and $w.State -eq 'Running') { Test-Url $s.Url } else { $false })
      web = $s.Web
    })
  }

  # qBittorrent corre como el usuario media: sin admin no se puede leer el dueno de su proceso,
  # pero si se puede detectar una copia abierta con tu usuario (eso si es un problema)
  $qp = @(Get-CimInstance Win32_Process -Filter "Name='qbittorrent.exe'")
  $propias = Get-QbitPropias
  $filas.Add([ordered]@{
    id = 'qbittorrent'; nombre = 'qBittorrent'; tipo = 'tarea'
    estado = $(if ($qp.Count) { 'Running' } else { 'Stopped' })
    cuenta = $(if ($propias.Count) { "$env:USERDOMAIN\$env:USERNAME" } elseif ($qp.Count) { [string]$cfg.UsuarioDescargas } else { '' })
    cuentaEsperada = [string]$cfg.UsuarioDescargas; cuentaOk = (-not $propias.Count); propias = @($propias)
    responde = Test-Url (Get-Local $P.qBittorrent '/api/v2/app/version')
    web = (Get-Local $P.qBittorrent)
  })

  # Tuneles: el proceso se ve, la prueba publica se hace en Salud (cada 2 min) y aca se reusa
  $zp = @(Get-Process zrok2 -ErrorAction SilentlyContinue).Count
  $pub = $(if ($Cache['zrok']) { $Cache['zrok'].Valor } else { @{} })
  foreach ($t in $Tuneles) {
    $p = $pub[$t.Nombre]
    $i = Get-Interruptor $t.App
    if ($p -and $p.apagado -and -not ($i -and -not $i.prendido)) { $p = $null }   # lo acaban de prender: todavia no se probo
    $filas.Add([ordered]@{
      id = 'zrok-' + $t.App.ToLower(); nombre = "Tunel $($t.App)"; tipo = 'tunel'; app = $t.App; interruptor = $i
      estado = $(if ($i -and -not $i.prendido) { 'Apagado' } elseif ($zp) { 'Running' } else { 'Stopped' }); procesos = $zp
      cuenta = 'LocalService'; cuentaEsperada = 'LocalService'; cuentaOk = $true
      responde = $(if ($p) { $p.ok } else { $null }); ms = $(if ($p) { $p.ms } else { $null })
      web = $t.Url
    })
  }

  # Contenedores de Docker Desktop (arranca solo cuando alguien inicia sesion)
  $dd = [bool](Get-Process 'Docker Desktop' -ErrorAction SilentlyContinue)
  foreach ($c in $Contenedores) {
    $ins = Invoke-Docker inspect -f '{{.State.Status}}' $c.Docker
    $contenedor = $(if ($ins.Ok) { $ins.Salida } elseif ($ins.Salida -match 'No such') { 'no existe' } else { '' })
    if ($contenedor -eq 'no existe' -and $c.Opcional) { continue }
    $filas.Add([ordered]@{
      id = $c.Id; nombre = $c.Nombre; tipo = 'contenedor'
      estado = $(if ($contenedor -eq 'running') { 'Running' } else { 'Stopped' })
      contenedor = $contenedor; docker = $dd; motor = ($ins.Ok -or $contenedor -eq 'no existe')
      cuenta = 'Docker Desktop'; cuentaEsperada = 'Docker Desktop'; cuentaOk = $true
      responde = $(if ($contenedor -eq 'running') { Test-Url $c.Url } else { $false })
      web = $c.Web
    })
  }

  # --- Descargas ---
  $tr = $null; $tor = @()
  try { $tr = Api qbit 'transfer/info' 'GET' $null 5; $tor = @(Api qbit 'torrents/info' 'GET' $null 10) } catch {}
  $cola = @{}
  foreach ($app in 'radarr', 'sonarr') {
    try {
      foreach ($r in @((Api $app 'queue?pageSize=200' 'GET' $null 5).records)) {
        if (-not $r.downloadId) { continue }
        $msgs = @(@($r.statusMessages | ForEach-Object { $_.messages } | ForEach-Object { $_ }) + @($r.errorMessage) | Where-Object { $_ })
        $cola[$r.downloadId.ToLower()] = [ordered]@{ app = $app; estado = $r.trackedDownloadState; aviso = $r.trackedDownloadStatus; mensajes = $msgs }
      }
    } catch {}
  }
  $activas = @($tor | Where-Object { $_.progress -lt 1 } | Sort-Object added_on -Descending | ForEach-Object {
    [ordered]@{
      nombre = $_.name; estado = $_.state; progreso = [math]::Round($_.progress * 100, 1)
      bajada = $_.dlspeed; subida = $_.upspeed; eta = $_.eta
      semillas = $_.num_seeds; semillasTotal = $_.num_complete; tamano = $_.size; categoria = $_.category
      agregado = $_.added_on; cola = $cola[$_.hash]
    } })
  $grupos = @{ bajando = 0; trabadas = 0; enCola = 0; pausadas = 0; compartiendo = 0 }
  foreach ($t in $tor) {
    switch -Regex ($t.state) {
      '^(downloading|forcedDL|metaDL|forcedMetaDL|checkingDL|allocating|moving)$' { $grupos.bajando++ }
      '^stalledDL$' { $grupos.trabadas++ }
      '^queuedDL$' { $grupos.enCola++ }
      '^(pausedDL|stoppedDL|error|missingFiles)$' { $grupos.pausadas++ }
      '^(uploading|forcedUP|stalledUP|queuedUP|checkingUP)$' { $grupos.compartiendo++ }
    }
  }

  # --- Red: velocidad de la placa fisica (diferencia contra la medicion anterior) ---
  $red = $null
  $ad = Get-Placa
  if ($ad) {
    $st = $ad.GetIPStatistics()
    $ahora = Get-Date
    $red = [ordered]@{ placa = $ad.Name; enlace = $ad.Speed; bajada = $null; subida = $null }
    if ($RedPrevia.Nombre -eq $ad.Name) {
      $seg = ($ahora - $RedPrevia.Fecha).TotalSeconds
      if ($seg -gt 0) {
        $red.bajada = [math]::Max(0, [math]::Round(($st.BytesReceived - $RedPrevia.Rx) / $seg))
        $red.subida = [math]::Max(0, [math]::Round(($st.BytesSent - $RedPrevia.Tx) / $seg))
      }
    }
    $RedPrevia.Nombre = $ad.Name; $RedPrevia.Fecha = $ahora; $RedPrevia.Rx = $st.BytesReceived; $RedPrevia.Tx = $st.BytesSent
  }

  # --- Quien esta mirando algo en Jellyfin ---
  $repro = @()
  try {
    $repro = @(Api jellyfin 'Sessions?ActiveWithinSeconds=300' 'GET' $null 5 | Where-Object { $_.NowPlayingItem } | ForEach-Object {
      $ip = "$($_.RemoteEndPoint)"
      [ordered]@{
        usuario = $_.UserName; cliente = $_.Client; dispositivo = $_.DeviceName
        titulo = $(if ($_.NowPlayingItem.SeriesName) { "$($_.NowPlayingItem.SeriesName) - $($_.NowPlayingItem.Name)" } else { $_.NowPlayingItem.Name })
        metodo = $_.PlayState.PlayMethod; pausado = [bool]$_.PlayState.IsPaused
        # En casa = red local, la propia PC o la red interna de Docker (Seerr)
        remoto = -not ((Test-EnRed $ip $cfg.RedLocal) -or $ip -like '127.*' -or $ip -eq '::1' -or (Test-EnRed $ip '172.16.0.0/12'))
        bitrate = $(if ($_.TranscodingInfo) { $_.TranscodingInfo.Bitrate } else { $null })
      } })
  } catch {}

  $v = Get-Disco
  [ordered]@{
    generado = (Get-Date).ToString('s')
    servicios = $filas
    descargas = [ordered]@{
      ok = [bool]$tr
      bajada = $(if ($tr) { $tr.dl_info_speed } else { 0 }); subida = $(if ($tr) { $tr.up_info_speed } else { 0 })
      conexion = $(if ($tr) { $tr.connection_status } else { '' })
      total = $tor.Count; grupos = $grupos; activas = $activas
    }
    red = $red
    reproducciones = $repro
    disco = [ordered]@{ total = $v.Size; libre = $v.Libre; pct = [math]::Round(100 * ($v.Size - $v.Libre) / $v.Size); umbral = $UmbralDisco; guardian = (Get-Guardian) }
    trabajos = @(Get-TrabajosEnCurso)
  }
}

# ===================== Avisos de salud (cada 60 s) =====================
function Get-Salud {
  $items = New-Object System.Collections.Generic.List[object]
  $caidas = New-Object System.Collections.Generic.List[string]
  $versiones = [ordered]@{}
  # codigo = mensaje propio del panel (el texto lo pone la interfaz); sin codigo = mensaje de la app
  function Add-Item([string]$app, [string]$nivel, [string]$mensaje, [string]$codigo = '', $datos = $null, [string]$fuente = '', [string]$wiki = '') {
    $items.Add([ordered]@{ app = $app; nivel = $nivel; mensaje = $mensaje; codigo = $codigo; datos = $datos; fuente = $fuente; wiki = $wiki })
  }

  foreach ($app in 'radarr', 'sonarr', 'prowlarr') {
    try {
      $versiones[$app] = (Api $app 'system/status' 'GET' $null 5).version
      foreach ($h in @(Api $app 'health' 'GET' $null 10)) {
        $w = $h.wikiUrl; if ($w -and $w -isnot [string]) { $w = $w.fullUri }
        Add-Item $app $h.type $h.message '' $null $h.source $w
      }
    } catch { $caidas.Add($app) }
  }

  try {
    $versiones.bazarr = (Api bazarr 'system/status' 'GET' $null 5).data.bazarr_version
    foreach ($h in @((Api bazarr 'system/health' 'GET' $null 10).data)) { if ($h) { Add-Item 'bazarr' 'warning' ('{0}: {1}' -f $h.object, $h.issue) } }
    foreach ($p in @((Api bazarr 'providers' 'GET' $null 10).data)) {
      if ($p -and $p.status -ne 'Good') { Add-Item 'bazarr' 'warning' '' 'bazarr-proveedor' ([ordered]@{ nombre = $p.name; estado = $p.status; reintento = $p.retry }) }
    }
  } catch { $caidas.Add('bazarr') }

  try {
    $i = Api jellyfin 'System/Info' 'GET' $null 5
    $versiones.jellyfin = $i.Version
    if ($i.HasPendingRestart) { Add-Item 'jellyfin' 'warning' '' 'jf-reinicio' }
    if ($i.HasUpdateAvailable) { Add-Item 'jellyfin' 'notice' '' 'jf-actualizacion' }
    # Intentos de login fallidos en las ultimas 24 h (Jellyfin y Seerr usan el mismo login, y estan en internet por zrok)
    $desde = (Get-Date).AddHours(-24).ToUniversalTime().ToString('o')
    $fallidos = @((Api jellyfin "System/ActivityLog/Entries?limit=500&minDate=$desde" 'GET' $null 10).Items | Where-Object { $_.Type -eq 'AuthenticationFailed' })
    if ($fallidos.Count) {
      $ips = @($fallidos | ForEach-Object { if ($_.ShortOverview -match '(\d{1,3}(\.\d{1,3}){3}|[0-9a-f:]{6,})\s*$') { $matches[1] } } | Group-Object | Sort-Object Count -Descending | Select-Object -First 5 | ForEach-Object { [ordered]@{ ip = $_.Name; veces = $_.Count } })
      Add-Item 'jellyfin' $(if ($fallidos.Count -ge 5) { 'warning' } else { 'notice' }) '' 'jf-logins' ([ordered]@{ cantidad = $fallidos.Count; ultimo = $fallidos[0].Date; ips = $ips })
    }
  } catch { $caidas.Add('jellyfin') }

  try {
    $s = Api seerr 'status' 'GET' $null 5
    $versiones.seerr = $s.version
    if ($s.restartRequired) { Add-Item 'seerr' 'warning' '' 'seerr-reinicio' }
    if ($s.updateAvailable) { Add-Item 'seerr' 'notice' '' 'seerr-actualizacion' }
  } catch { $caidas.Add('seerr') }

  try { $versiones.qbittorrent = "$(Api qbit 'app/version' 'GET' $null 5)" } catch { $caidas.Add('qbittorrent') }

  # Ultimo chequeo de las tareas SYSTEM de Mantenimiento-Media.ps1
  $ue = 'C:\ProgramData\MediaStack\ultimo-estado.json'
  if (Test-Path -LiteralPath $ue) {
    try {
      $j = Get-Content -LiteralPath $ue -Raw -Encoding UTF8 | ConvertFrom-Json
      $edad = ((Get-Date) - [datetime]$j.Fecha).TotalDays
      if ($edad -gt 8) { Add-Item 'mantenimiento' 'warning' '' 'mant-viejo' ([ordered]@{ fecha = $j.Fecha }) }
      foreach ($r in @($j.Resultados | ForEach-Object { $_ } | Where-Object { -not $_.Ok })) {
        Add-Item 'mantenimiento' 'warning' '' 'mant-falla' ([ordered]@{ que = $r.Que; detalle = $r.Detalle; fecha = $j.Fecha })
      }
    } catch {}
  } else { Add-Item 'mantenimiento' 'notice' '' 'mant-nunca' }

  # Descargas con problemas en la cola de Radarr y Sonarr
  $cola = New-Object System.Collections.Generic.List[object]
  foreach ($app in 'radarr', 'sonarr') {
    try {
      foreach ($r in @((Api $app 'queue?pageSize=200' 'GET' $null 10).records)) {
        if ($r.trackedDownloadStatus -in 'warning', 'error' -or $r.status -eq 'warning' -or $r.errorMessage) {
          $cola.Add([ordered]@{
            app = $app; titulo = $r.title; estado = $r.trackedDownloadState; nivel = $(if ($r.trackedDownloadStatus -eq 'error') { 'error' } else { 'warning' })
            mensajes = @(@($r.statusMessages | ForEach-Object { $_.messages } | ForEach-Object { $_ }) + @($r.errorMessage) | Where-Object { $_ } | Select-Object -Unique)
          })
        }
      }
    } catch {}
  }

  # Indexadores en pausa por fallas (se pueden reintentar desde el panel).
  # Prowlarr tiene indexerstatus; Radarr y Sonarr no, asi que se sacan del aviso de salud
  $idx = New-Object System.Collections.Generic.List[object]
  try {
    $nombres = @{}
    Api prowlarr 'indexer' 'GET' $null 10 | ForEach-Object { $nombres[[int]$_.id] = $_.name }
    foreach ($st in @(Api prowlarr 'indexerstatus' 'GET' $null 10)) {
      if (-not $st -or -not $nombres.ContainsKey([int]$st.indexerId)) { continue }
      $hasta = $(if ($st.disabledTill) { [datetime]$st.disabledTill } else { $null })
      $idx.Add([ordered]@{
        app = 'prowlarr'; id = [int]$st.indexerId; nombre = $nombres[[int]$st.indexerId]
        hasta = $st.disabledTill; enPausa = [bool]($hasta -and $hasta -gt (Get-Date))
        desde = $st.initialFailure; ultimaFalla = $st.mostRecentFailure
      })
    }
  } catch {}
  foreach ($app in 'radarr', 'sonarr') {
    $avisos = @($items | Where-Object { $_.app -eq $app -and $_.fuente -match '^Indexer(LongTerm)?StatusCheck$' })
    if (-not $avisos) { continue }
    try {
      $porNombre = @{}
      Api $app 'indexer' 'GET' $null 10 | ForEach-Object { $porNombre[$_.name] = [int]$_.id }
      foreach ($av in $avisos) {
        foreach ($n in ($av.mensaje -replace '^[^:]*:\s*', '') -split ',\s*') {
          if ($porNombre.ContainsKey($n) -and -not ($idx | Where-Object { $_.app -eq $app -and $_.nombre -eq $n })) {
            $idx.Add([ordered]@{ app = $app; id = $porNombre[$n]; nombre = $n; hasta = $null; enPausa = $true; largo = ($av.fuente -like '*LongTerm*') })
          }
        }
      }
    } catch {}
  }

  $null = Get-Cacheado 'zrok' 120 { Test-Tuneles }
  [ordered]@{ generado = (Get-Date).ToString('s'); items = $items; cola = $cola; indexadores = $idx; versiones = $versiones; caidas = $caidas }
}

# ===================== Diagnostico: problemas que ya pasaron y pueden volver =====================
function Get-Diagnostico {
  $l = New-Object System.Collections.Generic.List[object]
  function Chequeo([string]$id, [scriptblock]$sb) {
    try { $r = @(& $sb); $l.Add([ordered]@{ id = $id; estado = $r[0]; datos = $r[1] }) }
    catch { $l.Add([ordered]@{ id = $id; estado = 'error'; datos = @{ error = $_.Exception.Message } }) }
  }

  Chequeo 'cuentas' {
    $mal = @(); $faltan = @()
    foreach ($s in $Servicios) {
      $w = Get-CimInstance Win32_Service -Filter "Name='$($s.Servicio)'"
      if (-not $w) { $faltan += $s.Nombre }
      elseif ($w.StartName -ne $s.Cuenta) { $mal += [ordered]@{ id = $s.Id; nombre = $s.Nombre; actual = $w.StartName; esperada = $s.Cuenta } }
    }
    $(if ($faltan -or $mal) { 'falla' } else { 'ok' }), @{ mal = $mal; faltan = $faltan }
  }

  Chequeo 'puertos' {
    # Se prueba conectando, no leyendo la tabla de puertos: sin administrador esa tabla sale incompleta
    # (faltaban puertos que si respondian). Escucha = acepta en 127.0.0.1; expuesto = tambien acepta en una IP de la red.
    function Test-Conecta([string]$ip, [int]$puerto) {
      $dir = [System.Net.IPAddress]::Parse($ip)
      $c = New-Object System.Net.Sockets.TcpClient($dir.AddressFamily)
      try { $a = $c.BeginConnect($dir, $puerto, $null, $null); ($a.AsyncWaitHandle.WaitOne(700) -and $c.Connected) }
      catch { $false } finally { $c.Close() }
    }
    $ipsRed = @([System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
      Where-Object { $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -ne 'Loopback' } |
      ForEach-Object { $_.GetIPProperties().UnicastAddresses } |
      Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and -not $_.Address.ToString().StartsWith('169.254.') } |
      ForEach-Object { $_.Address.ToString() } | Select-Object -Unique)
    $expuestos = @(); $sinEscuchar = @()
    foreach ($p in $PuertosLocales) {
      if (-not $p.P) { continue }
      $redes = @($ipsRed | Where-Object { Test-Conecta $_ $p.P })
      foreach ($ip in $redes) { $expuestos += [ordered]@{ app = $p.App; puerto = $p.P; direccion = $ip } }
      if (-not $redes -and -not (Test-Conecta '127.0.0.1' $p.P) -and -not (Test-Conecta '::1' $p.P)) { $sinEscuchar += $p.App }
    }
    $(if ($expuestos) { 'falla' } elseif ($sinEscuchar) { 'aviso' } else { 'ok' }), @{ expuestos = $expuestos; sinEscuchar = $sinEscuchar }
  }

  Chequeo 'qbit-copia' {
    $propias = Get-QbitPropias
    $(if ($propias.Count) { 'falla' } else { 'ok' }), @{ propias = @($propias) }
  }

  Chequeo 'qbit-conexion' {
    $tr = Api qbit 'transfer/info' 'GET' $null 5
    $(if ($tr.connection_status -eq 'connected') { 'ok' } elseif ($tr.connection_status -eq 'firewalled') { 'info' } else { 'falla' }), @{ estado = $tr.connection_status; dht = $tr.dht_nodes }
  }

  Chequeo 'clientes-descarga' {
    $fallas = @()
    foreach ($app in 'radarr', 'sonarr') {
      $nom = @{}; Api $app 'downloadclient' | ForEach-Object { $nom[[int]$_.id] = $_.name }
      foreach ($t in @(Api $app 'downloadclient/testall' 'POST' $null 30)) {
        if ($t -and -not $t.isValid) { $fallas += [ordered]@{ app = $app; nombre = $nom[[int]$t.id]; error = (@($t.validationFailures | ForEach-Object { $_.errorMessage }) -join '; ') } }
      }
    }
    $(if ($fallas) { 'falla' } else { 'ok' }), @{ fallas = $fallas }
  }

  Chequeo 'prowlarr-apps' {
    $nom = @{}; Api prowlarr 'applications' | ForEach-Object { $nom[[int]$_.id] = $_.name }
    $fallas = @()
    foreach ($t in @(Api prowlarr 'applications/testall' 'POST' $null 30)) {
      if ($t -and -not $t.isValid) { $fallas += [ordered]@{ nombre = $nom[[int]$t.id]; error = (@($t.validationFailures | ForEach-Object { $_.errorMessage }) -join '; ') } }
    }
    $(if ($fallas) { 'falla' } else { 'ok' }), @{ fallas = $fallas; apps = @($nom.Values) }
  }

  Chequeo 'seerr-conexiones' {
    $dd = [bool](Get-Process 'Docker Desktop' -ErrorAction SilentlyContinue)
    $cs = [string]$cfg.Seerr.Contenedor
    $ins = Invoke-Docker inspect -f '{{.State.Status}}' $cs
    $destinos = @()
    if ($ins.Ok -and $ins.Salida -eq 'running') {
      foreach ($d in @(@{ n = 'Radarr'; u = "http://host.docker.internal:$($P.Radarr)/ping" }, @{ n = 'Sonarr'; u = "http://host.docker.internal:$($P.Sonarr)/ping" }, @{ n = 'Jellyfin'; u = "http://host.docker.internal:$($P.Jellyfin)/health" })) {
        $r = Invoke-Docker exec $cs wget -q -T 5 -O- $d.u
        $destinos += [ordered]@{ nombre = $d.n; ok = $r.Ok }
      }
    }
    $estado = $(if (-not $ins.Ok -or $ins.Salida -ne 'running') { 'falla' } elseif ($destinos | Where-Object { -not $_.ok }) { 'falla' } else { 'ok' })
    $estado, @{ docker = $dd; motor = $ins.Ok; contenedor = $(if ($ins.Ok) { $ins.Salida } else { '' }); destinos = $destinos }
  }

  # FlareSolverr resuelve el desafio de Cloudflare para algunos indexadores; su Chrome interno a veces se cae
  Chequeo 'flaresolverr' {
    $ins = Invoke-Docker inspect -f '{{.State.Status}}|{{.State.StartedAt}}' flaresolverr
    if (-not $ins.Ok -and $ins.Salida -match 'No such') { return 'ok', @{ existe = $false } }
    $usan = @()
    try {
      $tag = @(Api prowlarr 'tag' | Where-Object { $_.label -eq 'flaresolverr' } | ForEach-Object { [int]$_.id })
      if ($tag) { $usan = @(Api prowlarr 'indexer' | Where-Object { @($_.tags | Where-Object { [int]$_ -in $tag }).Count } | ForEach-Object { $_.name }) }
    } catch {}
    if (-not $ins.Ok) { return 'falla', @{ existe = $true; corriendo = $false; contenedor = ''; usan = $usan } }
    $estadoC, $desde = $ins.Salida -split '\|'
    # docker logs escribe los logs del contenedor por stderr: Invoke-Docker junta los dos
    $cuenta = {
      param($lineas)
      @{
        ok = @($lineas | Where-Object { $_ -match 'POST http://\S+/v1 200' }).Count
        error = @($lineas | Where-Object { $_ -match 'POST http://\S+/v1 500' }).Count
        chrome = @($lineas | Where-Object { $_ -match 'cannot connect to chrome|chrome not reachable|session not created' }).Count
      }
    }
    $h24 = & $cuenta @((Invoke-Docker logs --since 24h flaresolverr).Salida -split "`n")
    $h1 = & $cuenta @((Invoke-Docker logs --since 1h flaresolverr).Salida -split "`n")
    $responde = Test-Url 'http://127.0.0.1:8191/'
    $estado = $(if ($estadoC -ne 'running' -or -not $responde) { 'falla' } elseif ($h1.chrome -or ($h1.error -and $h1.error -ge $h1.ok)) { 'falla' } elseif ($h24.error) { 'aviso' } else { 'ok' })
    $estado, @{ existe = $true; corriendo = ($estadoC -eq 'running'); contenedor = $estadoC; desde = $desde; responde = $responde; h1 = $h1; h24 = $h24; usan = $usan }
  }

  Chequeo 'minseeders' {
    $bajos = @()
    foreach ($i in @(Api radarr 'indexer')) {
      $f = $i.fields | Where-Object name -eq 'minimumSeeders'
      if ($f -and [int]$f.value -lt 5) { $bajos += [ordered]@{ id = $i.id; nombre = $i.name; valor = [int]$f.value } }
    }
    $(if ($bajos) { 'aviso' } else { 'ok' }), @{ bajos = $bajos }
  }

  Chequeo 'jellyfin-red' {
    try { $n = Api jellyfin 'System/Configuration/network' 'GET' $null 5 }
    catch {
      $cod = $(if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 })
      return 'falla', @{ key = $false; codigo = $cod }
    }
    $c = Api jellyfin 'System/Configuration' 'GET' $null 5
    $lan = @($n.LocalNetworkSubnets); $prox = @($n.KnownProxies)
    # 10.0.0.0/8 = los servidores de zrok, solo hace falta si el acceso remoto esta habilitado
    # 100.64.0.0/10 = la tailnet (si esta Tailscale): lo que entra por ahi es de casa, sin el limite de afuera
    $tailnet = $(if (Test-Path -LiteralPath 'C:\Program Files\Tailscale\tailscale.exe') { '100.64.0.0/10' })
    $faltan = @(@($cfg.RedLocal, '127.0.0.0/8', $tailnet) | Where-Object { $_ -and $_ -notin $lan }) + @(@($(if ($cfg.Zrok.Habilitado) { '10.0.0.0/8' })) | Where-Object { $_ -and $_ -notin $prox })
    $sinLimite = (-not $c.RemoteClientBitrateLimit)
    $(if ($faltan) { 'falla' } elseif ($sinLimite) { 'aviso' } else { 'ok' }), @{ key = $true; lan = $lan; proxies = $prox; faltan = $faltan; bitrate = $c.RemoteClientBitrateLimit }
  }

  Chequeo 'ip-fija' {
    $ips = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.InterfaceAlias -notlike 'vEthernet*' })
    $fija = $(if ($IpFija) { $ips | Where-Object IPAddress -eq $IpFija | Select-Object -First 1 })
    $(if (-not $IpFija) { 'info' } elseif ($fija -and $fija.PrefixOrigin -eq 'Manual') { 'ok' } elseif ($fija) { 'aviso' } else { 'falla' }), @{
      esperada = $IpFija; origen = $(if ($fija) { [string]$fija.PrefixOrigin } else { '' })
      actuales = @($ips | ForEach-Object { [ordered]@{ ip = $_.IPAddress; placa = $_.InterfaceAlias; origen = [string]$_.PrefixOrigin } })
    }
  }

  Chequeo 'dns' {
    $alias = $(if ($IpFija) { (Get-NetIPAddress -IPAddress $IpFija -ErrorAction SilentlyContinue | Select-Object -First 1).InterfaceAlias })
    if (-not $alias) { $alias = (Get-NetAdapter -Physical | Where-Object Status -eq 'Up' | Select-Object -First 1).Name }
    $serv = @((Get-DnsClientServerAddress -InterfaceAlias $alias -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $ok = $true
    # El nombre de un tunel propio: es lo que zrok tiene que resolver para reconectarse
    $nombre = $(if ($Tuneles) { ([uri]$Tuneles[0].Url).Host } else { 'one.one.one.one' })
    try { $null = Resolve-DnsName -Name $nombre -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop } catch { $ok = $false }
    $ms = $sw.ElapsedMilliseconds
    $(if (-not $ok) { 'falla' } elseif ($ms -gt 2000 -or $serv.Count -lt 2) { 'aviso' } else { 'ok' }), @{ servidores = $serv; ms = $ms; resuelve = $ok; placa = $alias; nombre = $nombre }
  }

  Chequeo 'zrok' {
    if (-not $Tuneles.Count) { return 'ok', @{ habilitado = $false; procesos = 0; tuneles = @() } }
    $pub = Get-Cacheado 'zrok' 0 { Test-Tuneles } $true
    $desde = (Get-Date).ToUniversalTime().AddHours(-24)
    $tun = @()
    foreach ($t in $Tuneles) {
      $err = 0; $dns = 0; $r429 = 0
      foreach ($linea in @(Get-Content -LiteralPath $t.Log -Tail 800 -ErrorAction SilentlyContinue)) {
        if ($linea -notmatch '"time":"([^"]+)"') { continue }
        try { if ([datetime]::Parse($matches[1]).ToUniversalTime() -lt $desde) { continue } } catch { continue }
        if ($linea -match '"level":"error"') { $err++ }
        if ($linea -match 'no such host') { $dns++ }
        if ($linea -match '\b429\b|Too Many Requests') { $r429++ }
      }
      $p = $pub[$t.Nombre]
      $i = Get-Interruptor $t.App
      $apagado = [bool]($i -and -not $i.prendido)
      $tun += [ordered]@{ app = $t.App; url = $t.Url; apagado = $apagado; hasta = $(if ($i) { $i.hasta } else { $null }); ok = [bool]($apagado -or ($p -and $p.ok)); codigo = $(if ($p) { $p.codigo } else { 0 }); ms = $(if ($p) { $p.ms } else { $null }); errores = $err; dns = $dns; r429 = $r429 }
    }
    $proc = @(Get-Process zrok2 -ErrorAction SilentlyContinue).Count
    $estado = $(if ($tun | Where-Object { -not $_.ok }) { 'falla' } elseif ($tun | Where-Object { $_.r429 -or $_.dns }) { 'aviso' } else { 'ok' })
    $estado, @{ procesos = $proc; tuneles = $tun }
  }

  Chequeo 'mantenimiento' {
    $ue = 'C:\ProgramData\MediaStack\ultimo-estado.json'
    if (-not (Test-Path -LiteralPath $ue)) { return 'aviso', @{ existe = $false } }
    $j = Get-Content -LiteralPath $ue -Raw -Encoding UTF8 | ConvertFrom-Json
    $edad = [math]::Round(((Get-Date) - [datetime]$j.Fecha).TotalHours)
    $fallas = @($j.Resultados | ForEach-Object { $_ } | Where-Object { -not $_.Ok } | ForEach-Object { [ordered]@{ que = $_.Que; detalle = $_.Detalle } })
    $(if ($fallas) { 'aviso' } elseif ($edad -gt 192) { 'aviso' } else { 'ok' }), @{ existe = $true; fecha = $j.Fecha; modo = $j.Modo; horas = $edad; fallas = $fallas }
  }

  Chequeo 'bazarr-proveedores' {
    $p = @((Api bazarr 'providers' 'GET' $null 10).data | Where-Object { $_ })
    $os = $p | Where-Object name -eq 'opensubtitlescom'
    $(if (-not $os) { 'falla' } elseif ($os.status -ne 'Good') { 'aviso' } else { 'ok' }), @{ proveedores = @($p | ForEach-Object { [ordered]@{ nombre = $_.name; estado = $_.status; reintento = $_.retry } }) }
  }

  Chequeo 'disco' {
    $v = Get-Disco
    $pct = [math]::Round(100 * ($v.Size - $v.Libre) / $v.Size)
    $g = Get-Guardian
    $estado = $(if ($g.instalado -and $g.pausado) { 'falla' } elseif ($pct -ge $UmbralDisco -or -not $g.instalado -or -not $g.alDia) { 'aviso' } else { 'ok' })
    $estado, @{ pct = $pct; umbral = $UmbralDisco; libre = $v.Libre; guardian = $g }
  }

  # Scripts que las tareas SYSTEM ejecutan: si media (qBittorrent) o LocalService pueden modificarlos,
  # una descarga maliciosa podria terminar corriendo como SYSTEM
  Chequeo 'permisos-scripts' {
    $sids = @{ 'S-1-5-19' = 'LocalService' }
    $ud = [string]$cfg.UsuarioDescargas
    try { $sids[(New-Object Security.Principal.NTAccount($ud)).Translate([Security.Principal.SecurityIdentifier]).Value] = $ud } catch {}
    $escritura = [Security.AccessControl.FileSystemRights]'WriteData, AppendData, Delete, ChangePermissions, TakeOwnership'
    $mal = @()
    foreach ($f in 'Mantenimiento-Media.ps1', 'Reporte-Espacio.ps1') {
      $ruta = Join-Path $Raiz $f
      if (-not (Test-Path -LiteralPath $ruta)) { continue }
      $quien = @((Get-Acl -LiteralPath $ruta).Access | Where-Object {
          $_.AccessControlType -eq 'Allow' -and ($_.FileSystemRights -band $escritura) -and
          $sids.ContainsKey($(try { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } catch { '' }))
        } | ForEach-Object { $sids[$_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value] } | Select-Object -Unique)
      if ($quien) { $mal += [ordered]@{ archivo = $f; cuentas = $quien } }
    }
    # Crear archivos en la raiz: un powershell.exe falso ahi lo ejecutarian los .bat antes que el de Windows
    $sids['S-1-5-32-545'] = 'Usuarios'
    $crean = @((Get-Acl -LiteralPath $Raiz).Access | Where-Object {
        $_.AccessControlType -eq 'Allow' -and $_.PropagationFlags -ne 'InheritOnly' -and
        ($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]'CreateFiles, AppendData') -and
        $sids.ContainsKey($(try { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } catch { '' }))
      } | ForEach-Object { $sids[$_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value] } | Select-Object -Unique)
    if ($crean) { $mal += [ordered]@{ archivo = "$Raiz (crear archivos en la raiz)"; cuentas = $crean } }
    $(if ($mal) { 'aviso' } else { 'ok' }), @{ archivos = $mal }
  }

  Chequeo 'firewall' {
    $reglas = @(Get-NetFirewallRule -DisplayName 'NzbDrone', 'Bazarr' -ErrorAction SilentlyContinue | Where-Object { $_.Enabled -eq 'True' -and $_.Direction -eq 'Inbound' } | ForEach-Object { $_.DisplayName } | Select-Object -Unique)
    $(if ($reglas) { 'info' } else { 'ok' }), @{ reglas = $reglas }
  }

  [ordered]@{ generado = (Get-Date).ToString('s'); chequeos = $l }
}

# ===================== Espacio y candidatos =====================
function Get-Clave($f) { '{0}|{1}|{2}' -f $f.App, $f.Id, $f.Temporada }
function Get-TamDir([string]$ruta) {
  [double]((Get-ChildItem -LiteralPath $ruta -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum)
}
function Get-Espacio([bool]$forzar) {
  $v = Get-Disco
  $carpetas = Get-Cacheado 'carpetas' 900 { [ordered]@{ peliculas = Get-TamDir $cfg.RutaPeliculas; series = Get-TamDir $cfg.RutaSeries; descargas = Get-TamDir $cfg.RutaDescargas } } $forzar
  $filas = @(); $fecha = $null
  if (Test-Path -LiteralPath $ArchCsv) {
    $fecha = (Get-Item -LiteralPath $ArchCsv).LastWriteTime.ToString('s')
    $filas = @(Import-Csv -LiteralPath $ArchCsv -Encoding UTF8 | ForEach-Object {
      [ordered]@{
        # Como SYSTEM (mantenimiento semanal) el CSV sale con coma decimal: se aceptan las dos
        clave = Get-Clave $_; tipo = $_.Tipo; titulo = $_.Titulo; temporada = $_.Temporada
        gb = [double]::Parse(("$($_.GB)" -replace ',', '.'), [Globalization.CultureInfo]::InvariantCulture)
        agregado = $_.Agregado; vistoPor = $_.VistoPor; ultimoVisto = $_.UltimoVisto; candidato = ($_.Candidato -eq 'True')
      } })
  }
  $borrados = @()
  $logB = Join-Path $Raiz 'borrados-log.csv'
  if (Test-Path -LiteralPath $logB) { $borrados = @(Import-Csv -LiteralPath $logB -Encoding UTF8 | Select-Object -Last 8 | ForEach-Object { [ordered]@{ fecha = $_.Fecha; tipo = $_.Tipo; titulo = $_.Titulo; temporada = $_.Temporada; gb = $_.GB } }) }
  [ordered]@{
    total = $v.Size; libre = $v.Libre; pct = [math]::Round(100 * ($v.Size - $v.Libre) / $v.Size); umbral = $UmbralDisco
    carpetas = $carpetas; csvFecha = $fecha; filas = $filas; borrados = $borrados
  }
}

# ===================== Amenazas: descargas falsas o peligrosas =====================
# Releases falsos traen un ejecutable o un comprimido en vez del video (paso con .zip, .scr y .exe).
# qBittorrent los frena con excluded_file_names (quedan al 0% con prioridad 0); aca se listan para
# sacarlos de la cola y bloquearlos, asi la app busca otra version.
$ExtPeligrosas = @('exe', 'scr', 'lnk', 'bat', 'cmd', 'com', 'pif', 'vbs', 'js', 'msi', 'zip', 'zipx', 'rar', '7z', 'iso', 'ps1', 'hta', 'jar')
$PatronNombrePeligroso = 'Self[ ._-]?Extract|\bpassw(or)?d(ed)?\b'
$PatronColaPeligrosa = 'unsupported extension|No files found are eligible|potentially dangerous|executable'

function Test-ExtPeligrosa([string]$nombre) { $ExtPeligrosas -contains ([IO.Path]::GetExtension($nombre).TrimStart('.').ToLower()) }

# downloadId (minusculas) -> item de la cola de Radarr o Sonarr
function Get-ColaPorDescarga {
  $cola = @{}
  $ahora = (Get-Date).ToUniversalTime()
  foreach ($app in 'radarr', 'sonarr') {
    $extra = $(if ($app -eq 'sonarr') { '&includeEpisode=true' } else { '&includeMovie=true' })
    try {
      foreach ($r in @((Api $app "queue?pageSize=500$extra" 'GET' $null 10).records)) {
        if (-not $r.downloadId) { continue }
        # Lo pedido todavia no salio: episodio con fecha de emision futura o pelicula anunciada (ni en cines).
        # Un release "completo" de algo que no salio es el falso tipico (titulo normal, .exe/.scr adentro).
        $sale = $null; $noSalio = $false
        if ($app -eq 'sonarr' -and $r.episode -and $r.episode.airDateUtc) {
          $sale = ([datetime]$r.episode.airDateUtc).ToUniversalTime(); $noSalio = $sale -gt $ahora
        } elseif ($app -eq 'radarr' -and $r.movie) {
          $noSalio = [string]$r.movie.status -in 'announced', 'tba'
          if ($r.movie.inCinemas) { $sale = ([datetime]$r.movie.inCinemas).ToUniversalTime() }
        }
        $cola[$r.downloadId.ToLower()] = [ordered]@{
          app = $app; id = [int]$r.id; titulo = $r.title; estado = $r.trackedDownloadState
          mensajes = @(@($r.statusMessages | ForEach-Object { $_.messages } | ForEach-Object { $_ }) + @($r.errorMessage) | Where-Object { $_ } | Select-Object -Unique)
          noSalio = $noSalio; sale = $(if ($sale) { $sale.ToLocalTime().ToString('s') } else { $null }); indexador = [string]$r.indexer
        }
      }
    } catch {}
  }
  $cola
}

# Torrent "trabado": sin bajar nada (sin metadata o sin fuentes) hace mas de estas horas
$HorasTrabado = 48
$EstadosTrabado = @('metaDL', 'forcedMetaDL', 'stalledDL', 'error', 'missingFiles')

function Get-Amenazas {
  $cola = Get-ColaPorDescarga
  $torrents = New-Object System.Collections.Generic.List[object]
  $vistos = @{}
  $okQbit = $true
  try { $tor = @(Api qbit 'torrents/info' 'GET' $null 10) } catch { $tor = @(); $okQbit = $false }

  # 1) Torrents de radarr y sonarr con archivos peligrosos o nombre sospechoso
  foreach ($t in $tor | Where-Object { $_.category -in 'radarr', 'sonarr' }) {
    $malos = @()
    try { $malos = @(Api qbit "torrents/files?hash=$($t.hash)" 'GET' $null 10 | Where-Object { Test-ExtPeligrosa $_.name }) } catch {}
    $nombre = $t.name -match $PatronNombrePeligroso
    if (-not $malos.Count -and -not $nombre) { continue }
    $enDisco = @($malos | Where-Object { $_.progress -gt 0 })
    $q = $cola[$t.hash.ToLower()]
    $torrents.Add([ordered]@{
      hash = $t.hash; nombre = $t.name; categoria = $t.category; estadoTorrent = $t.state; progreso = [math]::Round($t.progress * 100, 1)
      # en-disco: algo ya se bajo; bloqueado: qBittorrent lo excluyo y no bajo nada; nombre: solo el nombre es sospechoso
      situacion = $(if ($enDisco.Count -or ($nombre -and $t.progress -gt 0)) { 'en-disco' } elseif ($malos.Count) { 'bloqueado' } else { 'nombre' })
      archivos = @($malos | Select-Object -First 5 | ForEach-Object { [ordered]@{ nombre = $_.name; tamano = $_.size; progreso = [math]::Round($_.progress * 100, 1); prioridad = $_.priority } })
      motivoNombre = [bool]$nombre
      cola = $q
    })
    $vistos[$t.hash.ToLower()] = $true
  }

  # 2) Items de la cola que la app no pudo importar por archivos raros (y que no salieron arriba)
  foreach ($k in $cola.Keys) {
    $q = $cola[$k]
    if ($vistos.ContainsKey($k) -or $q.estado -notin 'importPending', 'importBlocked') { continue }
    if (-not ($q.mensajes -match $PatronColaPeligrosa)) { continue }
    $t = $tor | Where-Object { $_.hash -eq $k } | Select-Object -First 1
    $torrents.Add([ordered]@{
      hash = $k; nombre = $(if ($t) { $t.name } else { $q.titulo }); categoria = $(if ($t) { $t.category } else { $q.app }); estadoTorrent = $(if ($t) { $t.state } else { '' })
      progreso = $(if ($t) { [math]::Round($t.progress * 100, 1) } else { $null }); situacion = 'cola'; archivos = @(); motivoNombre = $false; cola = $q
    })
    $vistos[$k] = $true
  }

  # 2b) Descargas de algo que todavia no salio, o trabadas hace mas de $HorasTrabado horas sin bajar nada
  $ahoraUnix = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  foreach ($t in $tor | Where-Object { $_.category -in 'radarr', 'sonarr' -and $_.progress -lt 1 }) {
    $k = $t.hash.ToLower()
    if ($vistos.ContainsKey($k)) { continue }
    $q = $cola[$k]
    $ultimo = [Math]::Max([int64]$t.added_on, [int64]$t.last_activity)
    $horas = [math]::Round(($ahoraUnix - $ultimo) / 3600, 1)
    $trabado = $t.state -in $EstadosTrabado -and $t.dlspeed -eq 0 -and $horas -ge $HorasTrabado
    $noSalio = $q -and $q.noSalio
    if (-not $trabado -and -not $noSalio) { continue }
    $torrents.Add([ordered]@{
      hash = $t.hash; nombre = $t.name; categoria = $t.category; estadoTorrent = $t.state; progreso = [math]::Round($t.progress * 100, 1)
      situacion = $(if ($noSalio) { 'no-salio' } else { 'trabado' }); archivos = @(); motivoNombre = $false; cola = $q
      horasSinActividad = $horas; semillas = [int]$t.num_seeds
    })
    $vistos[$k] = $true
  }

  # 3) Archivos peligrosos que ya estan en Descargas (Get-ChildItem -Include no filtra bien en 5.1: se filtra por Extension)
  $archivos = @(Get-ChildItem -LiteralPath $cfg.RutaDescargas -Recurse -File -Force -ErrorAction SilentlyContinue |
      Where-Object { Test-ExtPeligrosa $_.Name } | Select-Object -First 50 | ForEach-Object {
        [ordered]@{ ruta = $_.FullName; tamano = $_.Length; fecha = $_.LastWriteTime.ToString('s') } })

  # 4) Lo que Windows Defender detecto adentro de la carpeta del servidor (ultimos 30 dias)
  $defender = @()
  try {
    $nombres = @{}
    Get-MpThreat -ErrorAction Stop | ForEach-Object { $nombres[[string]$_.ThreatID] = $_.ThreatName }
    $raizMin = $Raiz.ToLower().TrimEnd('\') + '\'
    $defender = @(Get-MpThreatDetection -ErrorAction Stop | Where-Object { $_.InitialDetectionTime -gt (Get-Date).AddDays(-30) } | ForEach-Object {
        $d = $_
        foreach ($r in @($d.Resources)) {
          $ruta = ($r -replace '^[a-z]+:_', '')
          if ($ruta.ToLower().StartsWith($raizMin)) {
            [ordered]@{ ruta = $ruta; amenaza = $nombres[[string]$d.ThreatID]; fecha = $d.InitialDetectionTime.ToString('s'); accion = [string]$d.ActionSuccess }
          }
        }
      })
  } catch {}

  [ordered]@{ generado = (Get-Date).ToString('s'); okQbit = $okQbit; torrents = $torrents; archivos = $archivos; defender = $defender; extensiones = $ExtPeligrosas; horasTrabado = $HorasTrabado }
}

# Quitar y bloquear: solo torrents que Get-Amenazas marca en este momento (no cualquier hash que llegue)
function Remove-Amenaza([string]$hash) {
  $hash = $hash.ToLower()
  if ($hash -notmatch '^[0-9a-f]{40}$') { throw 'Hash invalido' }
  $am = Get-Amenazas
  $it = $am.torrents | Where-Object { $_.hash.ToLower() -eq $hash } | Select-Object -First 1
  if (-not $it) { return [ordered]@{ ok = $false; codigo = 'no-es-amenaza' } }
  if ($it.cola) {
    # La app lo saca de la cola, lo agrega a la lista de bloqueo, borra el torrent con sus archivos y busca otra version.
    # Si todavia no salio, no se busca ahora (traeria otro falso): el RSS lo agarra cuando salga de verdad.
    $esperar = $it.situacion -eq 'no-salio'
    $null = Api $it.cola.app "queue/$($it.cola.id)?removeFromClient=true&blocklist=true&skipRedownload=$($esperar.ToString().ToLower())" 'DELETE' $null 30
    Log "Amenaza ($($it.situacion)) quitada y bloqueada en $($it.cola.app): $($it.nombre)"
    return [ordered]@{ ok = $true; modo = 'cola'; app = $it.cola.app; nombre = $it.nombre; espera = $esperar }
  }
  $null = Invoke-RestMethod -Uri (Get-Local $P.qBittorrent '/api/v2/torrents/delete') -Method Post -Body @{ hashes = $hash; deleteFiles = 'true' } -TimeoutSec 15 -UseBasicParsing
  Log "Amenaza borrada de qBittorrent: $($it.nombre)"
  [ordered]@{ ok = $true; modo = 'qbit'; nombre = $it.nombre }
}

# ===================== Ingesta (carpeta "input") =====================
# La escribe el servicio de ingesta (modulo aparte). El panel solo la lee: el contenido viene de afuera
# del panel y la interfaz lo muestra como texto. Si el archivo no existe, el modulo no esta instalado.
$ArchIngesta = 'C:\ProgramData\MediaStack\ingesta-estado.json'
# "Ignorar" algo de _revisar: solo lo esconde en el panel (no mueve ni borra nada). Se guarda nombre + fecha del
# motivo: si la entrada vuelve a _revisar con otro motivo (por ejemplo, despues de reintentar), aparece de nuevo.
$ArchIgnorados = Join-Path $DirEstado 'ingesta-ignorados.json'
function Get-IgnoradosIngesta {
  if (-not (Test-Path -LiteralPath $ArchIgnorados)) { return @() }
  try { @(Get-Content -LiteralPath $ArchIgnorados -Raw -Encoding UTF8 | ConvertFrom-Json | ForEach-Object { $_ } | Where-Object { $_.nombre }) } catch { @() }
}
function Get-Ingesta {
  $r = [ordered]@{ generado = (Get-Date).ToString('s'); instalado = $false; ok = $false; archivo = $ArchIngesta; modificado = $null; error = ''; datos = $null; ignorados = @(Get-IgnoradosIngesta) }
  if (-not (Test-Path -LiteralPath $ArchIngesta)) { return $r }
  $f = Get-Item -LiteralPath $ArchIngesta
  $r.instalado = $true
  $r.modificado = $f.LastWriteTime.ToString('s')
  if ($f.Length -gt 1MB) { $r.error = 'El archivo de estado pesa mas de 1 MB: no se lee.'; return $r }
  try {
    # Compartido: el servicio de ingesta puede estar escribiendolo
    $compartido = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
    $fs = New-Object IO.FileStream($ArchIngesta, [IO.FileMode]::Open, [IO.FileAccess]::Read, $compartido)
    $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
    $txt = $sr.ReadToEnd(); $sr.Close()
    $r.datos = $txt | ConvertFrom-Json
    $r.ok = $true
  }
  catch { $r.error = "No se pudo leer: $($_.Exception.Message)" }
  $r
}

# Respaldo: lo escribe Respaldo-Media.ps1 (tarea SYSTEM "Media - Respaldo"; sin secretos). La tarea le da a tu
# usuario permiso de verla y arrancarla (Configurar-Respaldo.ps1), asi que "Respaldar ahora" no pide UAC.
$ArchRespaldo = 'C:\ProgramData\MediaStack\respaldo-estado.json'
$TareaRespaldo = 'Media - Respaldo'
function Get-Respaldo {
  $rc = $cfg.Respaldo
  $r = [ordered]@{ generado = (Get-Date).ToString('s'); configurado = $false; tarea = $null; estado = $null; error = ''
    alcance = $(if ($rc) { [string]$rc.Alcance } else { '' })
    destinos = @(if ($rc) { $rc.Destinos | Where-Object { $_ } | ForEach-Object { [ordered]@{ nombre = [string]$_.Nombre; tipo = [string]$_.Tipo; copias = $_.Copias } } })
    carpetaVieja = $(if ($rc) { [string]$rc.Carpeta } else { '' }) }
  $t = Get-ScheduledTask -TaskName $TareaRespaldo -ErrorAction SilentlyContinue
  if ($t) {
    $r.configurado = $true
    $i = Get-ScheduledTaskInfo -InputObject $t -ErrorAction SilentlyContinue
    $r.tarea = [ordered]@{ estado = [string]$t.State
      proximo = $(if ($i -and $i.NextRunTime) { $i.NextRunTime.ToString('s') } else { $null })
      ultimaVez = $(if ($i -and $i.LastRunTime -and $i.LastRunTime.Year -gt 2000) { $i.LastRunTime.ToString('s') } else { $null }) }
  }
  if (Test-Path -LiteralPath $ArchRespaldo) {
    try {
      $fs = New-Object IO.FileStream($ArchRespaldo, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
      $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8); $txt = $sr.ReadToEnd(); $sr.Close()
      $r.estado = $txt | ConvertFrom-Json
    }
    catch { $r.error = "No se pudo leer el estado del respaldo: $($_.Exception.Message)" }
  }
  $r
}
function Start-Respaldo {
  $t = Get-ScheduledTask -TaskName $TareaRespaldo -ErrorAction SilentlyContinue
  if (-not $t) { return [ordered]@{ ok = $false; codigo = 'respaldo-sin-configurar' } }
  if ([string]$t.State -eq 'Running') { return [ordered]@{ ok = $false; codigo = 'ocupado' } }
  try { Start-ScheduledTask -InputObject $t -ErrorAction Stop }
  catch { return [ordered]@{ ok = $false; codigo = 'respaldo-permiso'; mensaje = $_.Exception.Message } }
  Log 'Respaldo: arrancado desde el panel'
  [ordered]@{ ok = $true; mensaje = 'Respaldando: el resultado aparece en la tarjeta Respaldo cuando termine.' }
}

# Acciones sobre lo que la ingesta dejo en input\_revisar e input\_cuarentena. Llega solo el NOMBRE de la
# entrada (nunca una ruta) y tiene que estar directamente dentro de esa carpeta, sin enlaces.
# De la cuarentena nunca se abre nada: solo se muestra en el Explorador o se manda a la Papelera.
# La ingesta relee las dos carpetas en cada barrido: no hace falta tocar su archivo de estado.
$DirInput = [string]$(if ($cfg.Ingesta -and $cfg.Ingesta.Carpeta) { $cfg.Ingesta.Carpeta } else { 'input' })
if (-not [IO.Path]::IsPathRooted($DirInput)) { $DirInput = Join-Path $Raiz $DirInput }
$DirInput = $DirInput.TrimEnd('\')
function Test-Enlace($item) { $item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) }
function Resolve-EntradaIngesta([string]$zona, [string]$nombre) {
  if ($zona -notin 'revisar', 'cuarentena') { throw 'Zona desconocida' }
  if (-not $nombre -or $nombre.Length -gt 255 -or $nombre.Trim('. ') -eq '' -or $nombre -ne $nombre.TrimEnd('. ') -or
    $nombre.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $nombre -like '* - MOTIVO.txt') { throw 'Nombre invalido' }
  $base = Join-Path $DirInput "_$zona"
  foreach ($d in $DirInput, $base) {
    $di = Get-Item -LiteralPath $d -Force -ErrorAction SilentlyContinue
    if (-not $di -or -not $di.PSIsContainer -or (Test-Enlace $di)) { throw "La carpeta $d no existe o es un enlace" }
  }
  $ruta = Join-Path $base $nombre
  $padre = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($ruta)).TrimEnd('\')
  if ($padre -ne [IO.Path]::GetFullPath($base).TrimEnd('\')) { throw 'Nombre invalido' }
  $it = Get-Item -LiteralPath $ruta -Force -ErrorAction SilentlyContinue
  if (-not $it) { return $null }
  if (Test-Enlace $it) { throw 'Es un enlace (junction o symlink): no se toca' }
  if ($zona -eq 'cuarentena' -and -not $it.PSIsContainer) { throw 'En la cuarentena solo se manejan carpetas' }
  $motivo = $(if ($zona -eq 'revisar') { Join-Path $base "$($it.Name) - MOTIVO.txt" } else { Join-Path $it.FullName 'MOTIVO.txt' })
  [pscustomobject]@{ Zona = $zona; Nombre = $it.Name; Ruta = $it.FullName; EsCarpeta = $it.PSIsContainer; Motivo = $motivo }
}

# Papelera de reciclaje con la API del Shell. FOF_WANTNUKEWARNING: si algo no entra en la Papelera, Windows
# pregunta antes de borrarlo para siempre (Microsoft.VisualBasic lo borraria sin avisar).
function Remove-APapelera([string[]]$rutas) {
  if (-not ('PanelPapelera' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PanelPapelera {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct SHFILEOPSTRUCT {
    public IntPtr hwnd; public uint wFunc; public string pFrom; public string pTo; public ushort fFlags;
    [MarshalAs(UnmanagedType.Bool)] public bool fAnyOperationsAborted; public IntPtr hNameMappings; public string lpszProgressTitle;
  }
  [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern int SHFileOperation(ref SHFILEOPSTRUCT op);
  public static int Enviar(string[] rutas, out bool cancelado) {
    SHFILEOPSTRUCT op = new SHFILEOPSTRUCT();
    op.wFunc = 3;  // FO_DELETE
    op.pFrom = string.Join("\0", rutas) + "\0\0";
    op.fFlags = 0x40 | 0x10 | 0x4 | 0x400 | 0x4000;  // ALLOWUNDO, NOCONFIRMATION, SILENT, NOERRORUI, WANTNUKEWARNING
    int r = SHFileOperation(ref op);
    cancelado = op.fAnyOperationsAborted;
    return r;
  }
}
'@
  }
  $cancelado = $false
  $cod = [PanelPapelera]::Enviar([string[]]$rutas, [ref]$cancelado)
  if ($cancelado) { return 'cancelado' }
  if ($cod -ne 0) { throw ('Windows no pudo mandarlo a la Papelera (codigo 0x{0:X})' -f $cod) }
  $quedan = @($rutas | Where-Object { Test-Path -LiteralPath $_ })
  if ($quedan) { throw "No se pudo mandar a la Papelera: $($quedan -join ', ')" }
  'ok'
}

function Invoke-AccionIngesta([string]$op, [string]$zona, [string]$nombre) {
  $e = Resolve-EntradaIngesta $zona $nombre
  if (-not $e) { return [ordered]@{ ok = $false; codigo = 'ingesta-no-esta' } }
  if ($op -in 'ignorar', 'dejar-de-ignorar') {
    # La cuarentena son amenazas: no se esconden
    if ($e.Zona -ne 'revisar') { return [ordered]@{ ok = $false; codigo = 'no-aplica' } }
    $g = Get-Ingesta
    $lista = @($(if ($g.ok -and $g.datos) { $g.datos.revisar | ForEach-Object { $_ } }) | Where-Object { $_ })
    $it = $lista | Where-Object { [string]$_.nombre -eq $e.Nombre } | Select-Object -First 1
    if (-not $it) { return [ordered]@{ ok = $false; codigo = 'ingesta-no-esta' } }
    # Se quedan solo los que siguen en _revisar con la misma fecha (lo demas ya no existe o cambio de motivo)
    $ign = @(Get-IgnoradosIngesta | Where-Object { $igIng = $_; $lista | Where-Object { [string]$_.nombre -eq [string]$igIng.nombre -and [string]$_.fecha -eq [string]$igIng.fecha } })
    $ign = @($ign | Where-Object { [string]$_.nombre -ne $e.Nombre })
    if ($op -eq 'ignorar') { $ign += [ordered]@{ nombre = $e.Nombre; fecha = [string]$it.fecha; desde = (Get-Date).ToString('s') } }
    [IO.File]::WriteAllText($ArchIgnorados, (ConvertTo-Json -InputObject @($ign) -Depth 3), (New-Object Text.UTF8Encoding($false)))
    Log "Ingesta: $op $($e.Nombre)"
    return [ordered]@{ ok = $true; ignorados = @($ign) }
  }
  switch ($op) {
    'abrir' {
      # Abre el Explorador con la entrada seleccionada: no abre ni ejecuta la entrada
      Start-Process -FilePath (Join-Path $env:WINDIR 'explorer.exe') -ArgumentList ('/select,"{0}"' -f $e.Ruta)
      return [ordered]@{ ok = $true }
    }
    'motivo' {
      if ($e.Zona -ne 'revisar') { return [ordered]@{ ok = $false; codigo = 'no-aplica' } }
      if (-not (Test-Path -LiteralPath $e.Motivo)) { return [ordered]@{ ok = $true; texto = '' } }
      $f = Get-Item -LiteralPath $e.Motivo -Force
      if ($f.Length -gt 256KB) { return [ordered]@{ ok = $true; grande = $true; texto = '' } }
      return [ordered]@{ ok = $true; archivo = $e.Motivo; texto = [IO.File]::ReadAllText($e.Motivo, [Text.Encoding]::UTF8) }
    }
    'reintentar' {
      if ($e.Zona -ne 'revisar') { return [ordered]@{ ok = $false; codigo = 'no-aplica' } }
      # Vuelve a input con el mismo nombre (o "x (2)" si ya hay uno) y sin su MOTIVO: la ingesta lo toma sola
      $base = $(if ($e.EsCarpeta) { $e.Nombre } else { [IO.Path]::GetFileNameWithoutExtension($e.Nombre) })
      $ext = $(if ($e.EsCarpeta) { '' } else { [IO.Path]::GetExtension($e.Nombre) })
      $dest = Join-Path $DirInput $e.Nombre
      for ($n = 2; (Test-Path -LiteralPath $dest) -and $n -lt 100; $n++) { $dest = Join-Path $DirInput "$base ($n)$ext" }
      if (Test-Path -LiteralPath $dest) { throw 'Ya hay demasiadas copias con ese nombre en input' }
      Move-Item -LiteralPath $e.Ruta -Destination $dest -ErrorAction Stop
      $motivoQuedo = $false
      if (Test-Path -LiteralPath $e.Motivo) {
        try { $null = Remove-APapelera @($e.Motivo) } catch { $motivoQuedo = $true }
      }
      Log "Ingesta: reintentar $($e.Nombre) -> $dest"
      return [ordered]@{ ok = $true; destino = $dest; motivoQuedo = $motivoQuedo }
    }
    'borrar' {
      $rutas = @($e.Ruta)
      if ($e.Zona -eq 'revisar' -and (Test-Path -LiteralPath $e.Motivo)) { $rutas += $e.Motivo }
      $r = Remove-APapelera $rutas
      if ($r -eq 'cancelado') { return [ordered]@{ ok = $false; codigo = 'cancelado' } }
      Log "Ingesta: a la Papelera ($($e.Zona)) $($e.Nombre)"
      return [ordered]@{ ok = $true }
    }
  }
  throw 'Operacion desconocida'
}

# ===================== Datos de la instalacion para la interfaz (sin secretos) =====================
function Get-ConfigPublica {
  [ordered]@{
    raiz = $Raiz
    remoto = $false   # true cuando la pagina se abrio desde afuera (por el tunel)
    bat = (Join-Path $Raiz 'Panel-Media.bat'); proteger = (Join-Path $Raiz 'Proteger-Scripts.bat')
    archivoKeyJellyfin = (Join-Path $Raiz 'secretos\jellyfin-api.txt')
    carpetas = [ordered]@{ peliculas = (Split-Path -Leaf $cfg.RutaPeliculas); series = (Split-Path -Leaf $cfg.RutaSeries); descargas = (Split-Path -Leaf $cfg.RutaDescargas) }
    ipServidor = $IpFija; redLocal = [string]$cfg.RedLocal
    usuarioDescargas = [string]$cfg.UsuarioDescargas; tareaQbit = $TareaQbit
    zrok = [bool]$cfg.Zrok.Habilitado
    diasVisto = [int]$cfg.Reporte.DiasVisto; umbralPct = $UmbralDisco
    puertos = $P
    panel = [ordered]@{
      puerto = $Puerto; avisos = $AvisosOn; archivoIngesta = $ArchIngesta; carpetaIngesta = $DirInput
      accesoRemoto = [bool]$HostRemoto
      minutos = [ordered]@{ salud = $MinSalud; diagnostico = $MinDiag; espacio = $MinEspacio; reporte = $MinReporte }
    }
    web = [ordered]@{
      jellyfin = (Get-Local $P.Jellyfin); seerr = (Get-Local $P.Seerr); radarr = (Get-Local $P.Radarr); sonarr = (Get-Local $P.Sonarr)
      prowlarr = (Get-Local $P.Prowlarr); bazarr = (Get-Local $P.Bazarr); qbittorrent = (Get-Local $P.qBittorrent)
    }
  }
}

# ===================== Trabajos (acciones que tardan) =====================
$Trabajos = @{}
$NumTrabajo = 0

# Acciones de administrador: Panel-Accion.ps1 solo acepta acciones y objetivos de su lista
function Start-Elevado([string]$accion, [string]$objetivo, [string]$titulo) {
  $script:NumTrabajo++
  $id = $script:NumTrabajo
  $res = "accion-$id.json"
  $argumentos = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Accion {1} -Objetivo "{2}" -Resultado {3}' -f (Join-Path $Panel 'Panel-Accion.ps1'), $accion, $objetivo, $res
  try { Start-Process -FilePath 'powershell.exe' -Verb RunAs -WindowStyle Hidden -ArgumentList $argumentos | Out-Null }
  catch { Log "UAC cancelado o fallido ($titulo): $($_.Exception.Message)"; return [ordered]@{ ok = $false; codigo = 'uac-cancelado' } }
  $Trabajos[$id] = @{ id = $id; tipo = 'elevado'; titulo = $titulo; inicio = Get-Date; resultado = (Join-Path $DirEstado $res); elevado = $true }
  Log "Accion elevada $id`: $accion $objetivo"
  [ordered]@{ ok = $true; trabajo = $id }
}

# Scripts propios en segundo plano (borrar, regenerar reporte), con la salida guardada para mostrarla
function Start-Trabajo([string]$tipo, [string]$titulo, [string]$comando) {
  $script:NumTrabajo++
  $id = $script:NumTrabajo
  $sal = Join-Path $DirEstado "trabajo-$id.txt"
  # *>&1 junta Write-Host y los errores en la salida normal (si no, llegan como CLIXML por stderr)
  $cmd = "[Console]::OutputEncoding = [Text.Encoding]::UTF8; `$ProgressPreference = 'SilentlyContinue'; $comando *>&1 | Out-String -Stream -Width 300"
  $cod = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))
  $p = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -OutputFormat Text -EncodedCommand $cod" -NoNewWindow -PassThru -RedirectStandardOutput $sal -RedirectStandardError "$sal.err"
  $null = $p.Handle  # sin esto PowerShell 5.1 a veces pierde el codigo de salida
  $Trabajos[$id] = @{ id = $id; tipo = $tipo; titulo = $titulo; inicio = Get-Date; proceso = $p; salida = $sal; elevado = $false }
  Log "Trabajo $id`: $titulo"
  [ordered]@{ ok = $true; trabajo = $id }
}

function Get-Trabajo([int]$id) {
  $t = $Trabajos[$id]
  if (-not $t) { return [ordered]@{ id = $id; estado = 'desconocido' } }
  $r = [ordered]@{ id = $id; tipo = $t.tipo; titulo = $t.titulo; estado = 'corriendo'; codigo = ''; mensaje = ''; salida = '' }
  if ($t.elevado) {
    if (Test-Path -LiteralPath $t.resultado) {
      $j = Get-Content -LiteralPath $t.resultado -Raw -Encoding UTF8 | ConvertFrom-Json
      $r.estado = $(if ($j.ok) { 'ok' } else { 'error' }); $r.codigo = $j.codigo; $r.mensaje = $j.mensaje
    }
    elseif (((Get-Date) - $t.inicio).TotalMinutes -gt 5) { $r.estado = 'error'; $r.codigo = 'sin-respuesta' }
  }
  else {
    $txt = ''
    # El proceso todavia puede estar escribiendo: se abre compartido
    foreach ($f in $t.salida, "$($t.salida).err") {
      if (-not (Test-Path -LiteralPath $f)) { continue }
      try {
        $fs = New-Object IO.FileStream($f, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
        $txt += $sr.ReadToEnd(); $sr.Close()
      } catch {}
    }
    if ($txt.Length -gt 6000) { $txt = '...' + $txt.Substring($txt.Length - 6000) }
    $r.salida = $txt
    if ($t.proceso.HasExited) { $r.estado = $(if ($t.proceso.ExitCode -eq 0) { 'ok' } else { 'error' }) }
  }
  if ($r.estado -ne 'corriendo') { $t.terminado = $true }
  $r
}

function Get-TrabajosEnCurso {
  foreach ($k in @($Trabajos.Keys)) {
    if (-not $Trabajos[$k].terminado) { $x = Get-Trabajo $k; if ($x.estado -eq 'corriendo') { [ordered]@{ id = $k; titulo = $x.titulo; tipo = $x.tipo } } }
  }
}

function Test-Indexador([string]$app, [int]$id) {
  $def = Api $app "indexer/$id"
  try { $null = Api $app 'indexer/test' 'POST' $def 90; [ordered]@{ ok = $true } }
  catch { [ordered]@{ ok = $false; mensaje = (Get-MensajeError $_) } }
}

# ===================== Acciones (todas piden confirmacion en la interfaz) =====================
function Invoke-Accion($a) {
  switch ([string]$a.tipo) {
    'servicio' {
      $s = $Servicios | Where-Object { $_.Id -eq [string]$a.objetivo }
      $op = @{ iniciar = 'Iniciar'; reiniciar = 'Reiniciar'; cuenta = 'CorregirCuenta' }[[string]$a.op]
      if (-not $s -or -not $op) { throw 'Servicio u operacion desconocidos' }
      return Start-Elevado $op $s.Servicio "$($s.Nombre): $([string]$a.op)"
    }
    'tarea' {
      # Panel-Accion.ps1 recibe la clave (qbittorrent, zrok-jellyfin, zrok-seerr) y arma el nombre de la tarea
      $tareas = @{ 'qbittorrent' = $TareaQbit }
      foreach ($t in $Tuneles) { $tareas['zrok-' + $t.App.ToLower()] = $t.Tarea }
      $clave = [string]$a.objetivo
      $tn = $tareas[$clave]
      if (-not $tn) { throw 'Tarea desconocida' }
      # Los tuneles de zrok no se reinician a la fuerza: dejan el nombre ocupado y los reintentos dan 429
      if ($a.op -eq 'reiniciar' -and $clave -eq 'qbittorrent') { return Start-Elevado 'Reiniciar' $clave "$tn`: reiniciar" }
      if ($a.op -eq 'iniciar') { return Start-Elevado 'Iniciar' $clave "$tn`: iniciar" }
      throw 'Operacion no permitida'
    }
    'zrok-interruptor' {
      $t = $Tuneles | Where-Object { $_.App -eq [string]$a.objetivo }
      if (-not $t -or -not (Get-Interruptor $t.App)) { throw 'Ese tunel no tiene interruptor' }
      if ([string]$a.op -eq 'prender') {
        $horas = [int]$a.horas; if ($horas -notin 6, 24, 72) { $horas = 24 }
        $hasta = Set-Interruptor $t.App $true $horas
        Show-AvisoSeguridad (T "zrok de $($t.App): prendido") ((T "$($t.App) qued\u00f3 publicado en internet hasta el ") + $hasta.ToString('dd/MM HH:mm') + (T '. Se apaga solo.'))
      }
      elseif ([string]$a.op -eq 'apagar') { $null = Set-Interruptor $t.App $false 0; Log "zrok de $($t.App): apagado desde el panel" }
      else { throw 'Operacion no permitida' }
      return [ordered]@{ ok = $true; interruptor = (Get-Interruptor $t.App) }
    }
    'qbit-cerrar-copia' {
      $propias = Get-QbitPropias
      foreach ($p in $propias) { Stop-Process -Id $p -ErrorAction SilentlyContinue }
      return [ordered]@{ ok = $true; cerradas = $propias.Count }
    }
    'contenedor' {
      $c = $Contenedores | Where-Object { $_.Id -eq [string]$a.objetivo }
      $op = @{ iniciar = 'start'; reiniciar = 'restart' }[[string]$a.op]
      if (-not $c -or -not $op) { throw 'Contenedor u operacion desconocidos' }
      $r = Invoke-Docker $op $c.Docker
      return [ordered]@{ ok = $r.Ok; mensaje = $(if ($r.Ok) { '' } else { [string]$r.Salida }) }
    }
    'docker-abrir' {
      Start-Process -FilePath $DockerDesktop
      return [ordered]@{ ok = $true }
    }
    'amenaza-quitar' {
      $r = Remove-Amenaza ([string]$a.hash)
      Request-Tarea 'amenazas'
      return $r
    }
    'ingesta' {
      $r = Invoke-AccionIngesta ([string]$a.op) ([string]$a.zona) ([string]$a.nombre)
      Request-Tarea 'ingesta'
      return $r
    }
    'respaldo' {
      # Solo desde esta PC (no esta en $AccionesRemotas): arranca la tarea SYSTEM, sin parametros
      $r = Start-Respaldo
      Request-Tarea 'respaldo'
      return $r
    }
    'mantenimiento' {
      # Lo mismo que hace la tarea SYSTEM "Media - Arranque": revisa y levanta lo caido (pide UAC)
      return Start-Elevado 'Mantenimiento' 'media-arranque' 'Mantenimiento: revisar y reparar'
    }
    'indexador' {
      if ([string]$a.app -notin 'prowlarr', 'radarr', 'sonarr') { throw 'App desconocida' }
      return Test-Indexador ([string]$a.app) ([int]$a.id)
    }
    'minseeders' {
      $hechos = @()
      foreach ($i in @(Api radarr 'indexer')) {
        $f = $i.fields | Where-Object name -eq 'minimumSeeders'
        if ($f -and [int]$f.value -lt 5) {
          $f.value = 5
          # forceSave: si el indexador esta en pausa, la prueba previa al guardado fallaria
          $null = Api radarr "indexer/$($i.id)?forceSave=true" 'PUT' $i 30
          $hechos += $i.name
        }
      }
      return [ordered]@{ ok = $true; cambiados = $hechos }
    }
    'borrar' {
      if (@(Get-TrabajosEnCurso | Where-Object { $_.tipo -in 'borrar', 'reporte' }).Count) { return [ordered]@{ ok = $false; codigo = 'ocupado' } }
      $claves = @($a.claves | ForEach-Object { [string]$_ })
      if (-not $claves.Count) { throw 'No hay nada seleccionado' }
      if (-not (Test-Path -LiteralPath $ArchCsv)) { return [ordered]@{ ok = $false; codigo = 'csv-cambio' } }
      # Si el CSV cambio desde que lo viste (lo regenera el mantenimiento semanal), no se borra nada
      if ((Get-Item -LiteralPath $ArchCsv).LastWriteTime.ToString('s') -ne [string]$a.csvFecha) { return [ordered]@{ ok = $false; codigo = 'csv-cambio' } }
      $filas = @(Import-Csv -LiteralPath $ArchCsv -Encoding UTF8)
      $n = 0
      foreach ($f in $filas) { if ($claves -contains (Get-Clave $f)) { $f.Borrar = 'SI'; $n++ } else { $f.Borrar = '' } }
      if ($n -ne $claves.Count) { return [ordered]@{ ok = $false; codigo = 'csv-cambio' } }
      $filas | Export-Csv -LiteralPath $ArchCsv -NoTypeInformation -Encoding UTF8
      Log ("Borrar: {0}" -f ($claves -join ', '))
      return Start-Trabajo 'borrar' "Borrar $n elemento(s)" ("& '{0}' -Confirmado" -f (Join-Path $Raiz 'Borrar-Candidatos.ps1'))
    }
    'reporte' { return Start-Reporte 'Regenerar la lista de candidatos' }
    'tv-canales' {
      # Lanza la tarea de Jellyfin "Refresh Guide": relee la lista M3U y la guia XMLTV de Dispatcharr
      $t = @(Api jellyfin 'ScheduledTasks') | Where-Object { $_.Key -eq 'RefreshGuide' } | Select-Object -First 1
      if (-not $t) { throw 'Jellyfin no tiene la tarea de la guia de TV en vivo' }
      if ([string]$t.State -ne 'Idle') { return [ordered]@{ ok = $true; mensaje = (T 'Ya se est\u00e1 actualizando: termina en unos minutos.') } }
      $null = Api jellyfin "ScheduledTasks/Running/$($t.Id)" 'POST'
      Log 'TV en vivo: actualizacion de canales y guia lanzada'
      return [ordered]@{ ok = $true; mensaje = (T 'Jellyfin est\u00e1 releyendo los canales y la gu\u00eda de Dispatcharr. Tarda unos 5 minutos.') }
    }
  }
  throw "Accion desconocida: $($a.tipo)"
}

# Los trabajos de segundo plano solo necesitan las funciones de arriba
if ($SoloFunciones) { return }

# Textos con tildes: este archivo es ASCII (PowerShell 5.1 lee los .ps1 sin BOM como ANSI)
# (solo para textos fijos: T 'Se cay\u00f3'; lo que viene de afuera se concatena aparte)
function T([string]$s) { [regex]::Replace($s, '\\u([0-9a-fA-F]{4})', { param($m) [string][char][Convert]::ToInt32($m.Groups[1].Value, 16) }) }

# ===================== Servidor HTTP (solo 127.0.0.1) =====================
function Open-Ventana([int]$puerto, [string]$token) {
  $url = "http://127.0.0.1:$puerto/?t=$token"
  $edge = @("${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe", "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe") |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
  if ($edge) { Start-Process -FilePath $edge -ArgumentList "--app=$url", '--window-size=1440,960' } else { Start-Process $url }
}

function Test-Igual([string]$a, [string]$b) {
  if ($a.Length -ne $b.Length) { return $false }
  $d = 0; for ($i = 0; $i -lt $a.Length; $i++) { $d = $d -bor ([int]$a[$i] -bxor [int]$b[$i]) }
  $d -eq 0
}

# Firma del token para /ping: antes de pasarle el token por la URL, quien abre la ventana comprueba
# que en el puerto fijo escucha este panel y no otro programa que lo haya ocupado
function Get-Firma([string]$token, [string]$reto) {
  $hm = New-Object Security.Cryptography.HMACSHA256 (, [Text.Encoding]::UTF8.GetBytes($token))
  -join ($hm.ComputeHash([Text.Encoding]::UTF8.GetBytes($reto)) | ForEach-Object { $_.ToString('x2') })
}
function New-Aleatorio([int]$n) {
  $b = New-Object byte[] $n
  [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
  -join ($b | ForEach-Object { $_.ToString('x2') })
}

function Send-Respuesta($ctx, [int]$codigo, $cuerpo, [string]$tipo = 'application/json; charset=utf-8', [string]$formAction = "'none'", [string]$referrer = 'no-referrer') {
  $res = $ctx.Response
  $res.StatusCode = $codigo
  $res.ContentType = $tipo
  $res.AddHeader('Cache-Control', 'no-store')
  $res.AddHeader('X-Content-Type-Options', 'nosniff')
  $res.AddHeader('X-Frame-Options', 'DENY')
  $res.AddHeader('Referrer-Policy', $referrer)
  $res.AddHeader('Content-Security-Policy', "default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action $formAction")
  if ($ctx.Request.LocalEndPoint.Port -eq $PuertoRemoto) {
    # Desde afuera la pagina llega por https (tailscale serve o zrok): que el navegador no acepte nunca http para este nombre
    $res.AddHeader('Strict-Transport-Security', 'max-age=31536000')
    $res.AddHeader('Permissions-Policy', 'camera=(), microphone=(), geolocation=()')
  }
  if ($cuerpo -is [byte[]]) { $bytes = $cuerpo }
  elseif ($cuerpo -is [string]) { $bytes = [Text.Encoding]::UTF8.GetBytes($cuerpo) }
  else { $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $cuerpo -Depth 10 -Compress)) }
  $res.ContentLength64 = $bytes.Length
  $res.OutputStream.Write($bytes, 0, $bytes.Length)
  $res.OutputStream.Close()
}

$Estaticos = @{
  '/'           = @{ Archivo = 'index.html'; Tipo = 'text/html; charset=utf-8' }
  '/app.js'     = @{ Archivo = 'app.js';     Tipo = 'text/javascript; charset=utf-8' }
  '/estilo.css' = @{ Archivo = 'estilo.css'; Tipo = 'text/css; charset=utf-8' }
}

function Read-Cuerpo($req) {
  if ($req.ContentLength64 -gt 100000) { throw 'Demasiado grande' }
  $sr = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
  $txt = $sr.ReadToEnd()
  $sr.Close()
  if ($txt) { $txt | ConvertFrom-Json } else { $null }
}

# ===================== Acceso desde afuera (tailscale serve o zrok) =====================
# Todo lo que llega al puerto remoto viene del tunel, que se conecta desde esta misma PC (127.0.0.1).
#   Capa 1: el tunel. Con Tailscale solo llegan los dispositivos de la tailnet; con zrok, el login de zrok.
#   Capa 2: la clave propia del panel (PBKDF2), con bloqueo creciente por intentos fallidos y aviso en la bandeja.
# Desde afuera se mira todo, pero solo se hacen las acciones de $AccionesRemotas: lo que pide UAC (nadie lo
# puede aceptar a distancia) o borra para siempre queda solo para la PC de casa.
$ArchClaveRemota = Join-Path $DirEstado 'remoto-clave.json'          # lo escribe Panel-Remoto.ps1
$ArchSesionesRemotas = Join-Path $DirEstado 'remoto-sesiones.json'   # lo escribe el panel
$CookieRemota = '__Host-panel'      # __Host-: el navegador la exige Secure, sin dominio y en "/"
$DiasSesion = 30
$IntentosAntesDeBloqueo = 5
$AccionesRemotas = @('contenedor', 'amenaza-quitar', 'indexador', 'reporte', 'ingesta:motivo', 'ingesta:reintentar', 'ingesta:borrar', 'ingesta:ignorar', 'ingesta:dejar-de-ignorar', 'zrok-interruptor', 'tv-canales')
$Remoto = @{ Clave = $null; ClaveFecha = [datetime]::MinValue; Generacion = 0; Sesiones = @{}; Fallos = 0; Bloqueos = 0; BloqueadoHasta = [datetime]::MinValue }

function Test-AccionRemota($a) {
  $t = [string]$a.tipo
  if ($t -eq 'ingesta') { return ($AccionesRemotas -contains "ingesta:$([string]$a.op)") }
  $AccionesRemotas -contains $t
}
function Get-Sha256([string]$s) {
  $h = [Security.Cryptography.SHA256]::Create()
  try { -join ($h.ComputeHash([Text.Encoding]::UTF8.GetBytes($s)) | ForEach-Object { $_.ToString('x2') }) } finally { $h.Dispose() }
}
function Test-IgualBytes([byte[]]$a, [byte[]]$b) {
  if ($null -eq $a -or $null -eq $b -or $a.Length -ne $b.Length) { return $false }
  $d = 0; for ($i = 0; $i -lt $a.Length; $i++) { $d = $d -bor ($a[$i] -bxor $b[$i]) }
  $d -eq 0
}
function Save-SesionesRemotas {
  $o = [ordered]@{
    generacion = $Remoto.Generacion; fallos = $Remoto.Fallos; bloqueos = $Remoto.Bloqueos
    bloqueadoHasta = $Remoto.BloqueadoHasta.ToString('s')
    sesiones = @($Remoto.Sesiones.Values)
  }
  try { [IO.File]::WriteAllText($ArchSesionesRemotas, (ConvertTo-Json -InputObject $o -Depth 5), (New-Object Text.UTF8Encoding($false))) } catch { Log "No se pudieron guardar las sesiones remotas: $($_.Exception.Message)" }
}
function Read-SesionesRemotas {
  if (-not (Test-Path -LiteralPath $ArchSesionesRemotas)) { return }
  try {
    $o = Get-Content -LiteralPath $ArchSesionesRemotas -Raw -Encoding UTF8 | ConvertFrom-Json
    $Remoto.Generacion = [int]$o.generacion; $Remoto.Fallos = [int]$o.fallos; $Remoto.Bloqueos = [int]$o.bloqueos
    $Remoto.BloqueadoHasta = [datetime]$o.bloqueadoHasta
    foreach ($s in @($o.sesiones | ForEach-Object { $_ })) {
      if ($s.id -and [datetime]$s.vence -gt (Get-Date)) {
        $Remoto.Sesiones[[string]$s.id] = [ordered]@{ id = [string]$s.id; creada = [string]$s.creada; vence = [string]$s.vence; vista = [string]$s.vista; ip = [string]$s.ip; agente = [string]$s.agente }
      }
    }
  } catch { Log "Sesiones remotas ilegibles, se descartan: $($_.Exception.Message)" }
}
# La clave la pone Panel-Remoto.ps1. Si cambia la "generacion" (clave nueva o "cerrar sesiones"), se cierran todas.
function Get-ClaveRemota {
  $f = Get-Item -LiteralPath $ArchClaveRemota -ErrorAction SilentlyContinue
  if (-not $f) {
    $Remoto.ClaveFecha = [datetime]::MinValue   # si vuelve (aunque sea con la misma fecha), se relee
    if ($Remoto.Clave) { $Remoto.Clave = $null; $Remoto.Sesiones.Clear(); Save-SesionesRemotas; Log 'Acceso remoto desactivado: no hay clave' }
    return $null
  }
  if ($f.LastWriteTime -ne $Remoto.ClaveFecha) {
    $Remoto.ClaveFecha = $f.LastWriteTime
    try {
      $j = Get-Content -LiteralPath $ArchClaveRemota -Raw -Encoding UTF8 | ConvertFrom-Json
      $Remoto.Clave = @{ Sal = [Convert]::FromBase64String($j.sal); Hash = [Convert]::FromBase64String($j.hash); Iter = [Math]::Max(100000, [int]$j.iter); Generacion = [int]$j.generacion }
    } catch { $Remoto.Clave = $null; Log "Clave remota ilegible: $($_.Exception.Message)"; return $null }
    if ($Remoto.Clave.Generacion -ne $Remoto.Generacion) {
      if ($Remoto.Sesiones.Count) { Log "Clave remota nueva o sesiones revocadas: se cierran $($Remoto.Sesiones.Count) sesion(es)" }
      $Remoto.Sesiones.Clear(); $Remoto.Generacion = $Remoto.Clave.Generacion; $Remoto.Fallos = 0; Save-SesionesRemotas
    }
  }
  $Remoto.Clave
}
function Test-ClaveRemota([string]$clave) {
  $k = $Remoto.Clave
  $kdf = New-Object Security.Cryptography.Rfc2898DeriveBytes($clave, $k.Sal, $k.Iter, [Security.Cryptography.HashAlgorithmName]::SHA256)
  try { Test-IgualBytes ($kdf.GetBytes($k.Hash.Length)) $k.Hash } finally { $kdf.Dispose() }
}
# IP de quien entra, solo para el registro y el aviso (la pone el tunel; no se usa para decidir nada)
function Get-IpRemota($req) {
  $x = ([string]$req.Headers['X-Forwarded-For']).Split(',')[0].Trim()
  if ($x -match '^[0-9a-fA-F:.]{2,45}$') { $x } else { '?' }
}
function Get-SesionRemota($req) {
  $c = $req.Cookies[$CookieRemota]
  if (-not $c -or $c.Value -notmatch '^[0-9a-f]{64}$') { return $null }
  $s = $Remoto.Sesiones[(Get-Sha256 $c.Value)]
  if (-not $s) { return $null }
  $ahora = Get-Date
  if ([datetime]$s.vence -le $ahora) { $Remoto.Sesiones.Remove($s.id); Save-SesionesRemotas; return $null }
  if (($ahora - [datetime]$s.vista).TotalMinutes -ge 10) { $s.vista = $ahora.ToString('s'); $s.ip = Get-IpRemota $req; Save-SesionesRemotas }
  $s
}
function New-SesionRemota($req) {
  $valor = New-Aleatorio 32
  $ahora = Get-Date
  $agente = ([string]$req.UserAgent) -replace '[^\x20-\x7E]', ''
  if ($agente.Length -gt 160) { $agente = $agente.Substring(0, 160) }
  $s = [ordered]@{ id = (Get-Sha256 $valor); creada = $ahora.ToString('s'); vence = $ahora.AddDays($DiasSesion).ToString('s'); vista = $ahora.ToString('s'); ip = (Get-IpRemota $req); agente = $agente }
  # Como mucho 10 sesiones: se va la mas vieja
  while ($Remoto.Sesiones.Count -ge 10) { $vieja = @($Remoto.Sesiones.Values | Sort-Object { [datetime]$_.creada })[0]; $Remoto.Sesiones.Remove($vieja.id) }
  $Remoto.Sesiones[$s.id] = $s
  Save-SesionesRemotas
  @{ Valor = $valor; Sesion = $s }
}
function Close-SesionesRemotas([string]$motivo) {
  $n = $Remoto.Sesiones.Count
  $Remoto.Sesiones.Clear(); Save-SesionesRemotas
  Log "Sesiones remotas cerradas ($motivo): $n"
  $n
}
function Show-AvisoSeguridad([string]$titulo, [string]$texto) {
  # Estos avisos salen aunque los demas esten apagados (Avisos = false)
  Log "Aviso de seguridad: $titulo - $texto"
  if (-not $Bandeja) { return }
  try { $Bandeja.ShowBalloonTip(20000, $titulo, $texto, [Windows.Forms.ToolTipIcon]::Warning) } catch {}
}
function Send-Entrar($ctx, [string]$mensaje, [int]$codigo = 200) {
  $html = [IO.File]::ReadAllText((Join-Path $Web 'entrar.html'), [Text.Encoding]::UTF8)
  $html = $html.Replace('{{MENSAJE}}', [Net.WebUtility]::HtmlEncode($mensaje)).Replace('{{OCULTO}}', $(if ($mensaje) { '' } else { 'hidden' }))
  # same-origin: con no-referrer el navegador manda "Origin: null" al enviar el formulario y se rechazaria
  Send-Respuesta $ctx $codigo $html 'text/html; charset=utf-8' "'self'" 'same-origin'
}
function Read-Formulario($req) {
  if ($req.ContentLength64 -lt 0 -or $req.ContentLength64 -gt 2048) { return $null }
  $sr = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
  $txt = $sr.ReadToEnd(); $sr.Close()
  $r = @{}
  foreach ($par in $txt.Split('&')) {
    $kv = $par.Split('=', 2)
    if ($kv.Count -eq 2) { $r[[Uri]::UnescapeDataString($kv[0].Replace('+', ' '))] = [Uri]::UnescapeDataString($kv[1].Replace('+', ' ')) }
  }
  $r
}

function Invoke-PedidoRemoto($ctx) {
  $req = $ctx.Request
  $ruta = $req.Url.AbsolutePath
  $txt = 'text/plain; charset=utf-8'
  # Solo lo que trae el tunel desde esta PC y con el nombre publico exacto (la red local no llega: firewall y este chequeo)
  $hostOk = $HostRemoto -and ([string]$req.Headers['Host']).ToLower() -in $HostPublico, "$($HostRemoto):$PuertoRemoto"
  if (-not [Net.IPAddress]::IsLoopback($req.RemoteEndPoint.Address) -or -not $hostOk) { return Send-Respuesta $ctx 403 'Prohibido' $txt }
  if (-not (Get-ClaveRemota)) { return Send-Respuesta $ctx 503 'El acceso desde afuera esta apagado.' $txt }
  $origenes = @("https://$HostPublico")
  if ($HostRemoto -eq 'localhost') { $origenes += "http://localhost:$PuertoRemoto" }   # solo para probar en esta PC
  if ($req.HttpMethod -eq 'POST' -and [string]$req.Headers['Origin'] -notin $origenes) { return Send-Respuesta $ctx 403 'Origen no permitido' $txt }
  $ip = Get-IpRemota $req
  # tailscale serve agrega la cuenta de la tailnet: solo para el registro y el aviso
  $cuenta = ([string]$req.Headers['Tailscale-User-Login']) -replace '[^A-Za-z0-9@._+-]', ''
  if ($cuenta.Length -gt 80) { $cuenta = $cuenta.Substring(0, 80) }
  if ($cuenta) { $ip = "$ip, $cuenta" }

  # Sin sesion solo existen la pantalla de entrada y su hoja de estilos
  if ($req.HttpMethod -eq 'GET' -and $ruta -eq '/estilo.css') { return Send-Respuesta $ctx 200 ([IO.File]::ReadAllBytes((Join-Path $Web 'estilo.css'))) 'text/css; charset=utf-8' }
  if ($ruta -eq '/entrar') {
    if ($req.HttpMethod -eq 'GET') {
      if (Get-SesionRemota $req) { $ctx.Response.AddHeader('Location', '/'); return Send-Respuesta $ctx 302 '' $txt }
      return Send-Entrar $ctx ''
    }
    if ($req.HttpMethod -ne 'POST') { return Send-Respuesta $ctx 405 'No permitido' $txt }
    $ahora = Get-Date
    if ($Remoto.BloqueadoHasta -gt $ahora) {
      Log "Remoto ($ip): intento de entrar durante el bloqueo"
      return Send-Entrar $ctx ((T 'Demasiados intentos fallidos. Prob\u00e1 de nuevo despu\u00e9s de las ') + $Remoto.BloqueadoHasta.ToString('HH:mm') + '.') 429
    }
    $f = Read-Formulario $req
    $clave = $(if ($f) { [string]$f['clave'] } else { '' })
    if ($clave.Length -ge 1 -and $clave.Length -le 256 -and (Test-ClaveRemota $clave)) {
      $Remoto.Fallos = 0; $Remoto.Bloqueos = 0
      $n = New-SesionRemota $req
      Log "Remoto ($ip): entro con la clave (sesion por $DiasSesion dias)"
      Show-AvisoSeguridad (T 'Entraron al panel desde afuera') ((T "Desde la IP $ip. Si no fuiste vos, us") + (T '\u00e1 "Cerrar las sesiones de afuera" en este \u00edcono y cambi\u00e1 la clave.'))
      $ctx.Response.AddHeader('Set-Cookie', "$CookieRemota=$($n.Valor); Path=/; Max-Age=$($DiasSesion * 86400); HttpOnly; Secure; SameSite=Lax")
      $ctx.Response.AddHeader('Location', '/')
      return Send-Respuesta $ctx 303 '' $txt
    }
    $Remoto.Fallos++
    Log "Remoto ($ip): clave incorrecta ($($Remoto.Fallos) de $IntentosAntesDeBloqueo)"
    if ($Remoto.Fallos -ge $IntentosAntesDeBloqueo) {
      # 15 min, 30, 1 h, 2 h... hasta 24 h; se reinicia al entrar bien
      $Remoto.Bloqueos++; $Remoto.Fallos = 0
      $min = [Math]::Min(1440, 15 * [Math]::Pow(2, $Remoto.Bloqueos - 1))
      $Remoto.BloqueadoHasta = $ahora.AddMinutes($min)
      Save-SesionesRemotas
      Show-AvisoSeguridad (T 'Panel: entrada desde afuera bloqueada') ((T "$IntentosAntesDeBloqueo claves incorrectas seguidas (\u00faltima desde $ip). Bloqueado hasta las ") + $Remoto.BloqueadoHasta.ToString('HH:mm') + '.')
      return Send-Entrar $ctx ((T 'Clave incorrecta. Por seguridad, la entrada queda bloqueada hasta las ') + $Remoto.BloqueadoHasta.ToString('HH:mm') + '.') 429
    }
    Save-SesionesRemotas
    $quedan = $IntentosAntesDeBloqueo - $Remoto.Fallos
    return Send-Entrar $ctx ((T 'Clave incorrecta. ') + $(if ($quedan -eq 1) { T 'Te queda 1 intento antes del bloqueo.' } else { T "Te quedan $quedan intentos antes del bloqueo." })) 401
  }

  $s = Get-SesionRemota $req
  if (-not $s) {
    if ($req.HttpMethod -eq 'GET' -and $ruta -eq '/') { $ctx.Response.AddHeader('Location', '/entrar'); return Send-Respuesta $ctx 302 '' $txt }
    return Send-Respuesta $ctx 401 ([ordered]@{ error = 'Hay que entrar de nuevo.'; codigo = 'sin-sesion' })
  }
  if ($req.HttpMethod -eq 'POST') {
    if ($req.Headers['X-Panel'] -ne '1') { return Send-Respuesta $ctx 403 'Origen no permitido' $txt }
    if ($ruta -eq '/salir') {
      $Remoto.Sesiones.Remove($s.id); Save-SesionesRemotas
      Log "Remoto ($ip): salio"
      $ctx.Response.AddHeader('Set-Cookie', "$CookieRemota=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Lax")
      return Send-Respuesta $ctx 200 ([ordered]@{ ok = $true })
    }
  }
  Invoke-Ruta $ctx $s
}

function Invoke-Pedido($ctx) {
  if ($HostRemoto -and $ctx.Request.LocalEndPoint.Port -eq $PuertoRemoto) { return Invoke-PedidoRemoto $ctx }
  $req = $ctx.Request
  $ruta = $req.Url.AbsolutePath
  # Solo esta PC, y solo con el Host exacto (evita DNS rebinding)
  if (-not [Net.IPAddress]::IsLoopback($req.RemoteEndPoint.Address) -or $req.Headers['Host'] -ne "127.0.0.1:$Puerto") {
    return Send-Respuesta $ctx 403 'Prohibido' 'text/plain; charset=utf-8'
  }
  if ($ruta -eq '/ping') {
    $reto = [string]$req.QueryString['r']
    if ($reto -match '^[0-9a-f]{32}$') { return Send-Respuesta $ctx 200 (Get-Firma $Token $reto) 'text/plain; charset=utf-8' }
    return Send-Respuesta $ctx 200 'ok' 'text/plain; charset=utf-8'
  }

  # Primera entrada: el token viaja en la URL una sola vez, se guarda en una cookie y se saca de la URL
  $abrir = "Abri el panel desde el icono de la bandeja, el acceso directo o $(Join-Path $Raiz 'Panel-Media.bat')."
  if ($ruta -eq '/' -and $req.QueryString['t']) {
    if (-not (Test-Igual $req.QueryString['t'] $Token)) { return Send-Respuesta $ctx 403 "Token invalido. $abrir" 'text/plain; charset=utf-8' }
    $ctx.Response.AddHeader('Set-Cookie', "$NombreCookie=$Token; Path=/; HttpOnly; SameSite=Strict")
    $ctx.Response.AddHeader('Location', '/')
    return Send-Respuesta $ctx 302 '' 'text/plain; charset=utf-8'
  }
  $c = $req.Cookies[$NombreCookie]
  if (-not $c -or -not (Test-Igual $c.Value $Token)) { return Send-Respuesta $ctx 403 $abrir 'text/plain; charset=utf-8' }
  if ($req.HttpMethod -eq 'POST') {
    # Solo desde la propia pagina del panel: mismo origen y encabezado propio
    if ($req.Headers['Origin'] -ne "http://127.0.0.1:$Puerto" -or $req.Headers['X-Panel'] -ne '1') { return Send-Respuesta $ctx 403 'Origen no permitido' 'text/plain; charset=utf-8' }
  }
  Invoke-Ruta $ctx $null
}

# Lo que comparten la PC de casa y el acceso desde afuera (ya autenticados). $sesion es $null en casa.
function Invoke-Ruta($ctx, $sesion) {
  $req = $ctx.Request
  $ruta = $req.Url.AbsolutePath
  $remoto = $null -ne $sesion
  if ($req.HttpMethod -eq 'GET' -and $Estaticos.ContainsKey($ruta)) {
    $e = $Estaticos[$ruta]
    return Send-Respuesta $ctx 200 ([IO.File]::ReadAllBytes((Join-Path $Web $e.Archivo))) $e.Tipo
  }

  if ($req.HttpMethod -eq 'GET') {
    switch ($ruta) {
      '/api/config'    {
        $cp = Get-ConfigPublica
        if ($remoto) { $cp.remoto = $true; $cp.accionesRemotas = $AccionesRemotas; $cp.sesionVence = $sesion.vence }
        return Send-Respuesta $ctx 200 $cp
      }
      '/api/novedades' {
        # Si la pagina vuelve despues de un rato sin mirar, el estado se mide ya
        if (((Get-Date) - $script:UltimaVisita).TotalSeconds -gt 30) { Request-Tarea 'estado' }
        $script:UltimaVisita = Get-Date
        $v = 0; $null = [int]::TryParse([string]$req.QueryString['v'], [ref]$v)
        return Send-Respuesta $ctx 200 (Get-Novedades $v)
      }
      '/api/trabajo'   { return Send-Respuesta $ctx 200 (Get-Trabajo ([int]$req.QueryString['id'])) }
    }
  }
  if ($req.HttpMethod -eq 'POST') {
    # Sin largo declarado (chunked) no se lee: el cuerpo podria no tener fin
    if ($req.ContentLength64 -lt 0 -or $req.ContentLength64 -gt 100000) { return Send-Respuesta $ctx 413 'Demasiado grande' 'text/plain; charset=utf-8' }
    switch ($ruta) {
      '/api/accion' {
        $a = Read-Cuerpo $req
        if ($remoto -and -not (Test-AccionRemota $a)) {
          Log "Remoto ($($sesion.ip)): accion rechazada, solo en casa: $($a.tipo) $($a.op)"
          return Send-Respuesta $ctx 200 ([ordered]@{ ok = $false; codigo = 'solo-en-casa' })
        }
        Log ("{0}Accion: $($a.tipo) $($a.op) $($a.objetivo)$($a.app) $($a.id)" -f $(if ($remoto) { "Remoto ($($sesion.ip)): " } else { '' }))
        $r = Invoke-Accion $a
        # Lo que cambio se vuelve a medir enseguida (la pagina pide salud y diagnostico al terminar)
        Request-Tarea 'estado'
        return Send-Respuesta $ctx 200 $r
      }
      '/api/revisar' {
        $a = Read-Cuerpo $req
        $pedidas = @(@($a.tareas) | ForEach-Object { [string]$_ } | Where-Object { $Tareas.Contains($_) } | Select-Object -Unique)
        foreach ($k in $pedidas) {
          if ($k -eq 'reporte') { $null = Start-Reporte 'Regenerar la lista de candidatos' } else { Request-Tarea $k }
        }
        return Send-Respuesta $ctx 200 ([ordered]@{ ok = $true; tareas = $pedidas })
      }
    }
  }
  Send-Respuesta $ctx 404 'No existe' 'text/plain; charset=utf-8'
}

# ===================== Tareas en segundo plano =====================
# Dos runspaces con las funciones del panel cargadas: "rapido" (estado e ingesta) y "lento" (lo demas,
# de a una por vez). El proceso principal solo atiende la pagina, la bandeja y reparte el trabajo.
# reporte es un proceso aparte (Reporte-Espacio.ps1), igual que el boton "Regenerar lista".
$Tareas = [ordered]@{
  estado      = @{ Worker = 'rapido'; Comando = 'Get-Estado';        Seg = 10; SegSinPagina = 60 }
  ingesta     = @{ Worker = 'rapido'; Comando = 'Get-Ingesta';       Seg = 30 }
  respaldo    = @{ Worker = 'rapido'; Comando = 'Get-Respaldo';      Seg = 60 }
  salud       = @{ Worker = 'lento';  Comando = 'Get-Salud';         Seg = 60 * $MinSalud }
  amenazas    = @{ Worker = 'lento';  Comando = 'Get-Amenazas';      Seg = 60 * $MinSalud }
  diagnostico = @{ Worker = 'lento';  Comando = 'Get-Diagnostico';   Seg = 60 * $MinDiag }
  espacio     = @{ Worker = 'lento';  Comando = 'Get-Espacio $true'; Seg = 60 * $MinEspacio }
  reporte     = @{ Worker = $null;    Comando = $null;               Seg = 60 * $MinReporte }
}
$ahora0 = Get-Date
$demora = @{ estado = 0; ingesta = 1; respaldo = 2; salud = 3; amenazas = 6; diagnostico = 20; espacio = 45; reporte = 120 }
foreach ($k in @($Tareas.Keys)) {
  $t = $Tareas[$k]
  $t.Clave = $k; $t.Ultimo = $null; $t.Inicio = $null; $t.Corriendo = $false; $t.Pedido = $false; $t.Ms = $null; $t.Error = ''; $t.IdTrabajo = 0
  $t.Proximo = $ahora0.AddSeconds($demora[$k])
}
# La lista de candidatos se regenera solo si quedo vieja (la del mantenimiento de los domingos tambien cuenta)
if (Test-Path -LiteralPath $ArchCsv) {
  $Tareas.reporte.Ultimo = (Get-Item -LiteralPath $ArchCsv).LastWriteTime
  $prox = $Tareas.reporte.Ultimo.AddSeconds($Tareas.reporte.Seg)
  if ($prox -gt $Tareas.reporte.Proximo) { $Tareas.reporte.Proximo = $prox }
}

# Resultados: el JSON tal cual sale del trabajo, con un numero de version para mandar solo lo nuevo.
# Se guardan en panel\estado\datos-<tarea>.json: al reiniciar, la pagina muestra lo ultimo al instante.
$Datos = @{}
$Version = 1
$Utf8 = New-Object Text.UTF8Encoding $false
foreach ($k in @($Tareas.Keys)) {
  $f = Join-Path $DirEstado "datos-$k.json"
  if (-not (Test-Path -LiteralPath $f)) { continue }
  try {
    $txt = [IO.File]::ReadAllText($f, $Utf8)
    $null = $txt | ConvertFrom-Json
    $Datos[$k] = @{ Json = $txt; Version = 1 }
    $Tareas[$k].Ultimo = (Get-Item -LiteralPath $f).LastWriteTime
  } catch {}
}

function Set-Dato([string]$clave, [string]$json) {
  $script:Version++
  $Datos[$clave] = @{ Json = $json; Version = $script:Version }
  try { [IO.File]::WriteAllText((Join-Path $DirEstado "datos-$clave.json"), $json, $Utf8) } catch {}
}

function Request-Tarea([string]$clave) {
  $t = $Tareas[$clave]
  if ($t -and $t.Worker) { $t.Pedido = $true }
}

function Get-Intervalo($t) {
  if ($t.SegSinPagina -and ((Get-Date) - $script:UltimaVisita).TotalSeconds -gt 30) { return $t.SegSinPagina }
  $t.Seg
}

function Get-MetaTareas {
  $m = [ordered]@{}
  foreach ($t in $Tareas.Values) {
    $m[$t.Clave] = [ordered]@{
      ultimo = $(if ($t.Ultimo) { $t.Ultimo.ToString('s') } else { $null })
      proximo = $(if ($t.Corriendo) { $null } elseif ($t.Pedido) { (Get-Date).ToString('s') } else { $t.Proximo.ToString('s') })
      corriendo = [bool]$t.Corriendo; pedido = [bool]$t.Pedido
      desde = $(if ($t.Corriendo -and $t.Inicio) { $t.Inicio.ToString('s') } else { $null })
      ms = $t.Ms; error = $t.Error; cada = (Get-Intervalo $t)
    }
  }
  $m
}

function Get-Novedades([int]$desde) {
  # Una version mayor que la actual es de un arranque anterior: se manda todo
  if ($desde -gt $script:Version) { $desde = 0 }
  $partes = @(foreach ($k in @($Datos.Keys)) { $d = $Datos[$k]; if ($d.Version -gt $desde) { '"' + $k + '":' + $d.Json } })
  $meta = [ordered]@{
    version = $script:Version; inicio = $Inicio.ToString('s'); ahora = (Get-Date).ToString('s')
    tareas = (Get-MetaTareas); trabajos = @(Get-TrabajosEnCurso)
  }
  $j = ConvertTo-Json -InputObject $meta -Depth 6 -Compress
  $j.Substring(0, $j.Length - 1) + ',"datos":{' + ($partes -join ',') + '}}'
}

function New-Worker([string]$nombre) {
  $rs = [runspacefactory]::CreateRunspace()
  $rs.ThreadOptions = [Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
  $rs.Open()
  $rs.SessionStateProxy.SetVariable('Cache', $Cache)
  $ps = [powershell]::Create()
  $ps.Runspace = $rs
  # Carga las funciones del panel; mientras tanto el panel ya atiende la pagina
  $null = $ps.AddScript((". '{0}' -SoloFunciones -Puerto {1}" -f ($ScriptPanel -replace "'", "''"), $Puerto))
  @{ Nombre = $nombre; Ps = $ps; Rs = $rs; Async = $ps.BeginInvoke(); Tarea = $null; Inicio = Get-Date; Cargando = $true; Roto = $false }
}

function Remove-Worker($w) {
  # Sin esperar: si el trabajo esta trabado, Stop() y Dispose() bloquearian el panel
  try { $null = $w.Ps.BeginStop($null, $null) } catch {}
  try { $w.Rs.CloseAsync() } catch {}
}

function Get-MensajeExcepcion($e) {
  while ($e.InnerException) { $e = $e.InnerException }
  $e.Message
}

$UltimoErrorLog = @{}
function Receive-Worker($w) {
  if (-not $w.Async -or -not $w.Async.IsCompleted) { return }
  $json = $null; $err = ''
  try {
    $out = $w.Ps.EndInvoke($w.Async)
    if ($out.Count) { $json = [string]$out[$out.Count - 1] }
  }
  catch { $err = Get-MensajeExcepcion $_.Exception }
  # Los errores no terminales (una app que no respondio) ya quedan dentro del resultado
  $errFlujo = $(if ($w.Ps.Streams.Error.Count) { [string]$w.Ps.Streams.Error[0] } else { '' })
  $w.Ps.Streams.ClearStreams()
  $w.Async = $null
  if ($w.Cargando) {
    $w.Cargando = $false
    if ($err) { Log "Trabajos en segundo plano ($($w.Nombre)): no cargaron ($err)"; $w.Roto = $true }
    return
  }
  $t = $Tareas[$w.Tarea]
  $w.Tarea = $null
  if (-not $t) { return }
  $t.Corriendo = $false
  $t.Ms = [int]((Get-Date) - $t.Inicio).TotalMilliseconds
  $t.Proximo = (Get-Date).AddSeconds((Get-Intervalo $t))
  if ($json -and $json.StartsWith('{')) {
    $t.Error = ''; $t.Ultimo = Get-Date
    Set-Dato $t.Clave $json
    try { Update-Avisos $t.Clave $json } catch { Log "Avisos ($($t.Clave)): $($_.Exception.Message)" }
  }
  else {
    $t.Error = $(if ($err) { $err } elseif ($errFlujo) { $errFlujo } else { 'No devolvio datos' })
    if ($UltimoErrorLog[$t.Clave] -ne $t.Error) { Log "Tarea $($t.Clave): $($t.Error)"; $UltimoErrorLog[$t.Clave] = $t.Error }
  }
}

function Start-EnWorker($w, $t) {
  $w.Ps.Commands.Clear()
  $null = $w.Ps.AddScript("`$ProgressPreference = 'SilentlyContinue'; ConvertTo-Json -InputObject ($($t.Comando)) -Depth 10 -Compress")
  $w.Tarea = $t.Clave; $w.Inicio = Get-Date
  $t.Corriendo = $true; $t.Pedido = $false; $t.Inicio = Get-Date
  $w.Async = $w.Ps.BeginInvoke()
}

# Reporte de candidatos: el mismo trabajo que el boton "Regenerar lista" (uno a la vez, y no durante un borrado)
function Start-Reporte([string]$titulo) {
  $t = $Tareas.reporte
  if ($t.Corriendo -or @(Get-TrabajosEnCurso | Where-Object { $_.tipo -in 'borrar', 'reporte' }).Count) { return [ordered]@{ ok = $false; codigo = 'ocupado' } }
  $Cache.Remove('carpetas')
  $r = Start-Trabajo 'reporte' $titulo ("& '{0}'" -f (Join-Path $Raiz 'Reporte-Espacio.ps1'))
  $t.Corriendo = $true; $t.Inicio = Get-Date; $t.IdTrabajo = $r.trabajo; $t.Pedido = $false
  $r
}

$Workers = @{}
$LimiteSeg = 600   # un chequeo que tarda mas que esto se da por trabado
function Invoke-Planificador {
  $ahora = Get-Date
  foreach ($n in 'rapido', 'lento') {
    $w = $Workers[$n]
    if ($w) { Receive-Worker $w }
    if ($w -and $w.Async -and -not $w.Cargando -and ($ahora - $w.Inicio).TotalSeconds -gt $LimiteSeg) {
      $t = $Tareas[$w.Tarea]
      if ($t) { $t.Corriendo = $false; $t.Error = "Tardo mas de $([int]($LimiteSeg / 60)) minutos: se corto"; $t.Proximo = $ahora.AddSeconds((Get-Intervalo $t)) }
      Log "Trabajo $($w.Tarea) trabado: se reinicia el runspace $n"
      Remove-Worker $w; $w = $null
    }
    if ($w -and $w.Roto -and ($ahora - $w.Inicio).TotalSeconds -gt 60) { Remove-Worker $w; $w = $null }
    if (-not $w) { $Workers[$n] = New-Worker $n }
  }
  foreach ($t in @($Tareas.Values)) {
    if ($t.Corriendo -or (-not $t.Pedido -and $ahora -lt $t.Proximo)) { continue }
    if ($t.Clave -eq 'reporte') {
      $r = Start-Reporte 'Regenerar la lista de candidatos (automatico)'
      if (-not $r.ok) { $t.Proximo = $ahora.AddMinutes(5) }
      continue
    }
    $w = $Workers[$t.Worker]
    if (-not $w -or $w.Async -or $w.Roto) { continue }
    Start-EnWorker $w $t
  }
}

# Trabajos que terminaron (reporte, borrar, acciones con UAC): se vuelve a medir lo que cambiaron
function Update-Trabajos {
  foreach ($k in @($Trabajos.Keys)) {
    $tj = $Trabajos[$k]
    if ($tj.procesado) { continue }
    $x = Get-Trabajo $k
    if ($x.estado -eq 'corriendo') { continue }
    $tj.procesado = $true
    $tr = $Tareas.reporte
    if ($tr.Corriendo -and $tr.IdTrabajo -eq $k) {
      $tr.Corriendo = $false; $tr.Ultimo = Get-Date; $tr.Ms = [int]((Get-Date) - $tr.Inicio).TotalMilliseconds
      $tr.Proximo = (Get-Date).AddSeconds($tr.Seg)
      $tr.Error = $(if ($x.estado -eq 'ok') { '' } else { 'Reporte-Espacio.ps1 termino con error (ver el detalle del trabajo)' })
    }
    switch ($tj.tipo) {
      'reporte' { Request-Tarea 'espacio' }
      'borrar' { Request-Tarea 'espacio'; Request-Tarea 'estado' }
      'elevado' { Request-Tarea 'estado'; Request-Tarea 'salud'; Request-Tarea 'diagnostico' }
    }
  }
}

# ===================== Avisos de Windows y bandeja =====================
$Senal = [hashtable]::Synchronized(@{ Salir = $false; Abrir = $false; Revisar = $false; Log = $false; CerrarRemotas = $false })
$Resumen = @{ Caidos = @(); AmenazasGraves = 0; AmenazasLeves = 0; AvisosSalud = 0; FallasDiag = 0; AvisosDiag = 0; Cuarentena = 0; Revisar = 0; EspacioPausado = $false }
$Caidos = @{}        # id -> desde cuando no funciona
$Notificados = @{}   # id -> nombre (ya se aviso que se cayo)
$GuardianPausado = $null   # ultimo estado visto del guardian de espacio ($null = todavia no se leyo)
$ArchVistas = Join-Path $DirEstado 'avisos-amenazas.json'
$AmenazasVistas = @{}
if (Test-Path -LiteralPath $ArchVistas) { try { @(Get-Content -LiteralPath $ArchVistas -Raw | ConvertFrom-Json | ForEach-Object { $_ }) | ForEach-Object { $AmenazasVistas[[string]$_] = $true } } catch {} }
$ArchVistasIng = Join-Path $DirEstado 'avisos-ingesta.json'
$IngestaVistas = @{}
if (Test-Path -LiteralPath $ArchVistasIng) { try { @(Get-Content -LiteralPath $ArchVistasIng -Raw | ConvertFrom-Json | ForEach-Object { $_ }) | ForEach-Object { $IngestaVistas[[string]$_] = $true } } catch {} }

# Mismo criterio que estadoServicio() en app.js
function Test-Caido($s) {
  if ($s.estado -eq 'Apagado') { return $false }   # tunel con interruptor, apagado a proposito
  if ($s.tipo -eq 'contenedor') {
    if (-not $s.docker) { return $true }
    if (-not $s.motor) { return $false }
    if ($s.contenedor -ne 'running') { return $true }
  }
  if ($s.estado -eq 'Running') { return ($s.responde -eq $false) }
  $s.estado -notin 'StartPending', 'StopPending'
}

function Show-Aviso([string]$titulo, [string]$texto, [string]$tipo = 'Warning') {
  Log "Aviso: $titulo - $texto"
  if (-not $AvisosOn -or -not $Bandeja) { return }
  if ($titulo.Length -gt 63) { $titulo = $titulo.Substring(0, 62) + [char]0x2026 }
  if ($texto.Length -gt 250) { $texto = $texto.Substring(0, 249) + [char]0x2026 }
  try { $Bandeja.ShowBalloonTip(15000, $titulo, $texto, [Windows.Forms.ToolTipIcon]$tipo) } catch {}
}

function Update-Avisos([string]$clave, [string]$json) {
  $o = $json | ConvertFrom-Json
  $ahora = Get-Date
  switch ($clave) {
    'estado' {
      $abajo = @{}
      foreach ($s in @($o.servicios | ForEach-Object { $_ })) { if (Test-Caido $s) { $abajo[[string]$s.id] = [string]$s.nombre } }
      $Resumen.Caidos = @($abajo.Values)
      $volvieron = @()
      foreach ($id in @($Caidos.Keys)) {
        if ($abajo.ContainsKey($id)) { continue }
        $Caidos.Remove($id)
        if ($Notificados.ContainsKey($id)) { $volvieron += $Notificados[$id]; $Notificados.Remove($id) }
      }
      foreach ($id in $abajo.Keys) { if (-not $Caidos.ContainsKey($id)) { $Caidos[$id] = $ahora } }
      # Se avisa si sigue caido 3 minutos, y no en los primeros 5 del panel (al iniciar sesion Docker tarda en levantar)
      $nuevos = @()
      if (($ahora - $Inicio).TotalMinutes -ge 5) {
        foreach ($id in $abajo.Keys) {
          if (-not $Notificados.ContainsKey($id) -and ($ahora - $Caidos[$id]).TotalMinutes -ge 3) { $Notificados[$id] = $abajo[$id]; $nuevos += $abajo[$id] }
        }
      }
      if ($nuevos.Count) {
        $tit = $(if ($nuevos.Count -eq 1) { (T 'Se cay\u00f3 ') + $nuevos[0] } else { "Se cayeron $($nuevos.Count) servicios" })
        $txt = ($nuevos -join ', ') + $(if ($nuevos.Count -gt 1) { ' no funcionan' } else { ' no funciona' }) + (T ' hace m\u00e1s de 3 minutos. Toc\u00e1 para abrir el panel.')
        Show-Aviso $tit $txt 'Error'
      }
      elseif ($volvieron.Count) { Show-Aviso ((T 'Volvi\u00f3 a funcionar: ') + ($volvieron -join ', ')) (T 'Ya responde de nuevo.') 'Info' }
      # Guardian de espacio: se avisa cuando detiene las descargas (tambien si ya estaban detenidas al abrir el panel) y cuando las reanuda
      $g = $o.disco.guardian
      $pausa = [bool]($g -and $g.instalado -and $g.pausado)
      $Resumen.EspacioPausado = $pausa
      if ($pausa -and $GuardianPausado -ne $true) {
        $libre = [math]::Round([double]$o.disco.libre / 1GB)
        Show-Aviso (T 'Disco casi lleno: descargas detenidas') ((T "Quedan $libre GB libres. ") + $(if ($g.detenidas) { "Se detuvieron $($g.detenidas) descarga(s); " } else { '' }) + (T "se reanudan solas cuando haya $($g.reanudarGB) GB libres. Toc\u00e1 para ver qu\u00e9 borrar.")) 'Error'
      }
      elseif (-not $pausa -and $GuardianPausado -eq $true) { Show-Aviso (T 'Hay espacio de nuevo') (T 'Las descargas que se hab\u00edan detenido por falta de espacio se reanudaron.') 'Info' }
      $script:GuardianPausado = $pausa
    }
    'amenazas' {
      $actuales = [ordered]@{}
      foreach ($t in @($o.torrents | ForEach-Object { $_ })) { $actuales["t:$($t.hash)".ToLower()] = [string]$t.nombre }
      foreach ($a in @($o.archivos | ForEach-Object { $_ })) { $actuales["a:$($a.ruta)".ToLower()] = Split-Path -Leaf ([string]$a.ruta) }
      foreach ($d in @($o.defender | ForEach-Object { $_ })) { $actuales["d:$($d.ruta)|$($d.fecha)".ToLower()] = "$($d.amenaza): $(Split-Path -Leaf ([string]$d.ruta))" }
      # Si qBittorrent no respondio, sus torrents no "desaparecen": se conservan para no volver a avisar
      if (-not $o.okQbit) { foreach ($k in @($AmenazasVistas.Keys)) { if ($k.StartsWith('t:') -and -not $actuales.Contains($k)) { $actuales[$k] = '' } } }
      $nuevas = @($actuales.Keys | Where-Object { -not $AmenazasVistas.ContainsKey($_) })
      $script:AmenazasVistas = @{}
      foreach ($k in $actuales.Keys) { $AmenazasVistas[$k] = $true }
      try { ConvertTo-Json -InputObject @($actuales.Keys) -Compress | Set-Content -LiteralPath $ArchVistas -Encoding UTF8 } catch {}
      $graves = @($o.torrents | ForEach-Object { $_ } | Where-Object { $_.situacion -eq 'en-disco' }).Count + @($o.archivos | ForEach-Object { $_ }).Count + @($o.defender | ForEach-Object { $_ }).Count
      $Resumen.AmenazasGraves = $graves
      $Resumen.AmenazasLeves = [Math]::Max(0, $actuales.Count - $graves)
      if ($nuevas.Count) {
        Show-Aviso $(if ($nuevas.Count -eq 1) { 'Amenaza nueva en las descargas' } else { "$($nuevas.Count) amenazas nuevas en las descargas" }) `
          ([string]$actuales[$nuevas[0]] + $(if ($nuevas.Count -gt 1) { " y $($nuevas.Count - 1)" + (T ' m\u00e1s') }) + (T '. Toc\u00e1 para revisarlas en el panel.')) 'Warning'
      }
    }
    'ingesta' {
      # Lo que el modulo de ingesta manda a cuarentena (ejecutables, comprimidos raros) tambien es una amenaza
      $d = $(if ($o.ok) { $o.datos } else { $null })
      $cuar = @($(if ($d) { $d.cuarentena | ForEach-Object { $_ } }) | Where-Object { $_ })
      $Resumen.Cuarentena = $cuar.Count
      # Lo ignorado en el panel no cuenta para el color del icono
      $ign = @($o.ignorados | ForEach-Object { $_ } | Where-Object { $_ })
      $Resumen.Revisar = @($(if ($d) { $d.revisar | ForEach-Object { $_ } }) | Where-Object { $rvIng = $_; $rvIng -and -not ($ign | Where-Object { [string]$_.nombre -eq [string]$rvIng.nombre -and [string]$_.fecha -eq [string]$rvIng.fecha }) }).Count
      if (-not $d) { break }
      $actuales = [ordered]@{}
      foreach ($c in $cuar) { $actuales["i:$($c.ruta)|$($c.fecha)".ToLower()] = [string]$c.nombre }
      $nuevas = @($actuales.Keys | Where-Object { -not $IngestaVistas.ContainsKey($_) })
      $script:IngestaVistas = @{}
      foreach ($k in $actuales.Keys) { $IngestaVistas[$k] = $true }
      try { ConvertTo-Json -InputObject @($actuales.Keys) -Compress | Set-Content -LiteralPath $ArchVistasIng -Encoding UTF8 } catch {}
      if ($nuevas.Count) {
        Show-Aviso (T 'Ingesta: algo qued\u00f3 en cuarentena') `
          ([string]$actuales[$nuevas[0]] + $(if ($nuevas.Count -gt 1) { " y $($nuevas.Count - 1)" + (T ' m\u00e1s') }) + (T '. No se import\u00f3: revisalo en el panel.')) 'Warning'
      }
    }
    'salud' {
      $Resumen.AvisosSalud =@($o.items | ForEach-Object { $_ } | Where-Object { $_.nivel -in 'warning', 'error' }).Count + @($o.cola | ForEach-Object { $_ }).Count
    }
    'diagnostico' {
      $ch = @($o.chequeos | ForEach-Object { $_ })
      $Resumen.FallasDiag = @($ch | Where-Object { $_.estado -in 'falla', 'error' }).Count
      $Resumen.AvisosDiag = @($ch | Where-Object { $_.estado -eq 'aviso' }).Count
    }
  }
  Update-Bandeja
}

function Update-Bandeja {
  if (-not $Bandeja) { return }
  $r = $Resumen
  $problemas = $r.Caidos.Count + $r.AmenazasGraves + $r.FallasDiag + $r.Cuarentena + [int][bool]$r.EspacioPausado
  $avisos = $r.AmenazasLeves + $r.AvisosSalud + $r.AvisosDiag + $r.Revisar
  $nivel = $(if ($problemas) { 'falla' } elseif ($avisos) { 'aviso' } else { 'ok' })
  $txt = $(if ($r.Caidos.Count) { (T 'Ca\u00eddo: ') + ($r.Caidos -join ', ') }
    elseif ($r.EspacioPausado) { 'Disco casi lleno: descargas detenidas' }
    elseif ($problemas) { "$problemas problema$(if ($problemas -gt 1) { 's' })$(if ($avisos) { " - $avisos aviso$(if ($avisos -gt 1) { 's' })" })" }
    elseif ($avisos) { "Funciona - $avisos aviso$(if ($avisos -gt 1) { 's' })" }
    else { 'Todo en orden' })
  $txt = "Servidor de medios: $txt"
  if ($txt.Length -gt 63) { $txt = $txt.Substring(0, 62) + [char]0x2026 }
  if ($Bandeja.Text -ne $txt) { $Bandeja.Text = $txt }
  if ($script:NivelBandeja -ne $nivel) { $Bandeja.Icon = $Iconos[$nivel]; $script:NivelBandeja = $nivel }
}

function New-Bandeja {
  Add-Type -AssemblyName System.Windows.Forms
  . (Join-Path $Panel 'Panel-Icono.ps1')
  $script:Iconos = @{ neutro = (New-IconoPanel '#3b5bdb'); ok = (New-IconoPanel '#17804a'); aviso = (New-IconoPanel '#d08700'); falla = (New-IconoPanel '#c42b2b') }
  $b = New-Object Windows.Forms.NotifyIcon
  $b.Icon = $Iconos.neutro
  $b.Text = 'Servidor de medios: revisando...'
  $menu = New-Object Windows.Forms.ContextMenuStrip
  $s = $Senal
  $it = $menu.Items.Add('Abrir el panel'); $it.Font = New-Object Drawing.Font($it.Font, [Drawing.FontStyle]::Bold)
  $it.add_Click({ $s.Abrir = $true }.GetNewClosure())
  $menu.Items.Add('Revisar todo ahora').add_Click({ $s.Revisar = $true }.GetNewClosure())
  $menu.Items.Add('Ver el registro (log)').add_Click({ $s.Log = $true }.GetNewClosure())
  if ($HostRemoto) { $menu.Items.Add('Cerrar las sesiones de afuera').add_Click({ $s.CerrarRemotas = $true }.GetNewClosure()) }
  $null = $menu.Items.Add('-')
  $menu.Items.Add((T 'Cerrar el panel (vuelve al pr\u00f3ximo inicio de sesi\u00f3n)')).add_Click({ $s.Salir = $true }.GetNewClosure())
  $b.ContextMenuStrip = $menu
  $b.add_MouseClick({ param($o, $e) if ($e.Button -eq [Windows.Forms.MouseButtons]::Left) { $s.Abrir = $true } }.GetNewClosure())
  $b.add_BalloonTipClicked({ $s.Abrir = $true }.GetNewClosure())
  $b.Visible = $true
  $b
}

# Limpieza: archivos de trabajos viejos y el log del panel
function Clear-EstadoViejo {
  Get-ChildItem -LiteralPath $DirEstado -File | Where-Object { $_.Name -match '^(trabajo|accion)-' -and $_.LastWriteTime -lt (Get-Date).AddDays(-7) } | Remove-Item -ErrorAction SilentlyContinue
  $lg = Get-Item -LiteralPath $LogPanel -ErrorAction SilentlyContinue
  if ($lg -and $lg.Length -gt 2MB) { Move-Item -LiteralPath $LogPanel -Destination "$LogPanel.anterior" -Force -ErrorAction SilentlyContinue }
}

$Ritmo = @{ Plan = [datetime]::MinValue; Trab = [datetime]::MinValue; Limpieza = [datetime]::MinValue; Error = [datetime]::MinValue }
function Invoke-Ciclo {
  try {
    if ($Bandeja) { [Windows.Forms.Application]::DoEvents() }
    if ($Senal.Abrir) { $Senal.Abrir = $false; Open-Ventana $Puerto $Token }
    if ($Senal.Revisar) { $Senal.Revisar = $false; foreach ($k in @($Tareas.Keys)) { Request-Tarea $k } }
    if ($Senal.Log) { $Senal.Log = $false; Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$LogPanel`"" }
    if ($Senal.CerrarRemotas) {
      $Senal.CerrarRemotas = $false
      $n = Close-SesionesRemotas 'desde el icono de la bandeja'
      Show-AvisoSeguridad 'Sesiones de afuera cerradas' ("Se cerraron $n. Para volver a entrar desde afuera hace falta la clave.")
    }
    $ahora = Get-Date
    if (($ahora - $Ritmo.Plan).TotalMilliseconds -ge 500) { $Ritmo.Plan = $ahora; Invoke-Planificador }
    if (($ahora - $Ritmo.Trab).TotalSeconds -ge 2) { $Ritmo.Trab = $ahora; Update-Trabajos }
    if (($ahora - $Ritmo.Limpieza).TotalHours -ge 12) { $Ritmo.Limpieza = $ahora; Clear-EstadoViejo }
  }
  catch {
    # Un error aca no tiene que tirar el panel; se anota como mucho una vez por minuto
    if (((Get-Date) - $Ritmo.Error).TotalSeconds -gt 60) { $Ritmo.Error = Get-Date; Log "Error en el ciclo: $($_.Exception.Message)" }
  }
}

# ===================== Arranque =====================
# --- Una sola instancia: si ya hay un panel corriendo (y es este panel), se abre otra ventana del mismo ---
function Get-InstanciaViva {
  if (-not (Test-Path -LiteralPath $ArchInstancia)) { return $null }
  try {
    $i = Get-Content -LiteralPath $ArchInstancia -Raw | ConvertFrom-Json
    if (-not (Get-Process -Id $i.Pid -ErrorAction SilentlyContinue)) { return $null }
    $reto = New-Aleatorio 16
    $resp = Invoke-WebRequest -Uri "http://127.0.0.1:$($i.Puerto)/ping?r=$reto" -UseBasicParsing -TimeoutSec 5
    if (Test-Igual ([string]$resp.Content).Trim() (Get-Firma $i.Token $reto)) { return $i }
  } catch {}
  $null
}
$viva = Get-InstanciaViva
if ($viva) {
  if (-not $Servicio -and -not $SinNavegador) { Open-Ventana $viva.Puerto $viva.Token }
  return
}

$Token = New-Aleatorio 32
$NombreCookie = "panel_media_$Puerto"
function New-Escucha([bool]$conRemoto) {
  $l = New-Object Net.HttpListener
  $l.Prefixes.Add("http://127.0.0.1:$Puerto/")
  # El nombre publico necesita la reserva que hace Panel-Remoto.ps1 (netsh http add urlacl, con administrador)
  if ($conRemoto) { $l.Prefixes.Add("http://$($HostRemoto):$PuertoRemoto/") }
  $l.Start()
  $l
}
$listener = $null
if ($HostRemoto) {
  try { $listener = New-Escucha $true; Read-SesionesRemotas; Log "Acceso desde afuera: escuchando para $HostRemoto en el puerto $PuertoRemoto" }
  catch {
    Log "Acceso desde afuera apagado: no se pudo escuchar para $HostRemoto en el puerto $PuertoRemoto ($($_.Exception.Message)). Corre Acceso-Remoto.bat."
    $HostRemoto = ''
  }
}
try { if (-not $listener) { $listener = New-Escucha $false } }
catch {
  Log "No se pudo escuchar en 127.0.0.1:$Puerto ($($_.Exception.Message)). Cambia Panel.Puerto en config.local.json si otro programa lo usa."
  if (-not $Servicio) {
    Add-Type -AssemblyName System.Windows.Forms
    $msg = (T "El puerto $Puerto est\u00e1 ocupado por otro programa.`n`nCambi\u00e1 Panel.Puerto en ") + (Join-Path $Raiz 'config.local.json') + (T ' y volv\u00e9 a abrir el panel.')
    $null = [Windows.Forms.MessageBox]::Show($msg, 'Panel del servidor de medios', 'OK', 'Warning')
  }
  exit 1
}
$Inicio = Get-Date
$UltimaVisita = [datetime]::MinValue
[ordered]@{ Pid = $PID; Puerto = $Puerto; Token = $Token; Inicio = $Inicio.ToString('s') } | ConvertTo-Json | Set-Content -LiteralPath $ArchInstancia -Encoding UTF8
Log "Panel iniciado en http://127.0.0.1:$Puerto (pid $PID$(if ($Servicio) { ', al iniciar sesion' }))"
Clear-EstadoViejo
$Ritmo.Limpieza = Get-Date
$Bandeja = $null
try { $Bandeja = New-Bandeja } catch { Log "Sin icono en la bandeja: $($_.Exception.Message)" }
Invoke-Planificador
if (-not $Servicio -and -not $SinNavegador) { Open-Ventana $Puerto $Token }

$CodigoSalida = 0
try {
  while (-not $Senal.Salir) {
    $ar = $listener.BeginGetContext($null, $null)
    while (-not $ar.AsyncWaitHandle.WaitOne(150)) {
      Invoke-Ciclo
      if ($Senal.Salir) { break }
    }
    if ($Senal.Salir) { break }
    $ctx = $listener.EndGetContext($ar)
    try { Invoke-Pedido $ctx }
    catch {
      Log "Error en $($ctx.Request.HttpMethod) $($ctx.Request.Url.AbsolutePath) (puerto $($ctx.Request.LocalEndPoint.Port)): $($_.Exception.Message)"
      # Hacia afuera no se muestra el detalle (rutas, nombres internos), salvo que ya haya una sesion valida
      $detalle = $_.Exception.Message
      if ($ctx.Request.LocalEndPoint.Port -eq $PuertoRemoto) { try { if (-not (Get-SesionRemota $ctx.Request)) { $detalle = 'Error interno' } } catch { $detalle = 'Error interno' } }
      try { Send-Respuesta $ctx 500 ([ordered]@{ error = $detalle }) } catch {}
    }
    Invoke-Ciclo
  }
}
catch { Log "Error fatal: $($_.Exception.Message)"; $CodigoSalida = 1 }
finally {
  if ($Bandeja) { $Bandeja.Visible = $false; $Bandeja.Dispose() }
  foreach ($w in @($Workers.Values)) { Remove-Worker $w }
  $listener.Stop(); $listener.Close()
  Remove-Item -LiteralPath $ArchInstancia -ErrorAction SilentlyContinue
  Log 'Panel cerrado'
}
exit $CodigoSalida
