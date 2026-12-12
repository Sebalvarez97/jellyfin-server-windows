<#
  Respaldo-Lib.ps1 - Lo que comparten Respaldo-Media.ps1, Configurar-Respaldo.ps1 y Restaurar-Media.ps1.
  Se carga con dot-source despues de Config-Media.ps1.

  Donde queda cada cosa (C:\ProgramData\MediaStack\respaldo, solo SYSTEM y Administradores):
    rclone.conf          destinos (tokens de Drive/OneDrive y remotos cifrados). Cifrado con la funcion de rclone
                         para cifrar su configuracion: sin clave-config.dpapi no se puede abrir.
    clave-config.dpapi   la clave de rclone.conf, protegida con DPAPI de esta maquina (no sirve en otra PC)
    github-<destino>\    copia local del repositorio privado (destino GitHub) y su deploy key
    trabajo\<fecha>\     el respaldo que se arma antes de subirlo (se borra al terminar)
  Estado del ultimo respaldo (sin secretos, lo lee el panel): C:\ProgramData\MediaStack\respaldo-estado.json

  La passphrase del respaldo la elige el usuario y se guarda (ofuscada) dentro de rclone.conf, que esta cifrado.
  Para recuperar sin esta PC alcanza con la cuenta del destino y la passphrase: ver LEEME que se sube a cada destino.
#>

$script:DirRespaldo = 'C:\ProgramData\MediaStack\respaldo'
$script:RcloneConf = Join-Path $script:DirRespaldo 'rclone.conf'
$script:ClaveConf = Join-Path $script:DirRespaldo 'clave-config.dpapi'
$script:EstadoRespaldo = 'C:\ProgramData\MediaStack\respaldo-estado.json'
$script:TareaRespaldo = 'Media - Respaldo'
$script:EntropiaDpapi = [Text.Encoding]::UTF8.GetBytes('MediaStack-Respaldo-v1')
Add-Type -AssemblyName System.Security

# --- Configuracion: destinos normalizados ---
# Tipos: carpeta (disco o \\red), gdrive, onedrive, github. Fuera de esta PC el cifrado es obligatorio.
function Get-DestinosRespaldo($cfg) {
  $r = New-Object System.Collections.Generic.List[object]
  foreach ($d in @($cfg.Respaldo.Destinos)) {
    if (-not $d -or -not $d.Tipo) { continue }
    $tipo = ([string]$d.Tipo).ToLower()
    if ($tipo -notin 'carpeta', 'gdrive', 'onedrive', 'github') { throw "Destino de respaldo desconocido: $tipo" }
    $nombre = $(if ($d.Nombre) { ([string]$d.Nombre).ToLower() } else { $tipo })
    if ($nombre -notmatch '^[a-z0-9][a-z0-9-]{0,30}$') { throw "Nombre de destino invalido: $nombre (letras, numeros y guiones)" }
    $ruta = [string]$d.Ruta
    if (-not $ruta) { $ruta = $(if ($tipo -eq 'carpeta') { '' } else { 'MediaStack-Respaldo' }) }
    if ($tipo -eq 'carpeta' -and -not $ruta) { throw "El destino $nombre (carpeta) no tiene Ruta" }
    $local = ($tipo -eq 'carpeta' -and $ruta -match '^[A-Za-z]:\\')
    $cifrar = $(if ($local) { [bool]$d.Cifrar } else { $true })
    $copias = 8; if ($d.Copias) { $copias = [Math]::Max(1, [int]$d.Copias) }
    $r.Add([pscustomobject]@{ Nombre = $nombre; Tipo = $tipo; Ruta = $ruta; Copias = $copias; Cifrar = $cifrar; Local = $local })
  }
  # Formato anterior: Respaldo.Carpeta + Semanas = una carpeta sin cifrar
  if (-not $r.Count -and $cfg.Respaldo.Carpeta) {
    $r.Add([pscustomobject]@{ Nombre = 'carpeta'; Tipo = 'carpeta'; Ruta = [string]$cfg.Respaldo.Carpeta; Copias = [Math]::Max(1, [int]$cfg.Respaldo.Semanas)
        Cifrar = $false; Local = ([string]$cfg.Respaldo.Carpeta -match '^[A-Za-z]:\\') })
  }
  $nombres = @($r | ForEach-Object Nombre)
  if (@($nombres | Select-Object -Unique).Count -ne $nombres.Count) { throw 'Hay dos destinos de respaldo con el mismo Nombre' }
  $r.ToArray()
}

# A donde apunta rclone para los archivos del respaldo (un remoto cifrado o una carpeta tal cual)
function Get-RemotoDatos($d) {
  if ($d.Tipo -eq 'carpeta' -and -not $d.Cifrar) { return $d.Ruta }
  "$($d.Nombre):"
}
# La base sin cifrar: ahi va el LEEME y, adentro, la carpeta "cifrado"
function Get-RemotoBase($d) {
  switch ($d.Tipo) {
    'carpeta' { $d.Ruta }
    'github' { Join-Path (Get-DirGithub $d) 'repo' }
    default { "$($d.Nombre)-base:$($d.Ruta)" }
  }
}
function Get-DirGithub($d) { Join-Path $script:DirRespaldo "github-$($d.Nombre)" }

# --- Permisos: solo SYSTEM y Administradores (y opcionalmente quien lo corre) ---
function Set-AclPrivada([string]$ruta, [switch]$ConUsuarioActual) {
  $g = @('*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)F')
  if ($ConUsuarioActual) { $g += "*$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value):(OI)(CI)F" }
  & icacls.exe $ruta /inheritance:r /grant:r @g /c /q | Out-Null
  if ($LASTEXITCODE) { throw "icacls no pudo proteger $ruta" }
}
function Initialize-DirRespaldo {
  if (-not (Test-Path -LiteralPath $script:DirRespaldo)) { New-Item -ItemType Directory -Force -Path $script:DirRespaldo | Out-Null }
  if (-not (Get-Acl -LiteralPath $script:DirRespaldo).AreAccessRulesProtected) { Set-AclPrivada $script:DirRespaldo }
}

# --- rclone ---
# Solo se acepta un rclone en carpetas que nada mas puede escribir un administrador: la tarea corre como SYSTEM y
# un rclone.exe en el perfil de un usuario se podria reemplazar para correr cualquier cosa como SYSTEM.
function Get-Rclone {
  $c = @(
    (Join-Path $script:DirRespaldo 'bin\rclone.exe'),
    "$env:ProgramFiles\rclone\rclone.exe",
    "$env:ProgramFiles\WinGet\Links\rclone.exe"
  )
  $c += @(Get-ChildItem -Path "$env:ProgramFiles\WinGet\Packages\Rclone.Rclone_*\rclone-*\rclone.exe" -ErrorAction SilentlyContinue |
      Sort-Object LastWriteTime -Descending | ForEach-Object FullName)
  foreach ($x in $c) { if ($x -and (Test-Path -LiteralPath $x)) { return $x } }
  $null
}

# Deja un rclone en un lugar valido para Get-Rclone. Primero winget para toda la maquina; si no lo instala (pasa
# cuando ya hay uno instalado solo para el usuario), baja el zip oficial de downloads.rclone.org, verifica el
# SHA-256 contra SHA256SUMS y copia rclone.exe a respaldo\bin (solo SYSTEM y Administradores). Pide administrador.
$script:VersionRclone = '1.76.0'
function Install-Rclone {
  $r = Get-Rclone
  if ($r) { return $r }
  $w = Get-Command winget.exe -ErrorAction SilentlyContinue
  if ($w) {
    Write-Host '  Instalando rclone con winget (para toda la maquina)...'
    $o = @(& $w.Source install --id Rclone.Rclone --exact --scope machine --silent --source winget --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1)
    $r = Get-Rclone
    if ($r) { return $r }
    $ult = @($o | ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '\w{3}' }) | Select-Object -Last 1
    Write-Host "  winget no lo dejo para toda la maquina: $ult" -ForegroundColor Yellow
  }
  $v = $script:VersionRclone
  $nombre = "rclone-v$v-windows-amd64.zip"
  $base = "https://downloads.rclone.org/v$v"
  Write-Host "  Bajando $nombre de downloads.rclone.org..."
  Initialize-DirRespaldo
  $tmp = Join-Path $script:DirRespaldo 'bin-bajando'
  if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
  New-Item -ItemType Directory -Path $tmp | Out-Null
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $sums = (Invoke-WebRequest "$base/SHA256SUMS" -UseBasicParsing).Content
    if ($sums -is [byte[]]) { $sums = [Text.Encoding]::ASCII.GetString($sums) }
    $m = [regex]::Match($sums, '(?im)^([0-9a-f]{64})\s+' + [regex]::Escape($nombre) + '\s*$')
    if (-not $m.Success) { throw "SHA256SUMS no tiene el hash de $nombre" }
    $zip = Join-Path $tmp $nombre
    Invoke-WebRequest "$base/$nombre" -OutFile $zip -UseBasicParsing
    if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $m.Groups[1].Value.ToUpperInvariant()) { throw "El hash de $nombre no coincide con SHA256SUMS" }
    Expand-Archive -LiteralPath $zip -DestinationPath (Join-Path $tmp 'x') -Force
    $exe = Get-ChildItem -Path (Join-Path $tmp 'x') -Recurse -Filter rclone.exe | Select-Object -First 1
    if (-not $exe) { throw "$nombre no trae rclone.exe" }
    $bin = Join-Path $script:DirRespaldo 'bin'
    if (-not (Test-Path -LiteralPath $bin)) { New-Item -ItemType Directory -Path $bin | Out-Null }
    Copy-Item -LiteralPath $exe.FullName -Destination (Join-Path $bin 'rclone.exe') -Force
  } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
  $r = Get-Rclone
  if (-not $r) { throw 'No se pudo instalar rclone' }
  $r
}

function Protect-Dpapi([string]$t) {
  [Convert]::ToBase64String([Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($t), $script:EntropiaDpapi, 'LocalMachine'))
}
function Unprotect-Dpapi([string]$b64) {
  [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($b64.Trim()), $script:EntropiaDpapi, 'LocalMachine'))
}
function Get-ClaveConfig {
  if (-not (Test-Path -LiteralPath $script:ClaveConf)) { throw "Falta $($script:ClaveConf): corre Configurar-Respaldo.bat" }
  Unprotect-Dpapi (Get-Content -LiteralPath $script:ClaveConf -Raw)
}

# Comillas para la linea de comandos de Windows (reglas de CommandLineToArgvW)
function ConvertTo-ArgWin([string]$a) {
  if ($a -ne '' -and $a -notmatch '[\s"]') { return $a }
  '"' + ([regex]::Replace($a, '(\\*)("|$)', { param($m) $m.Groups[1].Value + $m.Groups[1].Value + $(if ($m.Groups[2].Value) { '\"' } else { '' }) })) + '"'
}

# Corre rclone con la configuracion del respaldo. La clave de rclone.conf va solo en el entorno del proceso hijo.
#   -Interactivo: hereda la consola (para la autorizacion en el navegador y las preguntas de rclone)
#   -Conf / -ClaveConf: otra configuracion (la temporal de Restaurar-Media.ps1)
function Invoke-Rclone {
  param([string[]]$Argumentos, [switch]$Interactivo, [switch]$CapturarSalida, [string]$Conf = $script:RcloneConf, [string]$ClaveConf, [switch]$SinConfig)
  $exe = Get-Rclone
  if (-not $exe) { throw 'No esta rclone (Configurar-Respaldo.bat lo instala)' }
  $todos = @()
  if (-not $SinConfig) { $todos += @('--config', $Conf, '--ask-password=false') }
  $todos += $Argumentos
  $psi = New-Object Diagnostics.ProcessStartInfo $exe
  $psi.Arguments = (($todos | ForEach-Object { ConvertTo-ArgWin $_ }) -join ' ')
  $psi.UseShellExecute = $false
  if (-not $SinConfig) {
    if (-not $ClaveConf) { $ClaveConf = Get-ClaveConfig }
    $psi.EnvironmentVariables['RCLONE_CONFIG_PASS'] = $ClaveConf
  }
  # -Interactivo -CapturarSalida: lo que rclone pregunta o avisa (stderr) se ve en la consola; la salida (un token) no
  if ($CapturarSalida) { $psi.RedirectStandardOutput = $true }
  elseif (-not $Interactivo) { $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true }
  $p = [Diagnostics.Process]::Start($psi)
  $out = ''; $err = ''
  if ($CapturarSalida) { $out = $p.StandardOutput.ReadToEnd() }
  elseif (-not $Interactivo) {
    $tErr = $p.StandardError.ReadToEndAsync()
    $out = $p.StandardOutput.ReadToEnd()
    $err = $tErr.Result
  }
  $p.WaitForExit()
  [pscustomobject]@{ Codigo = $p.ExitCode; Salida = $out; Error = $err }
}
# Igual, pero falla con el error de rclone
function Invoke-RcloneOk {
  param([string[]]$Argumentos, [string]$Conf = $script:RcloneConf, [string]$ClaveConf)
  $r = Invoke-Rclone -Argumentos $Argumentos -Conf $Conf -ClaveConf $ClaveConf
  if ($r.Codigo -ne 0) {
    $e = (($r.Error -split "`n") | Where-Object { $_ -match 'ERROR|CRITICAL|Failed|error' } | Select-Object -Last 3) -join ' | '
    if (-not $e) { $e = ($r.Error -split "`n" | Select-Object -Last 2) -join ' ' }
    throw "rclone $($Argumentos[0]) fallo ($($r.Codigo)): $e"
  }
  $r.Salida
}

# Carpetas con fecha que hay en un destino (aaaa-mm-dd), de la mas nueva a la mas vieja
function Get-FechasRespaldo([string]$remoto, [string]$Conf = $script:RcloneConf, [string]$ClaveConf) {
  $s = Invoke-RcloneOk -Argumentos @('lsf', '--dirs-only', $remoto) -Conf $Conf -ClaveConf $ClaveConf
  @($s -split "`r?`n" | ForEach-Object { $_.TrimEnd('/') } | Where-Object { $_ -match '^\d{4}-\d{2}-\d{2}$' } | Sort-Object -Descending)
}

# Une remoto y subcarpeta sin importar si es "drive:x", "drive:" o "F:\x"
function Join-Remoto([string]$base, [string]$sub) {
  if ($base -match ':$') { return "$base$sub" }
  if ($base -match '^[A-Za-z]:\\|^\\\\') { return (Join-Path $base $sub) }
  "$($base.TrimEnd('/'))/$sub"
}

# --- Texto que se sube sin cifrar a cada destino: como recuperar sin esta PC (no tiene secretos) ---
function Get-TextoLeeme($d) {
  $donde = $(switch ($d.Tipo) { 'gdrive' { "Google Drive, carpeta $($d.Ruta)" } 'onedrive' { "OneDrive, carpeta $($d.Ruta)" } 'github' { 'este repositorio' } default { $d.Ruta } })
  $cifr = $(if ($d.Cifrar) { 'cifrado' } else { 'sin cifrar' })
  @"
Respaldo del servidor de medios (Jellyfin, Radarr, Sonarr, Prowlarr, Bazarr, Seerr)
==============================================================================
Donde:   $donde
Formato: una carpeta por fecha (aaaa-mm-dd) dentro de "$(if ($d.Cifrar) { 'cifrado' } else { '.' })", $cifr.

Esta carpeta NO tiene claves. Para abrir el respaldo hace falta:
  1. la cuenta donde esta guardado, y
  2. la passphrase del respaldo (la eligio quien lo configuro; no esta en ningun lado mas).

Como recuperar desde cualquier PC:
  A) Con el proyecto (recomendado): clonar https://github.com/Sebalvarez97/jellyfin-server-windows
     - Windows: instalar con Instalar.bat y despues correr Restaurar-Media.bat
     - Linux (Docker): ./instalar.sh y despues ./restaurar.sh
     Piden autorizar la cuenta en el navegador y la passphrase, bajan el ultimo respaldo y restauran cada app.

  B) Solo con rclone (https://rclone.org):
     rclone config    -> nuevo remoto "base" del tipo de esta cuenta (drive, onedrive o local)
                         en drive: scope drive.readonly (drive.file solo ve lo subido con el mismo Client ID)
     rclone config    -> nuevo remoto "respaldo", tipo crypt:
                           remote = base:$(if ($d.Tipo -in 'gdrive','onedrive') { "$($d.Ruta)/cifrado" } else { 'cifrado' })
                           filename_encryption = standard, directory_name_encryption = true
                           password = la passphrase, password2 = vacio
     rclone lsd respaldo:                         (lista las fechas)
     rclone copy respaldo:aaaa-mm-dd .\restaurar  (baja y descifra)
     Adentro: zips de cada app (se restauran desde su propia pantalla de Backup), la base de Seerr,
     config.local.json, secretos\ y lo-visto.json. Ver docs\ARQUITECTURA.md, seccion Respaldo.
"@
}

# --- Estado para el panel ---
function Save-EstadoRespaldo($obj) {
  $dir = Split-Path $script:EstadoRespaldo
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $tmp = "$($script:EstadoRespaldo).tmp"
  $obj | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $tmp -Encoding UTF8
  Move-Item -LiteralPath $tmp -Destination $script:EstadoRespaldo -Force
}
