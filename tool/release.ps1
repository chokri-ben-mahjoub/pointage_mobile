# Publie une mise à jour de l'app Android en une commande :
#   powershell -ExecutionPolicy Bypass -File tool\release.ps1 -Fr "Correction X" -En "Fix X" -Ar "..."
# 1) incrémente la version (pubspec.yaml + update.json)  2) build l'APK signé
# 3) commit + push update.json  4) crée la release GitHub avec pointage.apk
# Les téléphones détectent la nouvelle version via update.json au lancement.
# IMPORTANT : l'APK doit être signé avec la MÊME clé (par défaut la clé debug ~/.android/debug.keystore, sauf si android\key.properties existe)
# que les versions déjà installées, sinon Android refuse la mise à jour
# par-dessus (et il faudrait désinstaller = perte des données).
param([string]$Fr = '', [string]$En = '', [string]$Ar = '')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  $ver = (python tool\bump_version.py $Fr $En $Ar).Trim()
  $name = $ver.Split('+')[0]
  flutter build apk --release
  if ($LASTEXITCODE -ne 0) { throw 'flutter build a échoué' }
  $apk = 'build\app\outputs\flutter-apk\app-release.apk'
  Copy-Item $apk 'build\pointage.apk' -Force
  git add pubspec.yaml pubspec.lock update.json lib android/app/src
  git commit -m "Release $ver"
  git tag "v$name"
  git push origin main --tags
  if (Get-Command gh -ErrorAction SilentlyContinue) {
    gh release create "v$name" 'build\pointage.apk' --title "v$name" --notes "$Fr"
    Write-Host "Publié : v$name"
  } else {
    Write-Host "gh absent : créez la release v$name sur GitHub et joignez build\pointage.apk (nom: pointage.apk)."
  }
} finally { Pop-Location }
