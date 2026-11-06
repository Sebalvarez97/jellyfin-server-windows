<#
  Panel-Icono.ps1 - El icono del panel (cuadrado redondeado con un "play"), dibujado con System.Drawing.
  Lo usan Panel-Media.ps1 (icono de la bandeja, con el color del estado) e Instalar-Panel.ps1
  (archivo .ico para el acceso directo). No necesita archivos de imagen.
#>
Add-Type -AssemblyName System.Drawing

function New-BitmapPanel([string]$Color = '#3b5bdb', [int]$Tam = 32) {
  $bmp = New-Object Drawing.Bitmap $Tam, $Tam
  $g = [Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $g.Clear([Drawing.Color]::Transparent)
  $r = [single]($Tam * 0.25); $d = $r * 2; $m = [single]($Tam - 1)
  $path = New-Object Drawing.Drawing2D.GraphicsPath
  $path.AddArc(0, 0, $d, $d, 180, 90); $path.AddArc($m - $d, 0, $d, $d, 270, 90)
  $path.AddArc($m - $d, $m - $d, $d, $d, 0, 90); $path.AddArc(0, $m - $d, $d, $d, 90, 90)
  $path.CloseFigure()
  $pincel = New-Object Drawing.SolidBrush ([Drawing.ColorTranslator]::FromHtml($Color))
  $g.FillPath($pincel, $path)
  $f = $Tam / 32.0
  $tri = [Drawing.PointF[]]@(
    (New-Object Drawing.PointF ([single](12 * $f)), ([single](9 * $f))),
    (New-Object Drawing.PointF ([single](24 * $f)), ([single](16 * $f))),
    (New-Object Drawing.PointF ([single](12 * $f)), ([single](23 * $f))))
  $g.FillPolygon([Drawing.Brushes]::White, $tri)
  $pincel.Dispose(); $path.Dispose(); $g.Dispose()
  $bmp
}

# Icono para la bandeja (16/32 px segun la pantalla: Windows lo escala)
function New-IconoPanel([string]$Color = '#3b5bdb') {
  $bmp = New-BitmapPanel $Color 32
  $ic = [Drawing.Icon]::FromHandle($bmp.GetHicon())
  $bmp.Dispose()
  $ic
}

# Archivo .ico con imagenes PNG de 16, 32, 48 y 256 px
function Save-IcoPanel([string]$Ruta, [string]$Color = '#3b5bdb') {
  $tams = 16, 32, 48, 256
  $pngs = foreach ($t in $tams) {
    $b = New-BitmapPanel $Color $t
    $ms = New-Object IO.MemoryStream
    $b.Save($ms, [Drawing.Imaging.ImageFormat]::Png); $b.Dispose()
    , $ms.ToArray()
  }
  $out = New-Object IO.MemoryStream
  $w = New-Object IO.BinaryWriter $out
  $w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$tams.Count)
  $offset = 6 + 16 * $tams.Count
  for ($i = 0; $i -lt $tams.Count; $i++) {
    $t = $tams[$i]; $len = $pngs[$i].Length
    $w.Write([byte]($t % 256)); $w.Write([byte]($t % 256)); $w.Write([byte]0); $w.Write([byte]0)
    $w.Write([uint16]1); $w.Write([uint16]32); $w.Write([uint32]$len); $w.Write([uint32]$offset)
    $offset += $len
  }
  foreach ($p in $pngs) { $w.Write([byte[]]$p) }
  $w.Flush()
  [IO.File]::WriteAllBytes($Ruta, $out.ToArray())
  $w.Dispose()
}
