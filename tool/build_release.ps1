$ErrorActionPreference = "Stop"

# Gradle task `buildRustAndroidLibs` trong android/app/build.gradle.kts sẽ tự động gọi cargo-ndk.
Write-Host "Dang build APK release tach ABI (--split-per-abi) + obfuscate + Rust story_core..." -ForegroundColor Cyan
flutter build apk --release --split-per-abi --obfuscate --split-debug-info=build/debug-info

$apkDir = "build/app/outputs/flutter-apk"
$apks = Get-ChildItem -Path $apkDir -Filter "app-*-release.apk" | Sort-Object Name

Write-Host "`nKet qua kich thuoc APK:" -ForegroundColor Green
$apks | Select-Object Name,
    @{Name = "Size (MB)"; Expression = { [math]::Round($_.Length / 1MB, 2) } },
    @{Name = "Bytes"; Expression = { $_.Length } } |
    Format-Table -AutoSize
