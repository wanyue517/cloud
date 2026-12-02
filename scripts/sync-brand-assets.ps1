param([string]$Source = '')
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$root = Split-Path $PSScriptRoot -Parent
$masterPath = Join-Path $root 'frontend/packages/ui/src/assets/wanyue-icon-master.png'
if ($Source) {
    New-Item -ItemType Directory -Path (Split-Path $masterPath) -Force | Out-Null
    Copy-Item -LiteralPath $Source -Destination $masterPath -Force
}
$master = [System.Drawing.Bitmap]::FromFile($masterPath)
$minX=$master.Width; $minY=$master.Height; $maxX=0; $maxY=0
for($y=0;$y -lt $master.Height;$y+=2){for($x=0;$x -lt $master.Width;$x+=2){
    $c=$master.GetPixel($x,$y)
    if($c.B-$c.R -gt 35 -and $c.R -lt 180){$minX=[Math]::Min($minX,$x);$maxX=[Math]::Max($maxX,$x);$minY=[Math]::Min($minY,$y);$maxY=[Math]::Max($maxY,$y)}
}}
$rect=New-Object System.Drawing.Rectangle ([Math]::Max(0,$minX-3)),([Math]::Max(0,$minY-3)),($maxX-$minX+7),($maxY-$minY+7)
$mark=$master.Clone($rect,[System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
function Export-Icon([string]$path,[int]$width,[int]$height,[double]$fraction=.68){
    New-Item -ItemType Directory -Path (Split-Path $path) -Force|Out-Null
    $bmp=New-Object System.Drawing.Bitmap $width,$height
    $g=[System.Drawing.Graphics]::FromImage($bmp);$g.Clear([System.Drawing.Color]::White)
    $g.InterpolationMode=[System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.PixelOffsetMode=[System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $edge=[Math]::Min($width,$height)*$fraction
    $scale=[Math]::Min($edge/$mark.Width,$edge/$mark.Height)
    $w=$mark.Width*$scale;$h=$mark.Height*$scale
    $g.DrawImage($mark,[float](($width-$w)/2),[float](($height-$h)/2),[float]$w,[float]$h)
    $g.Dispose();$bmp.Save($path,[System.Drawing.Imaging.ImageFormat]::Png);$bmp.Dispose()
}
Export-Icon (Join-Path $root 'frontend/packages/ui/src/assets/wanyue-logo.png') 256 256 .92
foreach($app in @('web','admin','mobile')){
    $public=Join-Path $root "frontend/apps/$app/public"
    foreach($size in @(16,32,48,180,192,512)){
        $fraction=if($size -le 48){.92}else{.68}
        Export-Icon (Join-Path $public "brand/icon-$size.png") $size $size $fraction
    }
    $bytes=[System.IO.File]::ReadAllBytes((Join-Path $public 'brand/icon-32.png'))
    $svg='<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32"><image width="32" height="32" href="data:image/png;base64,'+[Convert]::ToBase64String($bytes)+'"/></svg>'
    [System.IO.File]::WriteAllText((Join-Path $public 'favicon.svg'),$svg)
    $stream=[System.IO.File]::Create((Join-Path $public 'favicon.ico'));$writer=New-Object System.IO.BinaryWriter $stream
    $writer.Write([uint16]0);$writer.Write([uint16]1);$writer.Write([uint16]1)
    $writer.Write([byte]32);$writer.Write([byte]32);$writer.Write([byte]0);$writer.Write([byte]0)
    $writer.Write([uint16]1);$writer.Write([uint16]32);$writer.Write([uint32]$bytes.Length);$writer.Write([uint32]22);$writer.Write([byte[]]$bytes);$writer.Dispose();$stream.Dispose()
}
$res=Join-Path $root 'frontend/apps/mobile/android/app/src/main/res'
$densities=@{mdpi=48;hdpi=72;xhdpi=96;xxhdpi=144;xxxhdpi=192}
foreach($density in $densities.Keys){
    $size=$densities[$density]
    foreach($name in @('ic_launcher','ic_launcher_round')){Export-Icon (Join-Path $res "mipmap-$density/$name.png") $size $size .68}
    # Adaptive foreground is 108dp; the mark fits inside its central 66dp safe zone.
    $foreground=[int]($size*2.25)
    Export-Icon (Join-Path $res "mipmap-$density/ic_launcher_foreground.png") $foreground $foreground .56
}
$iosAssets=Join-Path $root 'frontend/apps/mobile/ios/App/App/Assets.xcassets'
Export-Icon (Join-Path $iosAssets 'AppIcon.appiconset/AppIcon-512@2x.png') 1024 1024 .68
$splashFiles=@(Get-ChildItem -LiteralPath $res -Recurse -Filter splash.png)+@(Get-ChildItem (Join-Path $iosAssets 'Splash.imageset') -Filter '*.png')
foreach($file in $splashFiles){
    $image=[System.Drawing.Image]::FromFile($file.FullName);$width=$image.Width;$height=$image.Height;$image.Dispose()
    Export-Icon $file.FullName $width $height .22
}
$mark.Dispose();$master.Dispose()
Write-Output 'Updated web, admin, PWA, Android launcher/splash and iOS AppIcon/splash assets.'
