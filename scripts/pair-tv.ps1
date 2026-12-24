# -Signed sends the wider LG-signed request from signed-manifest.json (from Home Assistant's aiowebostv)
# The first time, give the TV's address: .\scripts\pair-tv.ps1 -Ip <address>. It is then saved in lg-tv-key.json.
param([switch]$Signed, [string]$Ip)
$ErrorActionPreference='Stop'
Add-Type -TypeDefinition @"
using System.Net.Security;
public static class TvCert { public static RemoteCertificateValidationCallback Any = (a,b,c,d) => true; }
"@
$keyFile = Join-Path $PSScriptRoot 'lg-tv-key.json'
$saved = if (Test-Path $keyFile) { Get-Content $keyFile -Raw | ConvertFrom-Json }
if (-not $Ip) { $Ip = $saved.ip }
if (-not $Ip) { "No TV address saved yet. Run: .\scripts\pair-tv.ps1 -Ip <your TV's address>"; exit 1 }
$ws=[Net.WebSockets.ClientWebSocket]::new()
$ws.Options.RemoteCertificateValidationCallback=[TvCert]::Any
$cts=[Threading.CancellationTokenSource]::new(95000)
try {
  $ws.ConnectAsync([Uri]"wss://${ip}:3001/",$cts.Token).GetAwaiter().GetResult()
  "Connected"
  $payload=@{ forcePairing=$false; pairingType='PROMPT'; manifest=@{ manifestVersion=1; appVersion='1.0'; permissions=@('LAUNCH','CONTROL_AUDIO','CONTROL_POWER','CONTROL_INPUT_TV','CONTROL_INPUT_MEDIA_PLAYBACK','READ_INSTALLED_APPS','READ_INPUT_DEVICE_LIST','READ_RUNNING_APPS','WRITE_NOTIFICATION_TOAST','CONTROL_MOUSE_AND_KEYBOARD','CONTROL_INPUT_TEXT','CONTROL_INPUT_JOYSTICK','READ_TV_CHANNEL_LIST','READ_CURRENT_CHANNEL','READ_SETTINGS','WRITE_SETTINGS','READ_UPDATE_INFO','READ_NETWORK_STATE','CONTROL_TV_SCREEN') } }
  if($Signed){ $payload=Get-Content (Join-Path $PSScriptRoot 'signed-manifest.json') -Raw | ConvertFrom-Json -AsHashtable }
  $json=@{type='register';id='register_0';payload=$payload} | ConvertTo-Json -Depth 10 -Compress
  $ws.SendAsync([ArraySegment[byte]]::new([Text.Encoding]::UTF8.GetBytes($json)),'Text',$true,$cts.Token).GetAwaiter().GetResult()
  $buf=[byte[]]::new(65536)
  while($true){
    $text=''
    do { $r=$ws.ReceiveAsync([ArraySegment[byte]]::new($buf),$cts.Token).GetAwaiter().GetResult(); $text+=[Text.Encoding]::UTF8.GetString($buf,0,$r.Count) } until($r.EndOfMessage)
    if($r.MessageType -eq 'Close'){ "TV closed the connection: $($ws.CloseStatusDescription)"; exit 1 }
    $m=$text | ConvertFrom-Json
    if($m.type -eq 'registered'){
      $mac=(Get-NetNeighbor -IPAddress $Ip -ErrorAction SilentlyContinue | Select-Object -First 1).LinkLayerAddress
      if (-not $mac -and $saved.ip -eq $Ip) { $mac=$saved.mac }
      # This TV becomes the current one; the others that the app saved are kept.
      $all=@($saved | Where-Object ip | Select-Object name,ip,mac,clientKey) + @($saved.others | Where-Object ip)
      $same={ $_.ip -eq $Ip -or ($mac -and $_.mac -eq $mac) }
      [ordered]@{name=($all | Where-Object $same | Select-Object -First 1).name;ip=$Ip;mac=$mac;clientKey=$m.payload.'client-key';others=@($all | Where-Object { -not (& $same) })} | ConvertTo-Json | Set-Content $keyFile
      "PAIRED; key saved"; exit 0
    } elseif($m.type -eq 'error'){ "TV error: $($m.error)"; exit 1 }
    else { "TV response: type=$($m.type) pairingType=$($m.payload.pairingType)" }
  }
} catch { "Failed: $($_.Exception.Message)"; exit 1 } finally { $ws.Dispose() }
