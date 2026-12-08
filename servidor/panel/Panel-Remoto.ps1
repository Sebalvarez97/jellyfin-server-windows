<#
  Acceso al panel desde afuera de casa (por Tailscale o zrok). Lo usa Acceso-Remoto.bat.

    Panel-Remoto.ps1                 menu
    Panel-Remoto.ps1 -Clave          pone o cambia la clave del panel (cierra todas las sesiones de afuera)
    Panel-Remoto.ps1 -Revocar        cierra todas las sesiones de afuera (la clave sigue igual)
    Panel-Remoto.ps1 -Estado         muestra si esta activo, las sesiones y si hay bloqueo
    Panel-Remoto.ps1 -Activar -Nombre pc.tailxxxx.ts.net -Usuario EQUIPO\usuario   (administrador)
    Panel-Remoto.ps1 -Activar -Nombre panel-xxxxx.shares.zrok.io -Usuario EQUIPO\usuario
    Panel-Remoto.ps1 -Desactivar     apaga el acceso de afuera (con administrador, tambien saca la reserva y la regla)

  Activar (con administrador): reserva la URL del nombre publico para que el panel (sin administrador) la pueda
  atender (netsh http add urlacl), bloquea ese puerto desde la red con el firewall (solo entra el tunel, que esta en
  esta PC), guarda el nombre y el puerto publico en config.local.json -> Panel.HostRemoto / PuertoPublico y reinicia
  el panel. PuertoPublico es el puerto HTTPS que ve el navegador: 8443 para *.ts.net, 443 para zrok.
  El tunel se publica aparte, sin administrador, con destino http://127.0.0.1:<PuertoRemoto>:
    Tailscale (recomendado, solo la tailnet):  tailscale serve --bg --https=8443 http://127.0.0.1:8098
    zrok (publico en internet):                 skill publicar-con-zrok
  La clave la elegis y la escribis vos: nunca se guarda en texto, solo un hash PBKDF2-SHA256.
#>
param(
  [switch]$Clave,
  [switch]$Revocar,
  [switch]$Estado,
  [switch]$Activar,
  [switch]$Desactivar,
  [string]$Nombre = '',
  [string]$Usuario = '',
  [int]$PuertoPublico = 0
)
$ErrorActionPreference = 'Stop'
$Panel = $PSScriptRoot
$Raiz = Split-Path -Parent $Panel
$DirEstado = Join-Path $Panel 'estado'
$ArchClave = Join-Path $DirEstado 'remoto-clave.json'
$ArchSesiones = Join-Path $DirEstado 'remoto-sesiones.json'
$ArchConfig = Join-Path $Raiz 'config.local.json'
$ReglaFirewall = 'Media - Panel remoto (bloquear desde la red)'
$Iteraciones = 310000
$LargoMinimo = 12
$Utf8 = New-Object Text.UTF8Encoding($false)

. (Join-Path $Raiz 'Config-Media.ps1')
$cfg = Get-ConfigMedia $ArchConfig
$Puerto = [int]$cfg.Panel.PuertoRemoto; if ($Puerto -lt 1 -or $Puerto -gt 65535) { $Puerto = 8098 }
$HostActual = ([string]$cfg.Panel.HostRemoto).Trim().ToLower()
$PublicoActual = [int]$cfg.Panel.PuertoPublico; if ($PublicoActual -lt 1 -or $PublicoActual -gt 65535) { $PublicoActual = 443 }

function Test-Admin { ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }
function Read-ClaveArchivo { if (Test-Path -LiteralPath $ArchClave) { Get-Content -LiteralPath $ArchClave -Raw -Encoding UTF8 | ConvertFrom-Json } }
function Write-ClaveArchivo($o) {
  New-Item -ItemType Directory -Force -Path $DirEstado | Out-Null
  [IO.File]::WriteAllText($ArchClave, (ConvertTo-Json -InputObject $o), $Utf8)
}
function Get-Plano([Security.SecureString]$s) {
  $p = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
  try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($p) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($p) }
}
function Reiniciar-Panel {
  # Stop-ScheduledTask no cierra el powershell del panel: se cierra el proceso y se vuelve a iniciar la tarea
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match [regex]::Escape((Join-Path $Panel 'Panel-Media.ps1')) } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  if (Get-ScheduledTask -TaskName 'Media - Panel' -ErrorAction SilentlyContinue) { Start-ScheduledTask -TaskName 'Media - Panel'; 'El panel se reinicio.' }
  else { 'Abri el panel de nuevo (Panel-Media.bat) para que tome el cambio.' }
}
function Set-ConfigPanel([string]$hostRemoto, [int]$publico = 443) {
  $j = $(if (Test-Path -LiteralPath $ArchConfig) { Get-Content -LiteralPath $ArchConfig -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{} })
  if (Test-Path -LiteralPath $ArchConfig) { Copy-Item -LiteralPath $ArchConfig -Destination "$ArchConfig.antes-remoto" -Force }
  if (-not ($j.PSObject.Properties.Name -contains 'Panel')) { $j | Add-Member -NotePropertyName Panel -NotePropertyValue ([pscustomobject]@{}) }
  $j.Panel | Add-Member -NotePropertyName HostRemoto -NotePropertyValue $hostRemoto -Force
  $j.Panel | Add-Member -NotePropertyName PuertoRemoto -NotePropertyValue $Puerto -Force
  $j.Panel | Add-Member -NotePropertyName PuertoPublico -NotePropertyValue $publico -Force
  [IO.File]::WriteAllText($ArchConfig, (ConvertTo-Json -InputObject $j -Depth 10), $Utf8)
}

function Invoke-Clave {
  Write-Host ''
  Write-Host "Clave del panel para entrar desde afuera (minimo $LargoMinimo caracteres)."
  Write-Host 'Conviene una frase de varias palabras que no uses en otro lado. No se muestra mientras la escribis.'
  $a = Get-Plano (Read-Host 'Clave' -AsSecureString)
  if ($a.Length -lt $LargoMinimo) { Write-Host "Muy corta: tiene que tener al menos $LargoMinimo caracteres. No se cambio nada." -ForegroundColor Yellow; return }
  if ($a.Length -gt 256) { Write-Host 'Muy larga (maximo 256). No se cambio nada.' -ForegroundColor Yellow; return }
  $b = Get-Plano (Read-Host 'Repetila' -AsSecureString)
  if ($a -cne $b) { Write-Host 'No coinciden. No se cambio nada.' -ForegroundColor Yellow; return }
  $sal = New-Object byte[] 16
  [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($sal)
  Write-Host 'Calculando...'
  $kdf = New-Object Security.Cryptography.Rfc2898DeriveBytes($a, $sal, $Iteraciones, [Security.Cryptography.HashAlgorithmName]::SHA256)
  $hash = $kdf.GetBytes(32); $kdf.Dispose()
  $a = $null; $b = $null
  $ant = Read-ClaveArchivo
  $gen = $(if ($ant) { [int]$ant.generacion + 1 } else { 1 })
  Write-ClaveArchivo ([ordered]@{ version = 1; algoritmo = 'PBKDF2-SHA256'; iter = $Iteraciones; sal = [Convert]::ToBase64String($sal); hash = [Convert]::ToBase64String($hash); generacion = $gen; fecha = (Get-Date).ToString('s') })
  Write-Host 'Clave guardada (solo el hash). Las sesiones de afuera que hubiera quedaron cerradas.' -ForegroundColor Green
}

function Invoke-Revocar {
  $o = Read-ClaveArchivo
  if (-not $o) { Write-Host 'No hay clave puesta: no hay sesiones de afuera.'; return }
  $o.generacion = [int]$o.generacion + 1
  Write-ClaveArchivo $o
  Write-Host 'Listo: se cerraron todas las sesiones de afuera. Para volver a entrar hace falta la clave.' -ForegroundColor Green
}

function Invoke-Estado {
  Write-Host ''
  Write-Host ("Direccion      : {0}" -f $(if (-not $HostActual) { '(no activado)' } elseif ($PublicoActual -eq 443) { "https://$HostActual" } else { "https://$($HostActual):$PublicoActual" }))
  Write-Host ("Puerto interno : 127.0.0.1:{0} (destino del tunel)" -f $Puerto)
  Write-Host ("Clave          : {0}" -f $(if (Test-Path -LiteralPath $ArchClave) { "puesta el $((Read-ClaveArchivo).fecha)" } else { 'sin clave (no se puede entrar desde afuera)' }))
  if ($HostActual) {
    $res = (netsh http show urlacl url="http://$($HostActual):$Puerto/" | Out-String)
    Write-Host ("Reserva de URL : {0}" -f $(if ($res -match 'Reserved URL') { 'hecha' } else { 'FALTA (corre Activar con administrador)' }))
  }
  $fw = Get-NetFirewallRule -DisplayName $ReglaFirewall -ErrorAction SilentlyContinue
  Write-Host ("Firewall       : {0}" -f $(if ($fw) { "regla de bloqueo para el puerto $Puerto activa" } else { 'sin regla de bloqueo' }))
  if (Test-Path -LiteralPath $ArchSesiones) {
    $s = Get-Content -LiteralPath $ArchSesiones -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([datetime]$s.bloqueadoHasta -gt (Get-Date)) { Write-Host "BLOQUEADO hasta $(([datetime]$s.bloqueadoHasta).ToString('dd/MM HH:mm')) por claves incorrectas" -ForegroundColor Yellow }
    $ses = @($s.sesiones | ForEach-Object { $_ } | Where-Object { $_ -and [datetime]$_.vence -gt (Get-Date) })
    Write-Host "Sesiones abiertas: $($ses.Count)"
    foreach ($x in $ses) { Write-Host ("  desde {0}  ultima vez {1}  vence {2}  IP {3}  {4}" -f $x.creada, $x.vista, $x.vence, $x.ip, $x.agente) }
  }
}

function Invoke-Activar {
  if (-not (Test-Admin)) { throw 'Activar necesita administrador (lo hace Acceso-Remoto.bat).' }
  $n = $Nombre.Trim().ToLower() -replace '^https?://', '' -replace '/.*$', '' -replace ':\d+$', ''
  if ($n -and $n -notmatch '\.') { $n = "$n.shares.zrok.io" }
  if ($n -notmatch '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$') { throw "Nombre invalido: '$Nombre'" }
  $pub = $(if ($PuertoPublico -ge 1 -and $PuertoPublico -le 65535) { $PuertoPublico } elseif ($n -like '*.ts.net') { 8443 } else { 443 })
  if (-not $Usuario) { throw 'Falta -Usuario (la cuenta con la que corre el panel).' }
  if ($HostActual -and $HostActual -ne $n) { netsh http delete urlacl url="http://$($HostActual):$Puerto/" | Out-Null }
  netsh http delete urlacl url="http://$($n):$Puerto/" 2>$null | Out-Null
  $r = netsh http add urlacl url="http://$($n):$Puerto/" user="$Usuario" | Out-String
  if ($LASTEXITCODE -ne 0) { throw "netsh no pudo reservar la URL: $r" }
  Write-Host "Reserva hecha: http://$($n):$Puerto/ para $Usuario"
  # Windows escucha ese nombre en todas las placas: el firewall corta la red y el panel igual rechaza lo que no venga de esta PC
  Get-NetFirewallRule -DisplayName $ReglaFirewall -ErrorAction SilentlyContinue | Remove-NetFirewallRule
  New-NetFirewallRule -DisplayName $ReglaFirewall -Direction Inbound -Protocol TCP -LocalPort $Puerto -Action Block -Profile Any | Out-Null
  Write-Host "Firewall: bloqueado el puerto $Puerto desde la red (el tunel entra por 127.0.0.1, no le afecta)."
  Set-ConfigPanel $n $pub
  Write-Host "config.local.json: Panel.HostRemoto = $n, PuertoPublico = $pub (copia anterior en config.local.json.antes-remoto)"
  Reiniciar-Panel
  if (-not (Test-Path -LiteralPath $ArchClave)) { Write-Host 'Falta poner la clave del panel: sin clave nadie puede entrar desde afuera.' -ForegroundColor Yellow }
}

function Invoke-Desactivar {
  if (Test-Path -LiteralPath $ArchClave) { Remove-Item -LiteralPath $ArchClave -Force }
  Write-Host 'Clave borrada: desde afuera ya no entra nadie (el panel contesta "apagado").' -ForegroundColor Green
  if (Test-Admin) {
    if ($HostActual) { netsh http delete urlacl url="http://$($HostActual):$Puerto/" | Out-Null; Write-Host 'Reserva de URL quitada.' }
    Get-NetFirewallRule -DisplayName $ReglaFirewall -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    Set-ConfigPanel ''
    Write-Host 'Nombre publico quitado de config.local.json.'
    Reiniciar-Panel
  }
  Write-Host 'El tunel sigue publicado: Tailscale -> tailscale serve --https=8443 off; zrok -> baja de la skill publicar-con-zrok.'
}

if ($Clave) { Invoke-Clave; return }
if ($Revocar) { Invoke-Revocar; return }
if ($Estado) { Invoke-Estado; return }
if ($Activar) { Invoke-Activar; return }
if ($Desactivar) { Invoke-Desactivar; return }

# Menu (Acceso-Remoto.bat)
while ($true) {
  Invoke-Estado
  Write-Host ''
  Write-Host '  1. Poner o cambiar la clave del panel'
  Write-Host '  2. Cerrar todas las sesiones de afuera'
  Write-Host '  3. Activar con un nombre de Tailscale o zrok (pide administrador)'
  Write-Host '  4. Apagar el acceso de afuera'
  Write-Host '  0. Salir'
  switch (Read-Host 'Opcion') {
    '1' { Invoke-Clave }
    '2' { Invoke-Revocar }
    '3' {
      $n = Read-Host 'Nombre (Tailscale: pc.tailxxxx.ts.net; zrok: panel-x7k2q)'
      if ($n) {
        $args2 = '-NoProfile -ExecutionPolicy Bypass -NoExit -File "{0}" -Activar -Nombre "{1}" -Usuario "{2}"' -f $PSCommandPath, ($n -replace '[^A-Za-z0-9.:/-]', ''), "$env:USERDOMAIN\$env:USERNAME"
        Start-Process powershell.exe -Verb RunAs -ArgumentList $args2
        Write-Host 'Se abrio una ventana de administrador para terminar de activarlo.'
      }
    }
    '4' {
      if ((Read-Host 'Escribi SI para apagar el acceso de afuera') -ceq 'SI') {
        $args2 = '-NoProfile -ExecutionPolicy Bypass -NoExit -File "{0}" -Desactivar' -f $PSCommandPath
        try { Start-Process powershell.exe -Verb RunAs -ArgumentList $args2; Write-Host 'Se abrio una ventana de administrador para terminar.' }
        catch { Invoke-Desactivar }
      }
    }
    '0' { return }
  }
}
