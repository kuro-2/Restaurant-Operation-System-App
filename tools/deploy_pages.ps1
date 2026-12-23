# Publishes both web apps to GitHub Pages:
#   Customer app (Prime Concepts Detroit): https://kuro-2.github.io/Restaurant-Operation-System-App/
#   Restaurant app (PCD Kitchen):          https://kuro-2.github.io/Restaurant-Operation-System-App/restaurant/
#   Payments pages (no build needed):      https://kuro-2.github.io/Restaurant-Operation-System-App/payments/
#
# Usage (PowerShell, from anywhere):
#   D:\qsr-platform\tools\deploy_pages.ps1             # rebuild both, then publish
#   D:\qsr-platform\tools\deploy_pages.ps1 -SkipBuild  # publish the last builds
#
# The site is served from the `gh-pages` branch, which holds only the built files.
# Each run replaces that branch with a single fresh commit. `main` is never touched.
# The builds contain only the Supabase publishable key, which is meant to be public.
# The two apps share one web address, so the restaurant app keeps its sign-in apart
# (see QsrConfig.init webSessionKey and the BroadcastChannel note in its web/index.html).
param([switch]$SkipBuild)
$ErrorActionPreference = 'Stop'

$root = Split-Path $PSScriptRoot -Parent
$site = Join-Path $root 'dist\pages'
$repo = 'https://github.com/kuro-2/Restaurant-Operation-System-App.git'
$apps = @(
  @{ Dir = 'apps\customer_mobile'; Base = '/Restaurant-Operation-System-App/'; Dest = '' },
  @{ Dir = 'apps\operator_mobile'; Base = '/Restaurant-Operation-System-App/restaurant/'; Dest = 'restaurant' }
)

$flutter = (Get-Command flutter -ErrorAction SilentlyContinue).Source
if (-not $flutter) { $flutter = 'D:\dev\flutter\bin\flutter.bat' }

foreach ($a in $apps) {
  $appDir = Join-Path $root $a.Dir
  if (-not $SkipBuild) {
    Push-Location $appDir
    try {
      & $flutter build web --release --base-href $a.Base --output build/web_pages
      if ($LASTEXITCODE -ne 0) { throw "flutter build web failed for $($a.Dir)" }
    } finally { Pop-Location }
  }
  if (-not (Test-Path (Join-Path $appDir 'build\web_pages\index.html'))) { throw "No build found for $($a.Dir)" }
}

if (Test-Path $site) { Remove-Item -Recurse -Force $site }
New-Item -ItemType Directory -Force $site | Out-Null
foreach ($a in $apps) {
  $dest = if ($a.Dest) { Join-Path $site $a.Dest } else { $site }
  New-Item -ItemType Directory -Force $dest | Out-Null
  Copy-Item -Recurse -Force (Join-Path $root "$($a.Dir)\build\web_pages\*") $dest
}
Copy-Item -Recurse -Force (Join-Path $root 'apps\payments_web') (Join-Path $site 'payments')
New-Item -ItemType File (Join-Path $site '.nojekyll') | Out-Null

Push-Location $site
try {
  git init -q -b gh-pages
  git config core.autocrlf false
  git add -A
  git -c user.name="$(git -C $root config user.name)" -c user.email="$(git -C $root config user.email)" commit -q -m "Deploy web apps ($(git -C $root rev-parse --short HEAD))"
  git push -q --force $repo gh-pages
  if ($LASTEXITCODE -ne 0) { throw 'git push failed' }
} finally { Pop-Location }

Write-Host 'Published. GitHub takes about a minute to update:'
Write-Host '  Customer:   https://kuro-2.github.io/Restaurant-Operation-System-App/'
Write-Host '  Restaurant: https://kuro-2.github.io/Restaurant-Operation-System-App/restaurant/'
Write-Host '  Payments:   https://kuro-2.github.io/Restaurant-Operation-System-App/payments/'
