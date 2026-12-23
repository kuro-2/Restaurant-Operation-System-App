# Deploys the integration Edge Functions to the PCD Supabase project.
# One-time: install the Supabase CLI and sign in with the account that owns the project:
#   supabase login
# Then run from anywhere:
#   & D:\qsr-platform\tools\deploy_functions.ps1
# The functions check their own callers (an internal token kept in Vault, or a signed Toast webhook),
# so they are deployed without the gateway's JWT check. Toast, OpenTable and Nexora credentials are
# entered in PCD Kitchen → Integrations and stay in the database vault. Only the Stripe keys are
# function secrets (Supabase → Edge Functions → Secrets); see docs/PAYMENTS.md.
param(
  [string]$ProjectRef = "mjuxzellwtompiojnhph",
  [string[]]$Functions = @("toast-sync", "toast-orders", "toast-checkout", "opentable", "opentable-sync", "toast-loyalty", "toast-webhook", "pay", "pcd-pay", "demo-shop")
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  foreach ($f in $Functions) {
    Write-Host "Deploying $f ..." -ForegroundColor Cyan
    supabase functions deploy $f --project-ref $ProjectRef --no-verify-jwt
    if ($LASTEXITCODE -ne 0) { throw "Deploy of $f failed" }
  }
  Write-Host "Done. In PCD Kitchen → Integrations, switch a connection to Sandbox or Production to use them." -ForegroundColor Green
} finally {
  Pop-Location
}
