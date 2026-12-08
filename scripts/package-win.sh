#!/usr/bin/env bash
#
# 打包 Windows 电脑端（amd64），产物放到 server/dist/PocketDesk-win-amd64/
#
# 用法：scripts/package-win.sh
# 版本号取 app/pubspec.yaml，应用图标由 App 的 1024 图标生成。
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
server="$root/server"
dist="$server/dist/PocketDesk-win-amd64"
version="$(sed -n 's/^version: *\([0-9.]*\).*/\1/p' "$root/app/pubspec.yaml")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

rm -rf "$dist"
mkdir -p "$dist"

cd "$server"
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-H=windowsgui -s -w -X main.version=$version" -o "$dist/PocketDesk.exe" ./cmd/pocketdesk
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-s -w -X main.version=$version" -o "$dist/pocketdesk-cli.exe" ./cmd/pocketdesk

# 生成多尺寸 Windows .ico（PNG-in-ICO）
src="$root/app/ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png"
for s in 16 32 48 64 128 256; do
  sips -z "$s" "$s" "$src" --out "$work/icon_${s}.png" >/dev/null
done
python3 - "$work" "$dist/PocketDesk.ico" <<'PY'
import os, struct, sys

work, out = sys.argv[1], sys.argv[2]
sizes = [16, 32, 48, 64, 128, 256]
blobs = [open(os.path.join(work, f"icon_{s}.png"), "rb").read() for s in sizes]
header = struct.pack("<HHH", 0, 1, len(sizes))
offset = 6 + 16 * len(sizes)
entries = []
for s, b in zip(sizes, blobs):
    dim = 0 if s >= 256 else s
    entries.append(struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(b), offset))
    offset += len(b)
with open(out, "wb") as f:
    f.write(header)
    for e in entries:
        f.write(e)
    for b in blobs:
        f.write(b)
PY

printf '\xEF\xBB\xBF' > "$dist/install.ps1"
cat >> "$dist/install.ps1" <<'PS1'
$ErrorActionPreference = 'Stop'
$src = $PSScriptRoot
$dest = Join-Path $env:LOCALAPPDATA 'PocketDesk'
New-Item -ItemType Directory -Force -Path $dest | Out-Null

# 停止正在运行的旧进程
Get-CimInstance Win32_Process -EA SilentlyContinue |
  Where-Object { $_.ExecutablePath -and ($_.ExecutablePath -like "$dest\*") } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -EA SilentlyContinue }
Start-Sleep -Milliseconds 400

Copy-Item -Force (Join-Path $src 'PocketDesk.exe') (Join-Path $dest 'PocketDesk.exe')
Copy-Item -Force (Join-Path $src 'pocketdesk-cli.exe') (Join-Path $dest 'pocketdesk-cli.exe')
Copy-Item -Force (Join-Path $src 'PocketDesk.ico') (Join-Path $dest 'PocketDesk.ico')
Copy-Item -Force (Join-Path $src 'uninstall.ps1') (Join-Path $dest 'uninstall.ps1')

$exe = Join-Path $dest 'PocketDesk.exe'
$ico = Join-Path $dest 'PocketDesk.ico'
$wsh = New-Object -ComObject WScript.Shell
foreach ($dir in @(
  (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'),
  ([Environment]::GetFolderPath('Desktop'))
)) {
  if ($dir -and (Test-Path $dir)) {
    $sc = $wsh.CreateShortcut((Join-Path $dir 'PocketDesk.lnk'))
    $sc.TargetPath = $exe
    $sc.Arguments = 'app'
    $sc.WorkingDirectory = $dest
    $sc.IconLocation = "$ico,0"
    $sc.Save()
  }
}

& $exe install | Out-Null
Write-Output "已安装到：$dest"
PS1

printf '\xEF\xBB\xBF' > "$dist/uninstall.ps1"
cat >> "$dist/uninstall.ps1" <<'PS1'
$ErrorActionPreference = 'SilentlyContinue'
$dest = Join-Path $env:LOCALAPPDATA 'PocketDesk'
$exe = Join-Path $dest 'PocketDesk.exe'
if (Test-Path $exe) { & $exe uninstall | Out-Null }
Get-CimInstance Win32_Process |
  Where-Object { $_.ExecutablePath -and ($_.ExecutablePath -like "$dest\*") } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
foreach ($dir in @(
  (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'),
  ([Environment]::GetFolderPath('Desktop'))
)) {
  Remove-Item -Force (Join-Path $dir 'PocketDesk.lnk')
}
Remove-Item -Recurse -Force $dest
Write-Output "已卸载：$dest"
PS1

if command -v zip >/dev/null 2>&1; then
  (cd "$server/dist" && rm -f PocketDesk-win-amd64.zip && zip -rq PocketDesk-win-amd64.zip PocketDesk-win-amd64)
fi

echo "已打包：${dist}（版本 ${version}）"
