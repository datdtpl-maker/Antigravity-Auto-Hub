# Local Antigravity 2.x language-server bridge. Never exports CSRF or token data.
if (-not ('AntigravityLocalRpc' -as [type])) {
    # .NET 8 marks HttpWebRequest obsolete; retain its per-request certificate callback
    # for Windows PowerShell 5.1 compatibility without changing global TLS validation.
    Add-Type -IgnoreWarnings -WarningAction SilentlyContinue @"
using System;
using System.IO;
using System.Net;
using System.Net.WebSockets;
using System.Text;
using System.Threading;
using System.Text.RegularExpressions;
public static class AntigravityLocalRpc {
    public static string Cdp(string address, string message) {
        var uri = new Uri(address);
        if (uri.Scheme != "ws" || uri.Host != "127.0.0.1" || !uri.AbsolutePath.StartsWith("/devtools/page/"))
            throw new ArgumentException("Expected local page debugger");
        using (var timeout = new CancellationTokenSource(5000))
        using (var socket = new ClientWebSocket()) {
            socket.Options.Proxy = null;
            socket.ConnectAsync(uri, timeout.Token).GetAwaiter().GetResult();
            byte[] payload = Encoding.UTF8.GetBytes(message);
            socket.SendAsync(new ArraySegment<byte>(payload), WebSocketMessageType.Text, true, timeout.Token).GetAwaiter().GetResult();
            var buffer = new byte[8192];
            while (true) {
                using (var data = new MemoryStream()) {
                    WebSocketReceiveResult part;
                    do {
                        part = socket.ReceiveAsync(new ArraySegment<byte>(buffer), timeout.Token).GetAwaiter().GetResult();
                        if (part.MessageType == WebSocketMessageType.Close) throw new IOException("Debugger closed");
                        data.Write(buffer, 0, part.Count);
                        if (data.Length > 1048576) throw new IOException("Debugger response too large");
                    } while (!part.EndOfMessage);
                    var result = Encoding.UTF8.GetString(data.ToArray());
                    if (Regex.IsMatch(result, "\"id\"\\s*:\\s*1\\s*[,}]")) return result;
                }
            }
        }
    }
    public static string Post(int port, string csrf, string method) {
        // The method and loopback origin are fixed; no arbitrary destinations.
        if (method != "GetUserStatus" && method != "GetAllCascadeTrajectories")
            throw new ArgumentException("Unsupported read-only method");
        var request = (HttpWebRequest)WebRequest.Create("https://127.0.0.1:" + port +
            "/exa.language_server_pb.LanguageServerService/" + method);
        request.Proxy = null;
        request.AllowAutoRedirect = false;
        request.Method = "POST";
        request.ContentType = "application/json";
        request.Headers["x-codeium-csrf-token"] = csrf;
        request.Timeout = 5000;
        request.ReadWriteTimeout = 5000;
        // Only this loopback request accepts the application's self-signed certificate.
        request.ServerCertificateValidationCallback = (sender, cert, chain, errors) => true;
        byte[] body = Encoding.UTF8.GetBytes("{}");
        request.ContentLength = body.Length;
        using (var stream = request.GetRequestStream()) stream.Write(body, 0, body.Length);
        using (var response = request.GetResponse())
        using (var reader = new StreamReader(response.GetResponseStream())) return reader.ReadToEnd();
    }
}
"@
}

function Get-AsarText {
    param([string]$ArchivePath, [string]$InternalPath)
    if (-not (Test-Path -LiteralPath $ArchivePath)) { return $null }
    $stream = [IO.File]::OpenRead($ArchivePath)
    try {
        $header = New-Object byte[] 16
        if ($stream.Read($header, 0, 16) -ne 16) { return $null }
        $jsonLength = [BitConverter]::ToInt32($header, 12)
        $jsonHeaderLength = [BitConverter]::ToInt32($header, 4)
        if ($jsonLength -le 0 -or $jsonLength -gt 16MB -or $jsonHeaderLength -lt 8) { return $null }
        $jsonBytes = New-Object byte[] $jsonLength
        if ($stream.Read($jsonBytes, 0, $jsonLength) -ne $jsonLength) { return $null }
        $root = [Text.Encoding]::UTF8.GetString($jsonBytes) | ConvertFrom-Json
        $node = $root
        foreach ($part in $InternalPath -split '/') {
            $property = $node.files.PSObject.Properties[$part]
            if (-not $property) { return $null }
            $node = $property.Value
        }
        if ($node.unpacked -or $null -eq $node.offset -or $node.size -le 0) { return $null }
        $payloadOffset = 8 + $jsonHeaderLength + [int64]$node.offset
        $stream.Position = $payloadOffset
        $payload = New-Object byte[] ([int]$node.size)
        if ($stream.Read($payload, 0, $payload.Length) -ne $payload.Length) { return $null }
        return [Text.Encoding]::UTF8.GetString($payload)
    } catch { return $null }
    finally { $stream.Dispose() }
}

function Test-AntigravityRestartCompatibility {
    param([string]$ExecutablePath)
    $appAsar = Join-Path (Join-Path (Split-Path $ExecutablePath) 'resources') 'app.asar'
    $languageServer = Get-AsarText $appAsar 'dist/languageServer.js'
    $main = Get-AsarText $appAsar 'dist/main.js'
    if (-not $languageServer -or -not $main) { return $false }
    $languageRequirements = @('startAndMonitorLanguageServer','killLanguageServer','getLsProcess','LS_BINARY')
    $mainRequirements = @('startAndMonitorLanguageServer','onPortChanged','window-all-closed')
    foreach ($needle in $languageRequirements) { if ($languageServer.IndexOf($needle, [StringComparison]::Ordinal) -lt 0) { return $false } }
    foreach ($needle in $mainRequirements) { if ($main.IndexOf($needle, [StringComparison]::Ordinal) -lt 0) { return $false } }
    return $true
}

function Assert-AntigravityVersion {
    param([string]$Version, [string]$ExecutablePath)
    $parsed=$null
    $versionShape = [version]::TryParse($Version, [ref]$parsed) -and $parsed.Major -eq 2 -and $parsed.Minor -ge 12 -and $parsed.Revision -in @(-1,0)
    $valid = $versionShape
    if ($valid -and $ExecutablePath) { $valid = Test-AntigravityRestartCompatibility $ExecutablePath }
    if ($valid) { return }
    $error=[InvalidOperationException]::new('Antigravity version or restart capabilities have not been validated.')
    $error.Data['HubReason']=if ($versionShape) { 'UnsupportedRuntime' } else { 'UnsupportedVersion' }
    $error.Data['Version']=if ($parsed) { $parsed.ToString() } else { '?' }
    throw $error
}

function Get-RuntimeFailureMessage {
    param($Failure)
    if ($Failure.Exception.Data['HubReason'] -eq 'UnsupportedRuntime') {
        return "IDE $($Failure.Exception.Data['Version']): ch$([char]0x01B0)a t$([char]0x01B0)$([char]0x01A1)ng th$([char]0x00ED)ch gi$([char]0x00E1)m s$([char]0x00E1)t c$([char]0x01A1) ch$([char]0x1EBF) kh$([char]0x1EDF)i $([char]0x0111)$([char]0x1ED9)ng l$([char]0x1EA1)i"
    }
    if ($Failure.Exception.Data['HubReason'] -eq 'UnsupportedVersion') {
        return "IDE $($Failure.Exception.Data['Version']): ch$([char]0x01B0)a h$([char]0x1ED7) tr$([char]0x1EE3)"
    }
    return "Kh$([char]0x00F4)ng k$([char]0x1EBF)t n$([char]0x1ED1)i $([char]0x0111)$([char]0x01B0)$([char]0x1EE3)c IDE"
}

function Get-StoredRuntimeEmail {
    $raw = $null
    if (Get-Command Get-StoredCredential -ErrorAction SilentlyContinue) {
        try { $raw = Get-StoredCredential } catch { }
    }
    if (-not $raw) {
        $fallback = Join-Path $env:USERPROFILE '.gemini\jetski-standalone-oauth-token'
        if (Test-Path -LiteralPath $fallback) {
            try { $raw = [IO.File]::ReadAllText($fallback) } catch { }
        }
    }
    if (-not $raw) { return '' }
    $rt = ''
    try {
        $obj = $raw | ConvertFrom-Json
        $rt = if ($obj.token.refresh_token) { [string]$obj.token.refresh_token } elseif ($obj.refresh_token) { [string]$obj.refresh_token } else { '' }
    } catch { }
    if ($rt -and $script:CachedStoredRt -eq $rt -and $script:CachedStoredEmail) {
        return $script:CachedStoredEmail
    }
    $email = ''
    if (Get-Command Get-CredentialEmail -ErrorAction SilentlyContinue) {
        try { $email = Get-CredentialEmail $raw } catch { }
    }
    if ($email -and $rt) {
        $script:CachedStoredRt = $rt
        $script:CachedStoredEmail = $email
    }
    return $email
}

function ConvertTo-ModelDisplayName {
    param([string]$ModelId)
    if (-not $ModelId) { return '' }
    $id = $ModelId.Trim()
    if ($id -match '^(?i)gemini-4-(neon|argon|hydrogen|carbon)-(?:tiered-)?(xhigh|high|medium|low)$') {
        $fam = $Matches[1].Substring(0,1).ToUpperInvariant() + $Matches[1].Substring(1).ToLowerInvariant()
        $eff = if ($Matches[2] -ieq 'xhigh') { 'XHigh' } else { $Matches[2].Substring(0,1).ToUpperInvariant() + $Matches[2].Substring(1).ToLowerInvariant() }
        return "Gemini 4 $fam ($eff)"
    }
    if ($id -match '^(?i)gemini-(?:4-)?(helium|neon|argon|hydrogen|carbon)-(?:tiered-)?(xhigh|high|medium|low)$') {
        $fam = $Matches[1].Substring(0,1).ToUpperInvariant() + $Matches[1].Substring(1).ToLowerInvariant()
        $eff = if ($Matches[2] -ieq 'xhigh') { 'XHigh' } else { $Matches[2].Substring(0,1).ToUpperInvariant() + $Matches[2].Substring(1).ToLowerInvariant() }
        return "Gemini $fam ($eff)"
    }
    if ($id -match '^(?i)gemini-4-carbon$') { return 'Gemini 4 Carbon' }
    if ($id -match '^(?i)gemini-3\.8-flash-(high|medium|low)$') {
        $eff = $Matches[1].Substring(0,1).ToUpperInvariant() + $Matches[1].Substring(1).ToLowerInvariant()
        return "Gemini 3.8 Flash ($eff)"
    }
    if ($id -match '^(?i)gemini-3-flash$') { return 'Gemini 3 Flash' }
    if ($id -match '^(?i)claude-(opus|sonnet)-(\d+)-(\d+)-(low|medium|high)$') {
        $fam = $Matches[1].Substring(0,1).ToUpperInvariant() + $Matches[1].Substring(1).ToLowerInvariant()
        $eff = $Matches[4].Substring(0,1).ToUpperInvariant() + $Matches[4].Substring(1).ToLowerInvariant()
        return "Claude $fam $($Matches[2]).$($Matches[3]) ($eff)"
    }
    if ($id -match '^(?i)claude-opus-4-6') { return 'Claude Opus 4.6 (Thinking)' }
    if ($id -match '^(?i)claude-sonnet-4-6') { return 'Claude Sonnet 4.6 (Thinking)' }
    if ($id -match '^(?i)gpt-oss-120b-medium$') { return 'GPT-OSS 120B (Medium)' }
    return $id
}

function Get-LatestBrainTranscript {
    $brainPath = Join-Path $env:USERPROFILE '.gemini\antigravity\brain'
    if (-not (Test-Path -LiteralPath $brainPath)) { return $null }
    return Get-ChildItem -LiteralPath $brainPath -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $p = Join-Path $_.FullName '.system_generated\logs\transcript.jsonl'
        if (Test-Path -LiteralPath $p) { Get-Item -LiteralPath $p -ErrorAction SilentlyContinue }
    } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
}

function Get-AntigravityRuntime {
    $parents = @(Get-CimInstance Win32_Process -Filter "Name = 'Antigravity.exe'" -ErrorAction Stop)
    $servers = @(Get-CimInstance Win32_Process -Filter "Name = 'language_server.exe'" -ErrorAction Stop)
    $results = @()
    foreach ($server in $servers) {
        $parent = $parents | Where-Object { $_.ProcessId -eq $server.ParentProcessId } | Select-Object -First 1
        if (-not $parent -or -not $parent.ExecutablePath) { continue }
        $expected = Join-Path (Split-Path $parent.ExecutablePath) 'resources\bin\language_server.exe'
        if ($server.ExecutablePath -ne $expected -or $server.CommandLine -notmatch '--standalone') { continue }
        Assert-AntigravityVersion (Get-Item -LiteralPath $parent.ExecutablePath).VersionInfo.ProductVersion $parent.ExecutablePath
        $csrfMatch = [regex]::Match($server.CommandLine, '--csrf_token(?:=|\s+)"?([^\s"]+)')
        if (-not $csrfMatch.Success) {
            # Antigravity 2.34+ uses stdin bridge token instead of CLI --csrf_token.
            $storedEmail = Get-StoredRuntimeEmail
            if (-not $storedEmail) { throw 'Runtime CSRF unavailable; rotation deferred.' }
            $results += [pscustomobject]@{
                ProcessId = $server.ProcessId; ParentProcessId = $parent.ProcessId
                CreationDate = $server.CreationDate; ExecutablePath = $expected
                Port = 0; Csrf = ''; Email = $storedEmail; NoCsrfBridge = $true
            }
            continue
        }
        $ports = @(Get-NetTCPConnection -OwningProcess $server.ProcessId -State Listen -ErrorAction Stop |
            Where-Object { $_.LocalAddress -in @('127.0.0.1', '::1', '0.0.0.0', '::') } |
            Select-Object -ExpandProperty LocalPort -Unique)
        $found = $false
        foreach ($port in $ports) {
            try {
                $status = [AntigravityLocalRpc]::Post($port, $csrfMatch.Groups[1].Value, 'GetUserStatus') | ConvertFrom-Json
                if (-not $status.userStatus.email) { continue }
                $results += [pscustomobject]@{
                    ProcessId = $server.ProcessId; ParentProcessId = $parent.ProcessId
                    CreationDate = $server.CreationDate; ExecutablePath = $expected
                    Port = $port; Csrf = $csrfMatch.Groups[1].Value; Email = $status.userStatus.email
                }
                $found = $true
                break
            } catch { }
        }
        if (-not $found) { throw 'Cannot verify language-server identity; rotation deferred.' }
    }
    if ($parents.Count -and -not $results.Count) { throw 'Antigravity is starting or unsupported; rotation deferred.' }
    return $results
}

function Test-RuntimeIdle {
    param($Runtime)
    if ($Runtime.NoCsrfBridge) {
        $latest = Get-LatestBrainTranscript
        if (-not $latest) { return $true }
        $age = ((Get-Date) - $latest.LastWriteTime).TotalSeconds
        if ($age -ge 15) { return $true }
        try {
            $lastLine = Get-Content -LiteralPath $latest.FullName -Tail 1 -ErrorAction SilentlyContinue
            if ($lastLine) {
                $item = $lastLine | ConvertFrom-Json
                if ($item.type -eq 'PLANNER_RESPONSE' -and $item.status -eq 'DONE' -and (-not $item.tool_calls -or @($item.tool_calls).Count -eq 0)) {
                    return $true
                }
            }
        } catch { }
        return $false
    }
    $response = [AntigravityLocalRpc]::Post($Runtime.Port, $Runtime.Csrf, 'GetAllCascadeTrajectories') | ConvertFrom-Json
    # An empty proto map is omitted. An unexpected response must fail closed.
    if ($response.PSObject.Properties.Name -contains 'trajectorySummaries') {
        foreach ($summary in $response.trajectorySummaries.PSObject.Properties.Value) {
            if ($summary.status -ne 'CASCADE_RUN_STATUS_IDLE') { return $false }
        }
    } elseif (($response | ConvertTo-Json -Compress) -ne '{}') { return $false }
    return $true
}

function Get-RuntimeIdentity {
    $runtimes = @(Get-AntigravityRuntime)
    if (-not $runtimes.Count) { return $null }
    if ($runtimes.Count -ne 1) { throw 'Multiple desktop runtimes detected; rotation deferred.' }
    $emails = @($runtimes.Email | Select-Object -Unique)
    if ($emails.Count -ne 1) { throw 'Multiple IDE identities detected; rotation deferred.' }
    $idle = $true
    foreach ($runtime in $runtimes) { if (-not (Test-RuntimeIdle $runtime)) { $idle = $false } }
    [pscustomobject]@{ Email = $emails[0]; Idle = $idle; Runtimes = $runtimes }
}

function Restart-AntigravityRuntime {
    param($Runtime,[switch]$Force)
    # Revalidate PID identity and activity immediately before the scoped restart.
    $current = Get-CimInstance Win32_Process -Filter "ProcessId = $($Runtime.ProcessId)" -ErrorAction Stop
    if (-not $current -or $current.CreationDate -ne $Runtime.CreationDate -or
        $current.ParentProcessId -ne $Runtime.ParentProcessId -or $current.ExecutablePath -ne $Runtime.ExecutablePath) {
        throw 'Runtime changed during switch.'
    }
    if (-not $Force) {
        if (-not (Test-RuntimeIdle $Runtime)) { throw 'An agent became active; switch deferred.' }
        $windows = @()
        try { $windows = @(Get-RuntimeWindows $Runtime) } catch { $windows = @() }
        if (@($windows | Where-Object { -not $_.Safe }).Count) { throw 'An editor is active; switch deferred.' }
    }
    # Validated desktop versions supervise this child and reconnect their windows.
    Stop-Process -Id $Runtime.ProcessId -ErrorAction Stop
}

function Get-RuntimePages {
    param($Runtime)
    $portFile = Join-Path $env:APPDATA 'Antigravity\DevToolsActivePort'
    $debugPort = 0
    if (-not (Test-Path -LiteralPath $portFile) -or
        -not [int]::TryParse((Get-Content -LiteralPath $portFile -First 1), [ref]$debugPort)) { throw 'Debugger unavailable.' }
    $owner = @(Get-NetTCPConnection -LocalPort $debugPort -State Listen -ErrorAction Stop)
    if (-not ($owner | Where-Object { $_.OwningProcess -eq $Runtime.ParentProcessId -and $_.LocalAddress -eq '127.0.0.1' })) {
        throw 'Debugger is not owned by the IDE.'
    }
    $pages = @(Invoke-RestMethod "http://127.0.0.1:$debugPort/json/list" -TimeoutSec 5 -ErrorAction Stop |
        ForEach-Object { $_ } | Where-Object { $_.type -eq 'page' })
    if (-not $pages.Count) { throw 'No desktop window to preserve.' }
    foreach ($page in $pages) {
        $uri = [uri]$page.url
        if($uri.Scheme -eq 'data' -or $page.url -eq 'about:blank'){continue}
        if ($uri.Scheme -ne 'https' -or $uri.Host -ne '127.0.0.1' -or $uri.Port -ne $Runtime.Port) { throw 'Unrecognized IDE page.' }
        $ws = [uri]$page.webSocketDebuggerUrl
        if ($ws.Port -ne $debugPort) { throw 'Unexpected debugger endpoint.' }
        $page
    }
}

function Get-RuntimeSelectedModel {
    param($Runtime)
    $pages=@()
    try { $pages=@(Get-RuntimePages $Runtime) } catch { $pages=@() }
    if($pages.Count){
        $names=@()
        $modelExpression = @'
(() => {
  const triggers = Array.from(document.querySelectorAll('[data-testid="model-selector-trigger"]'))
    .filter(element => element.getClientRects().length > 0);
  if (triggers.length !== 1) return '';
  const trigger = triggers[0];
  const label = (trigger.innerText || '').trim().replace(/\s+/g, ' ');
  if (!/^(Gemini|Claude|GPT-OSS|Orchestrator)\b/.test(label) || label.length > 100) return '';
  if (trigger.getAttribute('aria-label') !== 'Select model, current: ' + label) return '';
  return label;
})()
'@
        foreach($page in $pages){
            try {
                $response=[AntigravityLocalRpc]::Cdp($page.webSocketDebuggerUrl,(@{id=1;method='Runtime.evaluate';params=@{expression=$modelExpression;returnByValue=$true}}|ConvertTo-Json -Depth 5 -Compress))|ConvertFrom-Json
                $name=[string]$response.result.result.value
                if($response.error -or $response.result.exceptionDetails -or -not $name -or $name.Length -gt 100){ $names=@(); break }
                $names+=$name
            } catch { $names=@(); break }
        }
        $unique=@($names|Select-Object -Unique)
        if($unique.Count -eq 1){return $unique[0]}
    }
    try {
        $brainPath = Join-Path $env:USERPROFILE ".gemini\antigravity\brain"
        if (Test-Path $brainPath) {
            $statusResp = [AntigravityLocalRpc]::Post($Runtime.Port, $Runtime.Csrf, 'GetUserStatus') | ConvertFrom-Json
            $modelMap = @{}
            if ($statusResp.userStatus.cascadeModelConfigData.clientModelConfigs) {
                foreach ($cfg in $statusResp.userStatus.cascadeModelConfigData.clientModelConfigs) {
                    if ($cfg.modelId -and $cfg.label) {
                        $modelMap[[string]$cfg.modelId] = ([string]$cfg.label).Trim()
                    }
                }
            }
            $trajResp = [AntigravityLocalRpc]::Post($Runtime.Port, $Runtime.Csrf, 'GetAllCascadeTrajectories') | ConvertFrom-Json
            $activeConvId = $null
            if ($trajResp.trajectorySummaries) {
                $candidates = @()
                foreach ($prop in $trajResp.trajectorySummaries.PSObject.Properties) {
                    $summary = $prop.Value
                    $candidates += [pscustomobject]@{
                        Id = $prop.Name
                        Status = [string]$summary.status
                        LastModified = [string]$summary.lastModifiedTime
                        LastInput = [string]$summary.lastUserInputTime
                    }
                }
                $sorted = $candidates | Sort-Object @{Expression={if($_.Status -eq 'CASCADE_RUN_STATUS_RUNNING'){1}else{0}}}, LastInput, LastModified -Descending
                if ($sorted.Count -gt 0) {
                    $activeConvId = $sorted[0].Id
                }
            }
            if ($activeConvId) {
                $tPath = Join-Path $brainPath "$activeConvId\.system_generated\logs\transcript.jsonl"
                if (Test-Path $tPath) {
                    $tail = Get-Content $tPath -Tail 20 -ErrorAction SilentlyContinue
                    for ($i = $tail.Count - 1; $i -ge 0; $i--) {
                        try {
                            $item = ConvertFrom-Json $tail[$i]
                            if ($item.model) {
                                $rawModel = [string]$item.model
                                if ($modelMap.ContainsKey($rawModel)) {
                                    return $modelMap[$rawModel]
                                }
                                return $rawModel
                            }
                        } catch {}
                    }
                }
            }
        }
    } catch { }
    if ($Runtime.NoCsrfBridge) {
        try {
            $latest = Get-LatestBrainTranscript
            if ($latest) {
                $tail = Get-Content -LiteralPath $latest.FullName -Tail 25 -ErrorAction SilentlyContinue
                for ($i = $tail.Count - 1; $i -ge 0; $i--) {
                    try {
                        $item = ConvertFrom-Json $tail[$i]
                        if ($item.model) { return (ConvertTo-ModelDisplayName ([string]$item.model)) }
                    } catch { }
                }
            }
        } catch { }
        return ''
    }
    try {
        $status = [AntigravityLocalRpc]::Post($Runtime.Port, $Runtime.Csrf, 'GetUserStatus') | ConvertFrom-Json
        $defId = [string]$status.userStatus.cascadeModelConfigData.defaultOverrideModelConfig.modelOrAlias.model
        if ($defId) {
            foreach ($cfg in $status.userStatus.cascadeModelConfigData.clientModelConfigs) {
                if ([string]$cfg.modelOrAlias.model -eq $defId -and $cfg.label) {
                    return ([string]$cfg.label).Trim()
                }
            }
        }
    } catch { }
    return ''
}

function Get-RuntimeWindows {
    param($Runtime)
    $pages=@(Get-RuntimePages $Runtime)
    if(-not $pages.Count){throw 'No desktop window to preserve.'}
    foreach($page in $pages){
        $uri=[uri]$page.url;$ws=[uri]$page.webSocketDebuggerUrl
        # Do not capture draft content. Only a boolean leaves the renderer.
        $expression = @'
(() => {
  const nonDraftTypes = new Set(['hidden', 'checkbox', 'radio', 'button', 'submit', 'reset', 'image', 'range', 'color']);
  const isDraftControl = element => !!element && (
    element.matches('textarea,input')
      ? !(element.matches('input') && nonDraftTypes.has(element.type))
      : element.isContentEditable === true);
  const activeElement = document.activeElement;
  if (document.hasFocus() && activeElement && (isDraftControl(activeElement) ||
    isDraftControl(activeElement.closest('[contenteditable]')))) return false;
  return !Array.from(document.querySelectorAll('textarea,input,[contenteditable]'))
    .filter(isDraftControl)
    .some(element => (element.value || element.textContent || '').trim().length > 0);
})()
'@
        $response = [AntigravityLocalRpc]::Cdp($ws.AbsoluteUri, (@{id=1;method='Runtime.evaluate';params=@{expression=$expression;returnByValue=$true}} | ConvertTo-Json -Depth 5 -Compress)) | ConvertFrom-Json
        [pscustomobject]@{ Id=$page.id; WebSocket=$ws.AbsoluteUri; PathAndQuery=$uri.PathAndQuery; Safe=($response.result.result.value -eq $true -and -not $response.error) }
    }
}

function Restore-RuntimeWindows {
    param($SavedWindows)
    $runtimes = @(Get-AntigravityRuntime)
    if ($runtimes.Count -ne 1) { throw 'New runtime unavailable.' }
    $current = @(Get-RuntimeWindows $runtimes[0])
    foreach ($saved in $SavedWindows) {
        $page = $current | Where-Object { $_.Id -eq $saved.Id } | Select-Object -First 1
        if (-not $page -or -not $page.Safe) { throw 'Window changed or user is editing; cannot restore navigation.' }
        $url = "https://127.0.0.1:$($runtimes[0].Port)$($saved.PathAndQuery)"
        $reply = [AntigravityLocalRpc]::Cdp($page.WebSocket, (@{id=1;method='Page.navigate';params=@{url=$url}} | ConvertTo-Json -Compress)) | ConvertFrom-Json
        if ($reply.error -or $reply.result.errorText) { throw 'Window restore failed.' }
    }
}

function Wait-AntigravityIdentity {
    param([string]$Email, [int]$TimeoutSeconds = 45, [int[]]$PreviousProcessIds = @())
    $prevPids = if ($PreviousProcessIds.Count) { $PreviousProcessIds } elseif ($script:PreviousRuntimePids) { @($script:PreviousRuntimePids) } else { @() }
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        Start-Sleep -Seconds 2
        try {
            $runtime = @(Get-AntigravityRuntime)
            if ($runtime.Count -and @($runtime | Where-Object { $_.Email -ne $Email }).Count -eq 0) {
                if (-not $prevPids.Count -or @($runtime | Where-Object { $_.ProcessId -in $prevPids }).Count -eq 0) {
                    return $true
                }
            }
        } catch { }
    } while ((Get-Date) -lt $deadline)
    return $false
}
