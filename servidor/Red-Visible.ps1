<#
  Red-Visible.ps1 - Mantiene a esta PC "visible" para los demas aparatos de la red de la casa.

  Problema (29/11/2026): el celular no encontraba la PC (http://<ip>:8096 daba "unreachable") aunque los dos
  estaban en la misma red. Para hablarle, el celular pregunta por difusion (ARP) "quien tiene esta IP?" y el
  access point / router no le hacia llegar esa pregunta a la PC. Cuando la PC le hizo ping al celular, el
  celular recibio la pregunta ARP de la PC, aprendio su direccion y anduvo al instante.

  Este script hace eso solo: cada -Segundos le hace ping a toda la red (/24) de cada placa con puerta de
  enlace. Al hacerlo, Windows le pregunta por ARP a cada aparato y cada uno anota la direccion de la PC.
  No cambia nada en la PC ni en el router: solo manda pings (unos 250 paquetes chicos cada 2 minutos).

  Lo corre la tarea "Media - Red visible" como LocalService (Instalar-RedVisible.bat).
    -UnaVez   un barrido y sale (el arreglo a mano si un aparato no encuentra la PC)
#>
param(
  [int]$Segundos = 120,
  [int]$EsperaMs = 400,
  [switch]$UnaVez
)
$ErrorActionPreference = 'Stop'
$logDir = 'C:\ProgramData\MediaStack\logs'

function Write-Log([string]$t) {
  $linea = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $t
  # A mano solo muestra: si creara el log del mes con tu usuario, despues LocalService no podria escribirlo
  if ($UnaVez) { Write-Host $linea; return }
  try {
    if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
    Add-Content -LiteralPath (Join-Path $logDir ('red-visible-{0:yyyy-MM}.log' -f (Get-Date))) -Value $linea -Encoding UTF8
  } catch { }
}

function ConvertTo-Numero([Net.IPAddress]$ip) {
  $b = $ip.GetAddressBytes(); [Array]::Reverse($b); [BitConverter]::ToUInt32($b, 0)
}
function ConvertTo-Ip([uint32]$n) {
  $b = [BitConverter]::GetBytes($n); [Array]::Reverse($b); (New-Object Net.IPAddress(, $b)).ToString()
}

# Redes a barrer: placas activas con puerta de enlace IPv4 (deja afuera Docker, WSL, Hyper-V y VPN sin gateway).
# Si la mascara es mas grande que /24, barre solo el /24 de la PC: alcanza para la casa y no manda miles de pings.
function Get-Redes {
  $redes = @()
  foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
    if ($nic.OperationalStatus -ne 'Up') { continue }
    if ($nic.NetworkInterfaceType -in 'Loopback', 'Tunnel') { continue }
    $props = $nic.GetIPProperties()
    $gw = @($props.GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and $_.Address.ToString() -ne '0.0.0.0' })
    if (-not $gw.Count) { continue }
    foreach ($u in $props.UnicastAddresses) {
      if ($u.Address.AddressFamily -ne 'InterNetwork' -or -not $u.IPv4Mask) { continue }
      $ip = ConvertTo-Numero $u.Address
      $mascara = ConvertTo-Numero $u.IPv4Mask
      if ($mascara -lt [uint32]4294967040) { $mascara = [uint32]4294967040 }   # 255.255.255.0
      $red = $ip -band $mascara
      $difusion = $red -bor (-bnot $mascara -band [uint32]4294967295)
      $prefijo = ([Convert]::ToString([int64]$mascara, 2) -replace '0', '').Length
      $redes += [pscustomobject]@{ Placa = $nic.Name; Ip = $u.Address.ToString(); Desde = $red + 1; Hasta = $difusion - 1; Propia = $ip
        Texto = '{0}/{1}' -f (ConvertTo-Ip $red), $prefijo }
    }
  }
  $redes
}

function Invoke-Barrido($red) {
  $pings = New-Object System.Collections.Generic.List[object]
  $tareas = New-Object System.Collections.Generic.List[System.Threading.Tasks.Task]
  try {
    for ($n = [uint32]$red.Desde; $n -le $red.Hasta; $n++) {
      if ($n -eq $red.Propia) { continue }
      $p = New-Object Net.NetworkInformation.Ping
      $pings.Add($p)
      $tareas.Add($p.SendPingAsync((ConvertTo-Ip $n), $EsperaMs))
    }
    try { [void][Threading.Tasks.Task]::WaitAll($tareas.ToArray(), $EsperaMs + 3000) } catch { }
    $responden = 0
    foreach ($t in $tareas) {
      if ($t.Status -eq 'RanToCompletion' -and $t.Result.Status -eq 'Success') { $responden++ }
    }
    $responden
  }
  finally { foreach ($p in $pings) { $p.Dispose() } }
}

$cuenta = [Security.Principal.WindowsIdentity]::GetCurrent().Name
Write-Log "inicio (cuenta $cuenta, cada $Segundos s)"
$ultimas = ''
$ultimoResumen = [datetime]::MinValue
do {
  try {
    $redes = @(Get-Redes)
    $texto = ($redes | ForEach-Object { '{0} {1} en {2}' -f $_.Texto, $_.Ip, $_.Placa }) -join '; '
    if ($texto -ne $ultimas) {
      Write-Log $(if ($redes.Count) { "redes: $texto" } else { 'sin red con puerta de enlace: espero' })
      $ultimas = $texto
    }
    $resumen = @()
    foreach ($r in $redes) { $resumen += '{0}: responden {1}' -f $r.Texto, (Invoke-Barrido $r) }
    # Una linea por hora alcanza para saber que sigue andando (o en cada barrido si es a mano)
    if ($UnaVez -or ((Get-Date) - $ultimoResumen).TotalMinutes -ge 60) {
      if ($resumen.Count) { Write-Log ($resumen -join '; ') }
      $ultimoResumen = Get-Date
    }
  }
  catch { Write-Log "error: $($_.Exception.Message)" }
  if (-not $UnaVez) { Start-Sleep -Seconds $Segundos }
} while (-not $UnaVez)
