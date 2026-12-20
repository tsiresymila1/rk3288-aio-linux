# Windows port of deploy.sh (same steps, same checks). Run it through scripts\deploy.cmd, with the tablet running ANDROID + adb.
#   deploy.cmd [--dist DIR] [--release TAG|latest] [--boot] [--linux-in-recovery] [--dry-run]
# Default layout: partition `boot` = Linux (the tablet starts Linux by itself), partition `recovery` = the ORIGINAL Android
# boot image (`adb reboot recovery` starts Android). The originals are backed up first, every write is read back and compared.
#   --linux-in-recovery  old layout: Android stays the default start, Linux only with `adb reboot recovery`
#   --no-rootfs          do not push debian.img again (only rewrite boot and recovery)
#   --default            accepted for compatibility (it is now the default)
#   --dry-run            download + verify + check the tablet, print the plan, WRITE NOTHING.
# Connect ONE tablet at a time (they all report the same adb serial).
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'                      # Invoke-WebRequest is very slow with the progress bar
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }   # Windows PowerShell 5.1 defaults to old TLS

$Repo = if ($env:REPO) { $env:REPO } else { 'tsiresymila1/rk3288-aio-linux' }
$Root = Split-Path -Parent $PSScriptRoot
$Dist = Join-Path $Root 'dist'; $Rel = ''; $Boot = $false; $LinuxInRecovery = $false; $NoRootfs = $false; $DryRun = $false
for ($i = 0; $i -lt $args.Count; $i++) {
  switch -regex ($args[$i]) {
    '^--?dist$'                { $Dist = $args[++$i] }
    '^--?release$'             { $Rel = $args[++$i] }
    '^--?boot$'                { $Boot = $true }
    '^--?default$'             { }
    '^--?linux-in-recovery$'   { $LinuxInRecovery = $true }
    '^--?no-rootfs$'           { $NoRootfs = $true }
    '^--?dry-?run$'            { $DryRun = $true }
    default                    { throw "unknown argument $($args[$i])" }
  }
}

function Say($m) { Write-Host "`n== $m" }
function Die($m) { Write-Host "ABORT: $m" -ForegroundColor Red; exit 1 }
function Sha($f) { (Get-FileHash -Algorithm SHA256 -LiteralPath $f).Hash.ToLower() }
function Sh([string]$cmd) { ((& $script:adb shell $cmd) -join "`n").Replace("`r", '').Trim() }   # adb shell, CR stripped
function Put($src, $dst) { & $script:adb push $src $dst | Out-Null; if ($LASTEXITCODE) { Die "adb push $src failed" } }
function Pull($src, $dst) { & $script:adb pull $src $dst | Out-Null; if ($LASTEXITCODE) { Die "adb pull $src failed" } }

# --- tools: adb (must be installed), zstd (downloaded next to the script if missing)
$script:adb = (Get-Command adb -ErrorAction SilentlyContinue).Source
if (-not $script:adb) { Die 'adb not found. Install Android "platform-tools" and add it to PATH (https://developer.android.com/tools/releases/platform-tools).' }
$Tools = Join-Path $Root 'tools'
$zstd = (Get-Command zstd -ErrorAction SilentlyContinue).Source
if (-not $zstd) {
  $zexe = Get-ChildItem -Path (Join-Path $Tools 'zstd') -Recurse -Filter zstd.exe -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $zexe) {
    Say 'downloading zstd (one-time)'
    New-Item -ItemType Directory -Force -Path (Join-Path $Tools 'zstd') | Out-Null
    $zip = Join-Path $Tools 'zstd.zip'
    Invoke-WebRequest 'https://github.com/facebook/zstd/releases/download/v1.5.6/zstd-v1.5.6-win64.zip' -OutFile $zip
    Expand-Archive -Force $zip (Join-Path $Tools 'zstd'); Remove-Item $zip
    $zexe = Get-ChildItem -Path (Join-Path $Tools 'zstd') -Recurse -Filter zstd.exe | Select-Object -First 1
  }
  $zstd = $zexe.FullName
}

# --- images
New-Item -ItemType Directory -Force -Path $Dist | Out-Null
if ($Rel) {
  Say "downloading release $Rel"
  $base = if ($Rel -eq 'latest') { "https://github.com/$Repo/releases/latest/download" } else { "https://github.com/$Repo/releases/download/$Rel" }
  foreach ($f in 'boot-linux.img', 'debian.img.zst', 'SHA256SUMS') { Invoke-WebRequest "$base/$f" -OutFile (Join-Path $Dist $f) }
}
$BootImg = Join-Path $Dist 'boot-linux.img'; $Zst = Join-Path $Dist 'debian.img.zst'
if (-not ((Test-Path $BootImg) -and (Test-Path $Zst))) { Die "missing images in $Dist" }
foreach ($line in Get-Content (Join-Path $Dist 'SHA256SUMS')) {
  if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
    $want = $Matches[1].ToLower(); $name = $Matches[2].Trim(); $f = Join-Path $Dist $name
    if (-not (Test-Path $f)) { Die "SHA256SUMS lists $name but it is missing" }
    if ((Sha $f) -ne $want) { Die "checksum mismatch on $name" }
    Write-Host "$name : OK"
  }
}

# --- tablet checks
Say 'waiting for tablet (Android, adb)'
$n = @((& $script:adb devices) | Where-Object { $_ -match '\sdevice\s*$' }).Count
if (-not $env:ANDROID_SERIAL -and $n -gt 1) { & $script:adb devices; Die 'several adb devices connected: unplug the others or set ANDROID_SERIAL=<serial>' }
& $script:adb wait-for-device
& $script:adb root 2>$null | Out-Null; Start-Sleep -Seconds 3; & $script:adb wait-for-device
if ((Sh 'id') -notmatch 'uid=0') { Die 'no adb root on this tablet' }

Say 'sanity checks'
$hw = Sh 'getprop ro.hardware'
if ($hw -ne 'rk30board') { Die "unexpected hardware '$hw' (expected rk30board)" }
$rec = Sh 'readlink /dev/block/platform/*/by-name/recovery'
$ud = Sh 'readlink /dev/block/platform/*/by-name/userdata'
if ($rec -ne '/dev/block/mmcblk0p6') { Die "recovery is '$rec', expected mmcblk0p6" }
if ((Sh 'cat /sys/block/mmcblk0/mmcblk0p6/size') -ne '65536') { Die 'recovery partition size is not 65536 sectors' }
if ((Sh 'mount') -notmatch ' /data ext4 ') { Die '/data is not ext4' }
$ID = Sh 'cat /sys/class/mmc_host/mmc0/mmc0:*/serial'
if (-not $ID) { Die 'cannot read eMMC serial' }
Write-Host "tablet eMMC serial: $ID   userdata=$ud"
$need = [math]::Floor((Get-Item $Zst).Length * 7 / 1024)                         # decompressed image is ~6x the .zst, in KiB
$st = (Sh 'stat -f -c %a_%S /data').Split('_')
$free = [math]::Floor([int64]$st[0] * [int64]$st[1] / 1024)
Write-Host "free on /data: $free KiB (need ~$need KiB)"
if (-not $NoRootfs -and $free -le $need) { Die 'not enough free space on /data' }

$B = Join-Path $Root "backups\$ID"
$already = Sh 'if [ -f /data/linux/.deployed ]; then echo yes; else echo no; fi'
if ($DryRun) {
  Say ('DRY RUN: everything above passed. Would now: back up recovery and boot, push debian.img, ' + $(if ($LinuxInRecovery) { 'write Linux into recovery' } else { 'write the Android boot image into recovery, then Linux into boot' }))
  Write-Host 'Nothing was written.'; exit 0
}

New-Item -ItemType Directory -Force -Path $B | Out-Null
$RecBak = Join-Path $B 'recovery.img'
if (-not (Test-Path $RecBak)) {
  if ($already -eq 'yes') { Write-Host 'WARNING: already deployed earlier, no original recovery backup for this unit' }
  else {
    Say "backing up original recovery -> $RecBak"
    Sh 'dd if=/dev/block/mmcblk0p6 of=/data/local/tmp/part.img bs=1048576' | Out-Null
    Pull '/data/local/tmp/part.img' $RecBak; Sh 'rm -f /data/local/tmp/part.img' | Out-Null
    if ((Get-Item $RecBak).Length -ne 33554432) { Remove-Item $RecBak; Die 'backup size wrong' }
    "$(Sha $RecBak)  recovery.img`n" | Set-Content -NoNewline -Encoding ascii "$RecBak.sha256"
    Set-ItemProperty $RecBak -Name IsReadOnly -Value $true
  }
}

if (-not $NoRootfs) {
  Say "firmware from this tablet's Android (wifi/bt)"
  $fw = Join-Path $env:TEMP 'rk3288-fw'; New-Item -ItemType Directory -Force -Path $fw | Out-Null
  & $script:adb pull /system/vendor/firmware/bcm43438a1.hcd (Join-Path $fw 'BCM43430A1.hcd') 2>$null | Out-Null
  Sh 'mkdir -p /data/linux/firmware' | Out-Null
  if (Test-Path (Join-Path $fw 'BCM43430A1.hcd')) { Put (Join-Path $fw 'BCM43430A1.hcd') '/data/linux/firmware/' }

  Say 'pushing debian.img (this takes a few minutes)'
  $T = Join-Path $env:TEMP 'rk3288-debian.img'
  & $zstd -d -f -q $Zst -o $T; if ($LASTEXITCODE) { Die 'zstd failed' }
  $SZ = (Get-Item $T).Length
  Put $T '/data/linux/debian.img.tmp'
  if ((Sh 'stat -c %s /data/linux/debian.img.tmp') -ne "$SZ") { Die 'pushed size differs from local size' }
  Sh 'mv /data/linux/debian.img.tmp /data/linux/debian.img && touch /data/linux/.deployed && sync' | Out-Null
  Remove-Item $T
}

# write a partition from a local image, then read it back and compare the hash
function WritePart($img, $partNum) {
  $N = (Get-Item $img).Length; $blocks = [math]::Ceiling($N / 1048576)
  Put $img '/data/local/tmp/boot-linux.img'
  Sh "dd if=/data/local/tmp/boot-linux.img of=/dev/block/mmcblk0p$partNum bs=1048576; sync; echo 3 > /proc/sys/vm/drop_caches; rm /data/local/tmp/boot-linux.img" | Out-Null
  Sh "dd if=/dev/block/mmcblk0p$partNum of=/data/local/tmp/rb.img bs=1048576 count=$blocks" | Out-Null
  $rb = Join-Path $env:TEMP 'rk3288-readback.img'
  Pull '/data/local/tmp/rb.img' $rb; Sh 'rm -f /data/local/tmp/rb.img' | Out-Null
  $bytes = [IO.File]::ReadAllBytes($rb)
  $got = ([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes, 0, [int]$N)) -replace '-', '').ToLower()
  Remove-Item $rb
  return ($got -eq (Sha $img))
}

$Deployed = "$(Get-Date -Format u) deployed"
if (-not $LinuxInRecovery) {
  Say 'Linux in boot (default start), original Android boot image in recovery'
  if ((Sh 'readlink /dev/block/platform/*/by-name/boot') -ne '/dev/block/mmcblk0p5') { Die 'boot is not mmcblk0p5' }
  if ((Sh 'cat /sys/block/mmcblk0/mmcblk0p5/size') -ne '65536') { Die 'boot partition size is not 65536 sectors' }
  $have = Sh 'if [ -f /data/linux/.default-boot ]; then echo yes; else echo no; fi'
  $BootBak = Join-Path $B 'boot.img'
  if (-not (Test-Path $BootBak)) {
    if ($have -eq 'yes') { Die "boot already holds Linux and there is no original boot backup in $B : cannot continue safely" }
    Write-Host "backing up the original boot -> $BootBak"
    Sh 'dd if=/dev/block/mmcblk0p5 of=/data/local/tmp/part.img bs=1048576' | Out-Null
    Pull '/data/local/tmp/part.img' $BootBak; Sh 'rm -f /data/local/tmp/part.img' | Out-Null
    if ((Get-Item $BootBak).Length -ne 33554432) { Remove-Item $BootBak; Die 'boot backup size wrong' }
    "$(Sha $BootBak)  boot.img`n" | Set-Content -NoNewline -Encoding ascii "$BootBak.sha256"
    Set-ItemProperty $BootBak -Name IsReadOnly -Value $true
  }
  $magic = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($BootBak)[0..7])
  if ($magic -ne 'ANDROID!') { Die "$BootBak is not an Android boot image" }
  # keep a copy on the tablet so Linux itself can put Android back (android-boot)
  Put $BootBak '/data/linux/android-boot.img'; Put "$BootBak.sha256" '/data/linux/android-boot.img.sha256'
  if (-not (WritePart $BootBak 6)) { Die "recovery (Android) read-back mismatch! restore with the backup in $B (Loader mode if needed)" }
  Write-Host 'recovery (Android) written and verified'
  if (-not (WritePart $BootImg 5)) { Die "boot (Linux) read-back mismatch! restore with the backup in $B (Loader mode if needed)" }
  Write-Host 'boot (Linux) written and verified'
  Sh 'touch /data/linux/.default-boot' | Out-Null
  "$Deployed layout=boot(linux)+recovery(android)" | Add-Content (Join-Path $B 'deploy.log')
  Say "OK. Linux starts by itself. Android: 'adb reboot recovery' from Android, or 'android-boot --yes' from Linux."
  if ($Boot) { & $script:adb reboot }
} else {
  Say 'Linux in recovery (Android stays the default start)'
  if (-not (WritePart $BootImg 6)) { Die "recovery read-back mismatch! restore with the backup in $B (Loader mode if needed)" }
  "$Deployed layout=recovery(linux)" | Add-Content (Join-Path $B 'deploy.log')
  Say 'OK. Android is untouched. Boot Linux with:  adb reboot recovery'
  if ($Boot) { & $script:adb reboot recovery }
}
