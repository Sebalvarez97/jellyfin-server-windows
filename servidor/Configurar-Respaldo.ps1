<#
  Configurar-Respaldo.ps1 - Asistente del respaldo: que se respalda, a donde, cuando, y la passphrase.
  Lo abre Configurar-Respaldo.bat (pide administrador) y la fase "Respaldo" del instalador. Se puede volver a
  correr: muestra lo que hay y deja agregar o quitar destinos sin perder los anteriores.

    1. Instala rclone para toda la maquina (winget) si falta.
    2. Alcance (configuracion, datos o todo), dia y hora.
    3. Destinos: carpeta (disco o \\red), Google Drive, OneDrive, repositorio privado de GitHub.
       Drive y OneDrive se autorizan en TU navegador (rclone abre la pagina de Google o Microsoft).
       GitHub: genera una deploy key y vos la agregas en el repositorio.
    4. Passphrase (la primera vez): la elegis vos, se escribe dos veces y no se muestra. Guardala en tu gestor de
       contrasenas: sin ella el respaldo no se puede abrir, ni siquiera desde esta PC si se rompe.
    5. Prueba cada destino (sube, lee y borra un archivo cifrado) y crea la tarea "Media - Respaldo".

  -SinTarea          no crea ni cambia la tarea programada
  -Raiz <carpeta>    carpeta del servidor (por defecto, la de este script)
#>
param(
  [string]$Raiz = $PSScriptRoot,
  [switch]$SinTarea
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'Config-Media.ps1')
. (Join-Path $PSScriptRoot 'Respaldo-Lib.ps1')
$archivoCfg = Join-Path $Raiz 'config.local.json'
$cfg = Get-ConfigMedia $archivoCfg

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Hay que ejecutarlo como administrador (usa Configurar-Respaldo.bat).' }

function Titulo([string]$t) { Write-Host ''; Write-Host "== $t" -ForegroundColor Cyan }
function Bien([string]$t) { Write-Host "  [OK] $t" -ForegroundColor Green }
function Ojo([string]$t) { Write-Host "  [!] $t" -ForegroundColor Yellow }
function Preguntar([string]$texto, [string]$pred) {
  $r = Read-Host $(if ($pred) { "  $texto [$pred]" } else { "  $texto" })
  if ("$r".Trim()) { "$r".Trim() } else { $pred }
}
function Preguntar-SiNo([string]$texto, [bool]$pred = $true) {
  $r = Read-Host ("  $texto " + $(if ($pred) { '[SI/no]' } else { '[si/NO]' }))
  if (-not "$r".Trim()) { return $pred }
  ("$r".Trim().Normalize('FormD') -replace '\p{Mn}', '').ToUpper() -in 'SI', 'S'
}
function Get-Plano([Security.SecureString]$s) {
  $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
  try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

Write-Host ''
Write-Host '  Respaldo del servidor de medios - configuracion' -ForegroundColor Cyan

# --- 1. rclone para toda la maquina ---
Titulo 'rclone'
Bien "rclone: $(Install-Rclone)"
Initialize-DirRespaldo

# Configuracion de rclone cifrada con una clave aleatoria guardada con DPAPI de esta maquina
if (-not (Test-Path -LiteralPath $script:ClaveConf)) {
  $bytes = New-Object byte[] 32; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
  $claveNueva = [Convert]::ToBase64String($bytes)
  Set-Content -LiteralPath $script:ClaveConf -Value (Protect-Dpapi $claveNueva) -Encoding ASCII
  if (Test-Path -LiteralPath $script:RcloneConf) { Remove-Item -LiteralPath $script:RcloneConf -Force }
}
$claveConf = Get-ClaveConfig
if (-not (Test-Path -LiteralPath $script:RcloneConf)) {
  Set-Content -LiteralPath $script:RcloneConf -Value '' -Encoding ASCII
  $exe = Get-Rclone
  $env:MS_CLAVE_TMP = $claveConf
  try {
    $cmd = 'powershell -NoProfile -Command [Environment]::GetEnvironmentVariable(''MS_CLAVE_TMP'')'
    & $exe --config $script:RcloneConf config encryption set --password-command $cmd 2>&1 | Out-Null
  }
  finally { Remove-Item Env:\MS_CLAVE_TMP -ErrorAction SilentlyContinue }
  if (-not ((Get-Content -LiteralPath $script:RcloneConf -Raw) -match 'RCLONE_ENCRYPT_V0')) { throw 'No se pudo cifrar la configuracion de rclone' }
}
Bien "configuracion de rclone cifrada en $($script:RcloneConf)"

function Get-Remotos { @((Invoke-RcloneOk -Argumentos @('listremotes') -ClaveConf $claveConf) -split "`r?`n" | Where-Object { $_ } | ForEach-Object { $_.TrimEnd(':') }) }
function Get-SeccionRemoto([string]$n) { (Invoke-RcloneOk -Argumentos @('config', 'dump') -ClaveConf $claveConf | ConvertFrom-Json).$n }

# --- 2. Alcance, dia y hora ---
Titulo 'Que se respalda y cuando'
Write-Host '  configuracion  listas de Radarr/Sonarr/Prowlarr, Bazarr, usuarios y lo visto de Jellyfin, pedidos de Seerr, claves (~12 MB)'
Write-Host '  datos          lo anterior + metadata de Jellyfin: imagenes, NFO, trickplay (~0,5 GB por copia)'
Write-Host '  todo           lo anterior + peliculas y series (cientos de GB; solo para un disco o una red con lugar)'
$alcPred = $(if ($cfg.Respaldo.Alcance) { [string]$cfg.Respaldo.Alcance } else { 'configuracion' })
do { $alcance = (Preguntar 'Alcance (configuracion, datos, todo)' $alcPred).ToLower() } while ($alcance -notin 'configuracion', 'datos', 'todo')
$dias = [ordered]@{ domingo = 'Sunday'; lunes = 'Monday'; martes = 'Tuesday'; miercoles = 'Wednesday'; jueves = 'Thursday'; viernes = 'Friday'; sabado = 'Saturday' }
$diaPred = $(if ($cfg.Respaldo.Dia) { [string]$cfg.Respaldo.Dia } else { 'domingo' })
do { $dia = ((Preguntar 'Dia de la semana' $diaPred).ToLower().Normalize('FormD') -replace '\p{Mn}', '') } while (-not $dias.Contains($dia))
$horaPred = $(if ($cfg.Respaldo.Hora) { [string]$cfg.Respaldo.Hora } else { '04:30' })
do { $hora = Preguntar 'Hora (HH:mm; el mantenimiento corre los domingos 04:00)' $horaPred } while ($hora -notmatch '^([01]\d|2[0-3]):[0-5]\d$')

# --- 3. Destinos ---
$destinos = New-Object System.Collections.Generic.List[object]
foreach ($d in @(Get-DestinosRespaldo $cfg)) {
  $o = [ordered]@{ Nombre = $d.Nombre; Tipo = $d.Tipo; Ruta = $d.Ruta; Copias = $d.Copias }
  if ($d.Tipo -eq 'carpeta' -and $d.Local) { $o.Cifrar = $d.Cifrar }
  if ($d.Tipo -eq 'github') { $o.Repositorio = ($cfg.Respaldo.Destinos | Where-Object { $_.Nombre -eq $d.Nombre }).Repositorio }
  $destinos.Add([pscustomobject]$o)
}
Titulo 'Destinos'
while ($true) {
  if ($destinos.Count) {
    $i = 0
    foreach ($d in $destinos) { $i++; Write-Host ('  {0}. {1,-12} {2,-9} {3}  ({4} copias{5})' -f $i, $d.Nombre, $d.Tipo, $d.Ruta, $d.Copias, $(if ($d.Tipo -ne 'carpeta' -or -not ($d.Ruta -match '^[A-Za-z]:\\') -or $d.Cifrar) { ', cifrado' } else { ', sin cifrar' })) }
  }
  else { Write-Host '  (todavia no hay destinos)' }
  $op = (Preguntar 'Agregar: carpeta / gdrive / onedrive / github. Quitar: quitar N. Enter = listo' '').ToLower()
  if (-not $op) { if ($destinos.Count) { break } else { Ojo 'Hace falta al menos un destino'; continue } }
  if ($op -match '^quitar\s+(\d+)$') {
    $n = [int]$Matches[1] - 1
    if ($n -ge 0 -and $n -lt $destinos.Count) { $q = $destinos[$n]; $destinos.RemoveAt($n); Ojo "Quitado $($q.Nombre) (lo que ya subio queda en el destino)" }
    continue
  }
  if ($op -notin 'carpeta', 'gdrive', 'onedrive', 'github') { Ojo 'Opcion desconocida'; continue }
  $nombrePred = $op; $k = 2; while ($destinos | Where-Object Nombre -eq $nombrePred) { $nombrePred = "$op$k"; $k++ }
  do { $nombre = (Preguntar 'Nombre corto del destino (letras, numeros, guiones)' $nombrePred).ToLower() } while ($nombre -notmatch '^[a-z0-9][a-z0-9-]{0,30}$' -or ($destinos | Where-Object Nombre -eq $nombre))
  $o = [ordered]@{ Nombre = $nombre; Tipo = $op; Ruta = ''; Copias = 8 }
  switch ($op) {
    'carpeta' {
      $o.Ruta = Preguntar 'Carpeta (otro disco, o \\equipo\carpeta en la red)' 'F:\Respaldo-MediaStack'
      if ($o.Ruta -match '^[A-Za-z]:\\') {
        if ([IO.Path]::GetPathRoot($o.Ruta) -eq [IO.Path]::GetPathRoot($cfg.Raiz)) { Ojo 'Esta en el mismo disco que el servidor: si ese disco se rompe se pierde todo junto' }
        $o.Cifrar = Preguntar-SiNo 'Cifrarlo? (sigue en esta PC; si no, queda legible para los administradores)' $false
      }
      else { Ojo 'Es una carpeta de red: va cifrado' }
    }
    'github' {
      $o.Ruta = 'cifrado'
      do { $o.Repositorio = Preguntar 'Repositorio PRIVADO de GitHub (usuario/nombre), ya creado y vacio' '' } while ($o.Repositorio -notmatch '^[\w.-]+/[\w.-]+$')
      if ($alcance -ne 'configuracion') { Ojo 'A GitHub va solo la configuracion: la metadata y la biblioteca no entran (limite de 100 MB por archivo)' }
    }
    default { $o.Ruta = Preguntar "Carpeta en $(if ($op -eq 'gdrive') { 'Google Drive' } else { 'OneDrive' })" 'MediaStack-Respaldo' }
  }
  $o.Copias = [int](Preguntar 'Cuantas copias semanales guardar' $(if ($op -eq 'gdrive' -and $alcance -ne 'configuracion') { '6' } else { '8' }))
  $destinos.Add([pscustomobject]$o)
}

# --- 4. Passphrase: una sola para todos los destinos cifrados ---
$hayCrypt = @(Get-Remotos | ForEach-Object { Get-SeccionRemoto $_ } | Where-Object { $_.type -eq 'crypt' -and $_.password })
$passOfuscada = $(if ($hayCrypt) { $hayCrypt[0].password } else { $null })
$necesitaCifrado = @($destinos | Where-Object { $_.Tipo -ne 'carpeta' -or $_.Cifrar -or -not ($_.Ruta -match '^[A-Za-z]:\\') }).Count -gt 0
if ($necesitaCifrado -and -not $passOfuscada) {
  Titulo 'Passphrase del respaldo'
  Write-Host '  Cifra todo lo que sale de esta PC. La elegis vos y no se guarda en ningun lado legible.'
  Write-Host '  GUARDALA en tu gestor de contrasenas: sin ella el respaldo NO se puede abrir.' -ForegroundColor Yellow
  Write-Host '  Recomendado: 5 o mas palabras al azar (minimo 12 caracteres).'
  while ($true) {
    $a = Read-Host '  Passphrase' -AsSecureString
    $b = Read-Host '  Repetila' -AsSecureString
    $pa = Get-Plano $a
    if ($pa.Length -lt 12) { Ojo 'Tiene que tener al menos 12 caracteres'; continue }
    if ($pa -cne (Get-Plano $b)) { Ojo 'No coinciden, de nuevo'; continue }
    break
  }
  # rclone obscure lee la passphrase de la entrada estandar ("-"): no queda en la linea de comandos
  $psi = New-Object Diagnostics.ProcessStartInfo (Get-Rclone)
  $psi.Arguments = 'obscure -'; $psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.CreateNoWindow = $true
  $p = [Diagnostics.Process]::Start($psi); $p.StandardInput.WriteLine($pa); $p.StandardInput.Close()
  $passOfuscada = $p.StandardOutput.ReadToEnd().Trim(); $p.WaitForExit()
  $pa = $null
  if (-not $passOfuscada) { throw 'rclone obscure no devolvio nada' }
  while (-not (Preguntar-SiNo 'La guardaste en tu gestor de contrasenas?' $false)) { Ojo 'Guardala antes de seguir: es la unica forma de abrir el respaldo' }
}
elseif ($necesitaCifrado) { Bien 'Se usa la passphrase que ya estaba configurada' }

# --- Remotos de rclone para cada destino ---
Titulo 'Conectando los destinos'
$remotos = Get-Remotos
function New-Crypt([string]$nombre, [string]$remoto) {
  $null = Invoke-RcloneOk -Argumentos @('config', 'create', $nombre, 'crypt', "remote=$remoto", "password=$passOfuscada",
    'filename_encryption=standard', 'directory_name_encryption=true', '--non-interactive', '--no-obscure') -ClaveConf $claveConf
}
foreach ($d in $destinos) {
  $base = "$($d.Nombre)-base"
  switch ($d.Tipo) {
    { $_ -in 'gdrive', 'onedrive' } {
      # Una autorizacion cortada (Google bloqueo el acceso, se cerro el navegador) deja el remoto creado sin token
      if ($remotos -contains $base -and -not "$((Get-SeccionRemoto $base).token)".Trim()) {
        Ojo "$($d.Nombre): la conexion quedo sin autorizar de un intento anterior; se vuelve a pedir"
        $null = Invoke-RcloneOk -Argumentos @('config', 'delete', $base) -ClaveConf $claveConf
        $remotos = @($remotos | Where-Object { $_ -ne $base })
      }
      if ($remotos -notcontains $base) {
        Write-Host "  $($d.Nombre): se abre el navegador para que autorices $(if ($d.Tipo -eq 'gdrive') { 'Google Drive' } else { 'OneDrive' }) (inicia sesion vos)." -ForegroundColor Yellow
        if ($d.Tipo -eq 'gdrive') { Write-Host '  Permiso pedido: drive.file (rclone solo ve lo que el mismo crea, no el resto de tu Drive).' }
        $tipoRc = $(if ($d.Tipo -eq 'gdrive') { 'drive' } else { 'onedrive' })
        $extra = $(if ($d.Tipo -eq 'gdrive') { @('scope=drive.file') } else { @() })
        if ($d.Tipo -eq 'gdrive') {
          # El cliente OAuth que trae rclone lo comparten todos sus usuarios y Google suele cortarlo
          # (403 rate_limit_exceeded). Con uno propio no pasa: ver docs\RESPALDO.md, "Cliente propio de Google".
          Write-Host '  Recomendado: tu propio Client ID de Google (docs\RESPALDO.md, "Cliente propio de Google").'
          Write-Host '  El de rclone es compartido y Google suele bloquearlo con "rate_limit_exceeded".'
          do { $cid = Preguntar 'Client ID (Enter = el compartido de rclone)' '' } while ($cid -and $cid -notmatch '^[\w-]+\.apps\.googleusercontent\.com$')
          if ($cid) {
            do { $sec = Get-Plano (Read-Host '  Client secret' -AsSecureString) } while (-not $sec.Trim())
            $extra += @("client_id=$cid", "client_secret=$($sec.Trim())")
            $sec = $null
          }
        }
        # La salida (con el token) no se muestra; los avisos de rclone (el enlace, si el navegador no abre) si
        $r = Invoke-Rclone -Argumentos (@('config', 'create', $base, $tipoRc) + $extra) -Interactivo -CapturarSalida -ClaveConf $claveConf
        $ahora = Get-Remotos
        if ($r.Codigo -ne 0 -or $ahora -notcontains $base -or -not "$((Get-SeccionRemoto $base).token)".Trim()) {
          if ($ahora -contains $base) { $null = Invoke-RcloneOk -Argumentos @('config', 'delete', $base) -ClaveConf $claveConf }
          throw "No se pudo autorizar $($d.Nombre)"
        }
      }
      if ($remotos -notcontains $d.Nombre) { New-Crypt $d.Nombre "$($base):$($d.Ruta)/cifrado" }
    }
    'carpeta' {
      $local = $d.Ruta -match '^[A-Za-z]:\\'
      if (-not $local -or $d.Cifrar) { if ($remotos -notcontains $d.Nombre) { New-Crypt $d.Nombre (Join-Path $d.Ruta 'cifrado') } }
    }
    'github' {
      $dir = Get-DirGithub $d; $repo = Join-Path $dir 'repo'; $key = Join-Path $dir 'deploy-key'
      $git = "$env:ProgramFiles\Git\cmd\git.exe"
      if (-not (Test-Path -LiteralPath $git)) { throw 'Falta Git para Windows (winget install Git.Git)' }
      # Un repositorio publico se ve sin credenciales: si responde, NO es privado
      $publico = $false
      try { $null = Invoke-RestMethod "https://api.github.com/repos/$($d.Repositorio)" -TimeoutSec 20; $publico = $true } catch { }
      if ($publico) { throw "El repositorio $($d.Repositorio) es PUBLICO: el respaldo va solo a un repositorio privado" }
      New-Item -ItemType Directory -Force -Path $dir | Out-Null
      if (-not (Test-Path -LiteralPath $key)) {
        & "$env:SystemRoot\System32\OpenSSH\ssh-keygen.exe" -q -t ed25519 -N '""' -C "respaldo-mediastack-$env:COMPUTERNAME" -f $key | Out-Null
        if (-not (Test-Path -LiteralPath $key)) { throw 'ssh-keygen no genero la clave' }
      }
      if (-not (Test-Path -LiteralPath (Join-Path $repo '.git'))) {
        Write-Host ''
        Write-Host "  Agrega esta deploy key en https://github.com/$($d.Repositorio)/settings/keys" -ForegroundColor Yellow
        Write-Host '  (Add deploy key, titulo "Respaldo MediaStack", tildar "Allow write access"):' -ForegroundColor Yellow
        Write-Host ''; Write-Host "  $((Get-Content -LiteralPath "$key.pub" -Raw).Trim())"; Write-Host ''
        Read-Host '  Enter cuando la hayas agregado' | Out-Null
        $env:GIT_SSH_COMMAND = ('ssh -i "{0}" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="{1}"' -f ($key -replace '\\', '/'), ((Join-Path $dir 'known_hosts') -replace '\\', '/'))
        $ErrorActionPreference = 'Continue'
        try {
          $o = & $git -c safe.directory=* clone -q "git@github.com:$($d.Repositorio).git" $repo 2>&1
          if ($LASTEXITCODE) { throw "git clone fallo (revisa la deploy key): $($o -join ' ')" }
          $o = & $git -c safe.directory=* -C $repo ls-remote origin 2>&1
          if ($LASTEXITCODE) { throw "No hay acceso al repositorio: $($o -join ' ')" }
        }
        finally { $ErrorActionPreference = 'Stop'; Remove-Item Env:\GIT_SSH_COMMAND -ErrorAction SilentlyContinue }
      }
      if ($remotos -notcontains $d.Nombre) { New-Crypt $d.Nombre (Join-Path $repo 'cifrado') }
    }
  }
  Bien "$($d.Nombre) conectado"
}

# --- 5. Prueba: sube, lee y borra un archivo en cada destino ---
Titulo 'Prueba de cada destino'
$prueba = Join-Path $script:DirRespaldo 'prueba.txt'
$texto = "prueba $(Get-Date -Format s) $([guid]::NewGuid())"
Set-Content -LiteralPath $prueba -Value $texto -Encoding ASCII
$fallo = $false
foreach ($d in $destinos) {
  $dn = Get-DestinosRespaldo ([pscustomobject]@{ Respaldo = [pscustomobject]@{ Destinos = @($d); Carpeta = '' } }) | Select-Object -First 1
  try {
    if ($dn.Tipo -eq 'carpeta' -and -not $dn.Cifrar) { New-Item -ItemType Directory -Force -Path $dn.Ruta | Out-Null }
    $rem = Join-Remoto (Get-RemotoDatos $dn) '_prueba/prueba.txt'
    $null = Invoke-RcloneOk -Argumentos @('copyto', $prueba, $rem) -ClaveConf $claveConf
    $leido = (Invoke-RcloneOk -Argumentos @('cat', $rem) -ClaveConf $claveConf).Trim()
    $null = Invoke-RcloneOk -Argumentos @('purge', (Join-Remoto (Get-RemotoDatos $dn) '_prueba'), '--drive-use-trash=false') -ClaveConf $claveConf
    if ($leido -ne $texto) { throw 'lo leido no coincide con lo subido' }
    Bien "$($dn.Nombre): sube, lee y borra$(if ($dn.Cifrar) { ' (cifrado)' })"
  }
  catch { $fallo = $true; Ojo "$($dn.Nombre): $($_.Exception.Message)" }
}
Remove-Item -LiteralPath $prueba -Force -ErrorAction SilentlyContinue
if ($fallo -and -not (Preguntar-SiNo 'Hubo fallas. Guardar igual la configuracion?' $false)) { throw 'No se guardo nada en config.local.json' }

# --- Guardar en config.local.json (sin secretos) ---
$j = $(if (Test-Path -LiteralPath $archivoCfg) { Get-Content -LiteralPath $archivoCfg -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{} })
$nuevo = [ordered]@{ Alcance = $alcance; Dia = $dia; Hora = $hora; Destinos = @($destinos.ToArray()); Carpeta = ''; Semanas = 8 }
$j | Add-Member -NotePropertyName Respaldo -NotePropertyValue ([pscustomobject]$nuevo) -Force
$j | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $archivoCfg -Encoding UTF8
Bien "Guardado en $archivoCfg (Respaldo)"

# --- Tarea programada ---
if (-not $SinTarea) {
  Titulo "Tarea '$($script:TareaRespaldo)'"
  $script = Join-Path $Raiz 'Respaldo-Media.ps1'
  $accion = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$script`""
  $disp = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $dias[$dia] -At $hora
  $limite = $(if ($alcance -eq 'todo') { New-TimeSpan -Days 3 } else { New-TimeSpan -Hours 4 })
  $ajustes = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit $limite -RunOnlyIfNetworkAvailable
  $sistema = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
  Register-ScheduledTask -TaskName $script:TareaRespaldo -Action $accion -Trigger $disp -Settings $ajustes -Principal $sistema -Force `
    -Description 'Respalda el estado del servidor de medios y lo sube cifrado a cada destino (Respaldo-Media.ps1). Log en C:\ProgramData\MediaStack\logs' | Out-Null
  # El panel (que corre con tu usuario, sin administrador) puede ver y arrancar esta tarea, sin cambiarla:
  # no recibe parametros y no lee ninguna clave
  $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  $svc = New-Object -ComObject 'Schedule.Service'; $svc.Connect()
  $t = $svc.GetFolder('\').GetTask($script:TareaRespaldo)
  $sd = $t.GetSecurityDescriptor(0xF)
  if ($sd -notmatch [regex]::Escape(";$sid)")) { $t.SetSecurityDescriptor(($sd + "(A;;GRGX;;;$sid)"), 0) }
  Bien "Cada $dia a las $hora como SYSTEM; tu usuario puede arrancarla desde el panel"
  if (Get-ScheduledTask -TaskName 'Media - Mantenimiento' -ErrorAction SilentlyContinue) { Bien 'El mantenimiento de los domingos ya no respalda: lo hace esta tarea' }
  if (Preguntar-SiNo 'Correr un respaldo ahora?' $true) {
    Start-ScheduledTask -TaskName $script:TareaRespaldo
    Write-Host '  Respaldando (puede tardar unos minutos)...'
    Start-Sleep -Seconds 5
    while ((Get-ScheduledTask -TaskName $script:TareaRespaldo).State -eq 'Running') { Start-Sleep -Seconds 5 }
    $e = Get-Content -LiteralPath $script:EstadoRespaldo -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($x in @($e.ultimo.partes) + @($e.ultimo.destinos)) {
      $que = $(if ($x.Que) { $x.Que } else { "-> $($x.Nombre)" })
      Write-Host ('  {0,-22} {1}  {2}' -f $que, $(if ($x.Ok) { 'OK   ' } else { 'FALLA' }), $x.Detalle) -ForegroundColor $(if ($x.Ok) { 'Green' } else { 'Yellow' })
    }
    Write-Host "  Log: $($e.ultimo.log)"
  }
}
Write-Host ''
Write-Host '  Para recuperar sin esta PC: la cuenta de cada destino + la passphrase. Cada destino tiene un LEEME.txt con los pasos.' -ForegroundColor Cyan
