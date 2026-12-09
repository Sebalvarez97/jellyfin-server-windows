<#
  Tunel-zrok.ps1 - Publica un servicio local por zrok y lo deja corriendo solo, desde que arranca
  Windows (aunque nadie inicie sesion), con la cuenta restringida "Servicio local" (LocalService).
  Hay que ejecutarlo como administrador: Tunel-zrok.bat (Jellyfin) y Tunel-zrok-Seerr.bat lo piden solos.

  Que hace:
   1. Frena la tarea y el zrok2 de ESTE servicio (los tuneles de otros servicios no se tocan).
   2. Copia zrok2.exe y tu entorno de zrok (%USERPROFILE%\.zrok2) a C:\ProgramData\zrok.
      Esa carpeta solo la pueden leer SYSTEM, Administradores, LocalService y tu usuario (solo lectura).
   3. Crea C:\ProgramData\zrok\tunel-<nombre>.ps1: comparte el servicio en https://<nombre>.shares.zrok.io,
      borra shares que hayan quedado colgados y si el tunel se cae lo relanza (esperando cada vez mas).
      Log: C:\ProgramData\zrok\home\zrok-<nombre>.log
   4. Crea la tarea programada "zrok <Servicio>" (al iniciar Windows, como LocalService).
   5. La arranca y verifica que el servicio responda desde internet.
  Se puede volver a ejecutar sin problema (por ejemplo despues de actualizar zrok2).
  El nombre reservado, zrok2.exe y el entorno salen de config.local.json (seccion Zrok).

  Servicios conocidos: Jellyfin, Seerr y Panel (el puerto remoto del panel, ver docs\ARQUITECTURA.md).
  Cualquier otra app: -Servicio MiApp -Nombre <nombre reservado> -Destino http://127.0.0.1:<puerto>
  (opcional -RutaPrueba / -Esperado para verificar).

  Primera barrera de zrok (opcional, antes de llegar a la app):
   -ConGoogle  zrok pide entrar con Google y solo deja pasar el email que escribis (recomendado para el panel:
               tiene la verificacion en dos pasos de Google y no se puede adivinar).
   -ConClave   zrok pide usuario y contrasena (los escribis vos aca; quedan en el script del tunel).
  Jellyfin y Seerr van sin barrera: las apps de la tele y del celular no saben pasar por el login de zrok.

  -Interruptor  el tunel solo se publica mientras el interruptor este prendido (por ejemplo, Jellyfin para una
               tele fuera de casa; en casa y en el celular se entra por Tailscale). Arranca APAGADO. Lo prende y
               lo apaga el panel sin administrador: escribe C:\ProgramData\MediaStack\control\zrok-<servicio>.json
               ({ encendido, hasta }) y el tunel se apaga solo al llegar a 'hasta'.
#>
param(
  [ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Servicio = 'Jellyfin',
  [string]$Nombre,
  [string]$Destino,
  [string]$RutaPrueba,
  [string]$Esperado,
  [switch]$ConGoogle,
  [switch]$ConClave,
  [switch]$Interruptor,
  [string]$Base = 'C:\ProgramData\zrok',
  [string]$Exe,
  [string]$Entorno
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Config-Media.ps1'); $cfg = Get-ConfigMedia
$porServicio = @{
  Jellyfin = @{ Nombre = $cfg.Zrok.NombreJellyfin; Puerto = $cfg.Puertos.Jellyfin; Prueba = '/System/Info/Public'; Esperado = '"ServerName"' }
  Seerr    = @{ Nombre = $cfg.Zrok.NombreSeerr;    Puerto = $cfg.Puertos.Seerr;    Prueba = '/api/v1/status';      Esperado = 'version' }
  Panel    = @{ Nombre = $cfg.Zrok.NombrePanel;    Puerto = $cfg.Panel.PuertoRemoto; Prueba = '/';                  Esperado = '' }
}
# Otras apps: sin valores por defecto, nombre y destino son obligatorios; se verifica que "/" responda
$d = $(if ($porServicio.ContainsKey($Servicio)) { $porServicio[$Servicio] } else { @{ Prueba = '/'; Esperado = '' } })
if (-not $Nombre) { $Nombre = $d.Nombre }
if (-not $Destino -and $d.Puerto) { $Destino = "http://127.0.0.1:$($d.Puerto)" }
if (-not $Destino) { throw "Falta -Destino para $Servicio (por ejemplo -Destino http://127.0.0.1:3000)" }
if (-not $RutaPrueba) { $RutaPrueba = $d.Prueba }
if (-not $Esperado) { $Esperado = $d.Esperado }
if (-not $Exe) { $Exe = $cfg.Zrok.Exe }
if (-not $Entorno) { $Entorno = $cfg.Zrok.Entorno }
if (-not $Nombre) { throw "Falta el nombre reservado de zrok para $Servicio (-Nombre, o Zrok.Nombre$Servicio en config.local.json)" }
if ($ConGoogle -and $ConClave) { throw 'Elegi -ConGoogle o -ConClave, no los dos.' }
if ($Interruptor -and ($ConGoogle -or $ConClave)) { throw '-Interruptor no se combina con -ConGoogle ni -ConClave.' }
$dirControl = 'C:\ProgramData\MediaStack\control'
$control = Join-Path $dirControl "zrok-$($Servicio.ToLower()).json"
$tarea = "zrok $Servicio"
$home2 = Join-Path $Base 'home'
$script = Join-Path $Base "tunel-$Nombre.ps1"
$url = "https://$Nombre.shares.zrok.io"

function Paso([string]$t) { Write-Host ''; Write-Host "== $t" -ForegroundColor Cyan }

# "SI", "si", "SI" con tilde... (sin tildes para comparar)
function Test-Si([string]$r) { ($r.Trim().Normalize('FormD') -replace '\p{Mn}', '').ToUpper() -eq 'SI' }

function Get-Plano([Security.SecureString]$s) {
  $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
  try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

# Una redireccion al login de Google, o un 401 del usuario y clave de zrok, demuestran que el tunel esta arriba
function Test-Barrera($resp) {
  if (-not $resp) { return $false }
  $codigo = [int]$resp.StatusCode
  if ($ConGoogle) { return $codigo -in 301, 302, 303, 307, 308 -and [string]$resp.Headers['Location'] -match 'oauth|google|auth' }
  if ($ConClave) { return $codigo -eq 401 }
  $false
}

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw 'Hay que ejecutarlo como administrador (usa el .bat).'
}
if (-not (Test-Path -LiteralPath $Exe)) { throw "No encontre zrok2 en $Exe" }
if (-not (Test-Path -LiteralPath (Join-Path $Entorno 'environment.json'))) { throw "No encontre el entorno de zrok en $Entorno (falta 'zrok2 enable')" }

Write-Host "Esto va a publicar $Servicio ($Destino) en $url mediante zrok,"
Write-Host "como tarea programada '$tarea' que arranca con Windows usando la cuenta LocalService."
if ($ConGoogle) { Write-Host 'zrok va a pedir entrar con Google y solo va a dejar pasar el email que escribas.' }
if ($ConClave) { Write-Host 'zrok va a pedir usuario y contrasena antes de mostrar la app.' }
if (-not (Test-Si (Read-Host 'Escribi SI para continuar'))) { Write-Host 'Cancelado. No se cambio nada.'; return }

$authArg = ''
if ($ConGoogle) {
  Paso 'Cuenta de Google que puede entrar'
  $e1 = (Read-Host 'Email de Google (el de tu celular)').Trim().ToLower()
  $e2 = (Read-Host 'Repetilo').Trim().ToLower()
  if ($e1 -ne $e2) { throw 'Los emails no coinciden. No se cambio nada.' }
  # Exacto: sin comodines, asi el patron solo coincide con ese email
  if ($e1 -notmatch '^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$') { throw "Email invalido: '$e1'. No se cambio nada." }
  $authArg = " --oauth-provider google --oauth-email-domain '" + $e1 + "'"
}
if ($ConClave) {
  Paso 'Usuario y contrasena para entrar a la app'
  $u = Read-Host 'Usuario'
  $p1 = Read-Host 'Contrasena (no se muestra)' -AsSecureString
  $p2 = Read-Host 'Repetila' -AsSecureString
  if ((Get-Plano $p1) -cne (Get-Plano $p2)) { throw 'Las contrasenas no coinciden. No se cambio nada.' }
  if ($u -notmatch '^[^:\s'']+$' -or (Get-Plano $p1) -match "[:\s']") { throw "Usuario y contrasena no pueden tener espacios, ':' ni comillas simples." }
  $authArg = " --basic-auth '" + $u + ':' + (Get-Plano $p1) + "'"
}

# --- 1. Frenar solo el tunel de este servicio ---
Paso "1. Frenar el tunel anterior de $Servicio"
if (Get-ScheduledTask -TaskName $tarea -ErrorAction SilentlyContinue) { Stop-ScheduledTask -TaskName $tarea }
# Solo el tunel de este servicio: su script (tunel-<nombre>.ps1) y su zrok2 (public:<nombre>).
# Ojo: esta misma ventana tambien tiene el nombre en su linea de comandos (-Nombre ...), no hay que cerrarla
$patron = [regex]::Escape("tunel-$Nombre.ps1") + '|' + [regex]::Escape("public:$Nombre")
$procs = @(Get-CimInstance Win32_Process -Filter "Name='zrok2.exe' OR Name='powershell.exe'" |
  Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match $patron })
foreach ($p in $procs) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
Write-Host $(if ($procs.Count) { "  Cerrado ($($procs.Count) proceso/s). El share que quede colgado lo borra el tunel nuevo." } else { '  No habia ninguno.' })

# --- 2. Copiar binario y entorno ---
Paso "2. Copiar zrok2 y el entorno a $Base"
New-Item -ItemType Directory -Force -Path $home2 | Out-Null
$exeDestino = Join-Path $Base 'zrok2.exe'
# Si otro tunel lo esta usando no se puede reemplazar: solo se copia si cambio
if (-not (Test-Path -LiteralPath $exeDestino) -or (Get-FileHash -LiteralPath $exeDestino).Hash -ne (Get-FileHash -LiteralPath $Exe).Hash) {
  Copy-Item -LiteralPath $Exe -Destination $exeDestino -Force
}
Copy-Item -LiteralPath $Entorno -Destination $home2 -Recurse -Force
# Sin herencia: solo SYSTEM y Administradores (total), LocalService (modificar) y tu usuario (leer logs)
$localService = (New-Object Security.Principal.SecurityIdentifier 'S-1-5-19').Translate([Security.Principal.NTAccount]).Value
icacls $Base /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-19:(OI)(CI)M' "${env:USERNAME}:(OI)(CI)RX" | Out-Null
if ($LASTEXITCODE) { throw "icacls fallo sobre $Base" }
icacls "$Base\*" /reset /T /C /Q | Out-Null   # que todo lo copiado herede esos permisos (la carpeta base no se toca)
Write-Host "  Copiados. Permisos: SYSTEM, Administradores, $localService y $env:USERNAME (lectura)."

# --- 3. Script del tunel ---
Paso '3. Script del tunel'
$tunel = @"
# Generado por Tunel-zrok.ps1 - comparte $Servicio por zrok y lo relanza si se cae
`$env:USERPROFILE = '$home2'
`$zrok = '$exeDestino'
`$log = '$home2\zrok-$Nombre.log'
function Log([string]`$m) { "`$(Get-Date -Format s) `$m" | Out-File `$log -Append -Encoding utf8 }
`$espera = 30
while (`$true) {
  if ((Test-Path `$log) -and (Get-Item `$log).Length -gt 10MB) { Move-Item `$log "`$log.1" -Force }
  # Un corte brusco (apagon, reinicio, proceso cerrado a la fuerza) deja el share anterior registrado
  # en zrok ocupando el nombre: se borra antes de crear el nuevo
  `$json = (& `$zrok list shares --json --target '$Destino' 2>&1) -join "``n"
  foreach (`$m in [regex]::Matches(`$json, '"(?:shareToken|token)"\s*:\s*"([^"]+)"')) {
    Log "borrando share anterior `$(`$m.Groups[1].Value)"
    & `$zrok delete share `$m.Groups[1].Value 2>&1 | ForEach-Object { "`$_" } | Out-File `$log -Append -Encoding utf8
  }
  Log "iniciando tunel $url -> $Destino"
  `$inicio = Get-Date
  & `$zrok share public '$Destino' -n 'public:$Nombre' --headless$authArg 2>&1 | ForEach-Object { "`$_" } | Out-File `$log -Append -Encoding utf8
  `$codigo = `$LASTEXITCODE
  # Si anduvo un buen rato se reintenta enseguida; si falla al toque, cada vez se espera mas (zrok pide backoff)
  if (((Get-Date) - `$inicio).TotalMinutes -ge 10) { `$espera = 30 } else { `$espera = [Math]::Min(`$espera * 2, 900) }
  Log "el tunel termino (codigo `$codigo), reintento en `$espera s"
  Start-Sleep -Seconds `$espera
}
"@
if ($Interruptor) {
  # Mismo tunel, pero solo mientras el archivo de control diga encendido y no haya pasado 'hasta'.
  # zrok2 corre como proceso aparte para poder cortarlo y borrar el share apenas se apaga.
  $tunel = @'
# Generado por Tunel-zrok.ps1 -Interruptor - comparte __SERVICIO__ por zrok solo mientras el interruptor este prendido
$env:USERPROFILE = '__HOME__'
$zrok = '__EXE__'
$log = '__HOME__\zrok-__NOMBRE__.log'
$control = '__CONTROL__'
$destino = '__DESTINO__'
function Log([string]$m) { "$(Get-Date -Format s) $m" | Out-File $log -Append -Encoding utf8 }
function Test-Prendido {
  try { $c = Get-Content -LiteralPath $control -Raw -ErrorAction Stop | ConvertFrom-Json; return ([bool]$c.encendido -and [datetime]$c.hasta -gt (Get-Date)) }
  catch { return $false }
}
function Remove-Shares {
  $json = (& $zrok list shares --json --target $destino 2>&1) -join "`n"
  foreach ($m in [regex]::Matches($json, '"(?:shareToken|token)"\s*:\s*"([^"]+)"')) {
    Log "borrando share $($m.Groups[1].Value)"
    & $zrok delete share $m.Groups[1].Value 2>&1 | ForEach-Object { "$_" } | Out-File $log -Append -Encoding utf8
  }
}
function Add-Salida {
  foreach ($f in "$log.out", "$log.err") {
    if (Test-Path $f) { Get-Content $f | Out-File $log -Append -Encoding utf8; Remove-Item $f -Force -ErrorAction SilentlyContinue }
  }
}
$espera = 30
$apagado = $null
while ($true) {
  if ((Test-Path $log) -and (Get-Item $log).Length -gt 10MB) { Move-Item $log "$log.1" -Force }
  if (-not (Test-Prendido)) {
    if ($apagado -ne $true) { Log 'apagado por el interruptor'; Remove-Shares; $apagado = $true }
    Start-Sleep -Seconds 10
    continue
  }
  $apagado = $false
  Remove-Shares
  Log "iniciando tunel __URL__ -> $destino"
  $inicio = Get-Date
  $p = Start-Process -FilePath $zrok -ArgumentList @('share', 'public', $destino, '-n', 'public:__NOMBRE__', '--headless') -NoNewWindow -PassThru -RedirectStandardOutput "$log.out" -RedirectStandardError "$log.err"
  $null = $p.Handle   # sin esto, ExitCode queda vacio
  $cortado = $false
  while (-not $p.HasExited) {
    Start-Sleep -Seconds 10
    if (-not (Test-Prendido)) {
      Log 'apagando por el interruptor'
      try { $p.Kill(); $null = $p.WaitForExit(10000) } catch {}
      $cortado = $true
      break
    }
  }
  Add-Salida
  if ($cortado) { Remove-Shares; $apagado = $true; $espera = 30; continue }
  # Si anduvo un buen rato se reintenta enseguida; si falla al toque, cada vez se espera mas (zrok pide backoff)
  if (((Get-Date) - $inicio).TotalMinutes -ge 10) { $espera = 30 } else { $espera = [Math]::Min($espera * 2, 900) }
  Log "el tunel termino (codigo $($p.ExitCode)), reintento en $espera s"
  for ($i = 0; $i -lt $espera; $i += 10) { if (-not (Test-Prendido)) { break }; Start-Sleep -Seconds 10 }
}
'@
  $tunel = $tunel.Replace('__SERVICIO__', $Servicio).Replace('__HOME__', $home2).Replace('__EXE__', $exeDestino).Replace('__NOMBRE__', $Nombre).Replace('__CONTROL__', $control).Replace('__DESTINO__', $Destino).Replace('__URL__', $url)
  # Carpeta de control: tu usuario la escribe (el panel, sin administrador), LocalService solo la lee
  New-Item -ItemType Directory -Force -Path $dirControl | Out-Null
  icacls $dirControl /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' "${env:USERNAME}:(OI)(CI)M" '*S-1-5-19:(OI)(CI)RX' | Out-Null
  if ($LASTEXITCODE) { throw "icacls fallo sobre $dirControl" }
  if (-not (Test-Path -LiteralPath $control)) {
    $ahora = (Get-Date).ToString('s')
    [IO.File]::WriteAllText($control, (ConvertTo-Json -InputObject ([ordered]@{ encendido = $false; hasta = $ahora; cambio = $ahora })), (New-Object Text.UTF8Encoding($false)))
  }
  icacls "$dirControl\*" /reset /C /Q | Out-Null
  Write-Host "  Interruptor: $control (arranca apagado; lo prende el panel)"
}
Set-Content -LiteralPath $script -Value $tunel -Encoding ASCII
Write-Host "  $script"

# --- 4. Tarea programada ---
Paso "4. Tarea programada '$tarea'"
$accion = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`""
$disparador = New-ScheduledTaskTrigger -AtStartup
$cuenta = New-ScheduledTaskPrincipal -UserId $localService -LogonType ServiceAccount -RunLevel Limited
$ajustes = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
  -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $tarea -Action $accion -Trigger $disparador -Principal $cuenta -Settings $ajustes `
  -Description "Publica $Servicio en $url con zrok (cuenta $localService)" -Force | Out-Null
Write-Host '  Arranca al iniciar Windows, aunque nadie inicie sesion.'

# --- 5. Arrancar y verificar ---
Paso '5. Arrancar y verificar'
Start-ScheduledTask -TaskName $tarea
if ($Interruptor -and -not (Get-Content -LiteralPath $control -Raw | ConvertFrom-Json).encendido) {
  Write-Host ''
  Write-Host "Listo. El tunel de $Servicio quedo instalado y APAGADO: se prende desde el panel cuando haga falta ($url)." -ForegroundColor Green
  return
}
$ok = $false
for ($i = 0; $i -lt 20 -and -not $ok; $i++) {
  Start-Sleep -Seconds 3
  try {
    if ($ConGoogle) {
      $r = Invoke-WebRequest "$url$RutaPrueba" -UseBasicParsing -TimeoutSec 10 -UserAgent 'curl/8' -MaximumRedirection 0 -ErrorAction SilentlyContinue
      $ok = Test-Barrera $r
    }
    else {
      $r = Invoke-WebRequest "$url$RutaPrueba" -UseBasicParsing -TimeoutSec 10 -UserAgent 'curl/8'
      $ok = $r.Content -match $Esperado
    }
  }
  catch { $ok = Test-Barrera $_.Exception.Response }
}
Write-Host ''
if ($ok) { Write-Host "Listo. $Servicio responde en $url" -ForegroundColor Green }
else { Write-Host "$Servicio todavia no responde en $url (si zrok esta ocupado, el tunel reintenta solo). Log: $home2\zrok-$Nombre.log" -ForegroundColor Yellow }
