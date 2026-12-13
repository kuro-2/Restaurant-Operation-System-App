# Publishes the customer web app (Pip's) to GitHub Pages:
#   https://kuro-2.github.io/Restaurant-Operation-System-App/
#
# Usage (PowerShell, from anywhere):
#   D:\qsr-platform\tools\deploy_pages.ps1             # rebuild, then publish
#   D:\qsr-platform\tools\deploy_pages.ps1 -SkipBuild  # publish the last build
#
# The site is served from the `gh-pages` branch, which holds only the built files.
# Each run replaces that branch with a single fresh commit. `main` is never touched.
# The build contains only the Supabase publishable key, which is meant to be public.
param([switch]$SkipBuild)
$ErrorActionPreference = 'Stop'

$root = Split-Path $PSScriptRoot -Parent
$app = Join-Path $root 'apps\customer_mobile'
$out = Join-Path $app 'build\web_pages'
$site = Join-Path $root 'dist\pages'
$repo = 'https://github.com/kuro-2/Restaurant-Operation-System-App.git'

$flutter = (Get-Command flutter -ErrorAction SilentlyContinue).Source
if (-not $flutter) { $flutter = 'D:\dev\flutter\bin\flutter.bat' }

if (-not $SkipBuild) {
  Push-Location $app
  try {
    & $flutter build web --release --base-href /Restaurant-Operation-System-App/ --output build/web_pages
    if ($LASTEXITCODE -ne 0) { throw 'flutter build web failed' }
  } finally { Pop-Location }
}
if (-not (Test-Path (Join-Path $out 'index.html'))) { throw "No build found in $out" }

if (Test-Path $site) { Remove-Item -Recurse -Force $site }
New-Item -ItemType Directory -Force $site | Out-Null
Copy-Item -Recurse -Force (Join-Path $out '*') $site
New-Item -ItemType File (Join-Path $site '.nojekyll') | Out-Null

Push-Location $site
try {
  git init -q -b gh-pages
  git config core.autocrlf false
  git add -A
  git -c user.name="$(git -C $root config user.name)" -c user.email="$(git -C $root config user.email)" commit -q -m "Deploy customer web app ($(git -C $root rev-parse --short HEAD))"
  git push -q --force $repo gh-pages
  if ($LASTEXITCODE -ne 0) { throw 'git push failed' }
} finally { Pop-Location }

Write-Host 'Published. GitHub takes about a minute to update:'
Write-Host '  https://kuro-2.github.io/Restaurant-Operation-System-App/'
