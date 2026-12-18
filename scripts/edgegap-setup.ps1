# Sets up the Edgegap side of the EdgegapAllocator module through the Edgegap API, no dashboard needed:
#   registry -> short-lived credentials -> docker push -> app + app version (with the port the allocator waits for)
#
#   $env:EDGEGAP_API_TOKEN = "token <your API token>"      # console: User Settings > Tokens
#   .\scripts\edgegap-setup.ps1 -Image my-server:local
#
# -Image    linux/amd64 dedicated server image (omit: only registry + app are created)
# -App      default ugs-matchmaker-app         (EdgegapAllocator.cs ApplicationName)
# -Version  default UTC YYYYMMDD-HHMM           (EdgegapAllocator.cs VersionName)
# -Port 7777  -PortName gameport  -Protocol UDP (TCP, UDP, TCP/UDP, WS, WSS)
# Idempotent: reuses the registry and app; an existing version gets the new image tag.
param(
  [string]$Image = "", [string]$App = "ugs-matchmaker-app", [string]$Version = (Get-Date).ToUniversalTime().ToString("yyyyMMdd-HHmm"),
  [int]$Port = 7777, [string]$PortName = "gameport", [string]$Protocol = "UDP"
)
$ErrorActionPreference = "Stop"
if (-not $env:EDGEGAP_API_TOKEN) { throw 'Set EDGEGAP_API_TOKEN (the value starts with "token ").' }
$auth = $env:EDGEGAP_API_TOKEN; if ($auth -notmatch '^(token|Bearer) ') { $auth = "token $auth" }
$api = if ($env:EDGEGAP_API_URL) { $env:EDGEGAP_API_URL } else { "https://api.edgegap.com" }

function Call($method, $path, $body = $null, $ok = @()) {
  $p = @{ Method = $method; Uri = "$api$path"; Headers = @{ authorization = $auth }; ContentType = "application/json"; UseBasicParsing = $true }
  if ($null -ne $body) { $p.Body = ($body | ConvertTo-Json -Depth 10 -Compress) }
  $code = 0; $text = ""
  try { $r = Invoke-WebRequest @p; $code = [int]$r.StatusCode; $text = $r.Content }
  catch {
    if (-not $_.Exception.Response) { throw "$method $path -> $($_.Exception.Message)" }
    $code = [int]$_.Exception.Response.StatusCode
    $text = if ($_.ErrorDetails) { $_.ErrorDetails.Message } else { "" }
  }
  if ($code -ge 300 -and $ok -notcontains $code) { throw "$method $path -> $code $($text.Substring(0, [Math]::Min(300, $text.Length)))" }
  [pscustomobject]@{ Status = $code; Json = $(if ($text) { try { $text | ConvertFrom-Json } catch { $null } } else { $null }) }
}

$reg = Call POST "/v3/container-registry" $null @(409)
if ($reg.Status -eq 409) { $reg = Call GET "/v3/container-registry" }
$hostName = if ($reg.Json.registry_host) { $reg.Json.registry_host } else { "registry.edgegap.com" }; $project = $reg.Json.project
Write-Host "Registry: $hostName/$project"

$icon = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
$null = Call POST "/v1/app" @{ name = $App; is_active = $true; image = $icon } @(409)
Write-Host "App: $App"
if (-not $Image) { Write-Host "No -Image given: registry and app are ready; run again with -Image to push and create the version."; return }

$cred = (Call POST "/v3/container-registry/short-lived-credentials" @{ label = "ugs-allocator-setup" }).Json
$remote = "$hostName/$project/${App}:$Version"
try {
  docker tag $Image $remote; if ($LASTEXITCODE) { throw "docker tag failed" }
  for ($i = 1; $i -le 4; $i++) { # new credentials can take a few seconds to be accepted
    $cred.secret | docker login $hostName --username $cred.username --password-stdin | Out-Null
    if ($LASTEXITCODE -eq 0) { docker push $remote; if ($LASTEXITCODE -eq 0) { break } }
    if ($i -eq 4) { throw "docker push failed" }
    Start-Sleep 5
  }
} finally {
  try { $null = Call DELETE "/v3/container-registry/short-lived-credentials/$($cred.id)" $null @(404) } catch {}
  docker logout $hostName 2>$null | Out-Null
}

$tags = @{ docker_tag = $Version; docker_image = "$project/$App" }
$upd = Call PATCH "/v1/app/$App/version/$Version" $tags @(404)
if ($upd.Status -eq 404) {
  $null = Call POST "/v1/app/$App/version" ($tags + @{
    name = $Version; is_active = $true; docker_repository = $hostName; registry_profile = "Edgegap"
    req_cpu = 256; req_memory = 512; req_video = 0; max_duration = 30
    ports = @(@{ port = $Port; protocol = $Protocol; to_check = $true; tls_upgrade = $false; name = $PortName })
  })
}
Write-Host "Version: $Version"
Write-Host ""
Write-Host "Set these constants in modules/EdgegapAllocator/Project/EdgegapAllocator.cs:"
Write-Host "  ApplicationName = `"$App`"; VersionName = `"$Version`"; PortName = `"$PortName`";"
Write-Host "Then store your token as the Unity secret EDGEGAP_API_TOKEN (with the 'token ' prefix)."
