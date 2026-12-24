param([Parameter(Mandatory)][string]$Uri, [string]$PayloadJson='{}')
$ErrorActionPreference='Stop'
Add-Type -TypeDefinition @"
using System.Net.Security;
public static class TvCert { public static RemoteCertificateValidationCallback Any = (a,b,c,d) => true; }
"@
$cfg=Get-Content (Join-Path $PSScriptRoot 'lg-tv-key.json') -Raw | ConvertFrom-Json
$ws=[Net.WebSockets.ClientWebSocket]::new()
$ws.Options.RemoteCertificateValidationCallback=[TvCert]::Any
$cts=[Threading.CancellationTokenSource]::new(15000)
function Send-Tv($o){ $b=[Text.Encoding]::UTF8.GetBytes(($o|ConvertTo-Json -Depth 10 -Compress)); [void]$ws.SendAsync([ArraySegment[byte]]::new($b),'Text',$true,$cts.Token).GetAwaiter().GetResult() }
function Receive-Tv {
  $buf=[byte[]]::new(65536); $ms=[IO.MemoryStream]::new()
  do { $r=$ws.ReceiveAsync([ArraySegment[byte]]::new($buf),$cts.Token).GetAwaiter().GetResult(); $ms.Write($buf,0,$r.Count) } until($r.EndOfMessage)
  if($r.MessageType -eq 'Close'){ throw 'TV closed the connection' }
  [Text.Encoding]::UTF8.GetString($ms.ToArray()) | ConvertFrom-Json
}
try {
  [void]$ws.ConnectAsync([Uri]"wss://$($cfg.ip):3001/",$cts.Token).GetAwaiter().GetResult()
  Send-Tv @{type='register';id='reg';payload=@{'client-key'=$cfg.clientKey}}
  do { $m=Receive-Tv; if($m.type -eq 'error'){throw "Register: $($m.error)"}; if($m.payload.pairingType){throw 'TV is asking to pair again; saved key not accepted'} } until($m.type -eq 'registered')
  Send-Tv @{type='request';id='cmd';uri=$Uri;payload=($PayloadJson|ConvertFrom-Json)}
  do { $m=Receive-Tv } until($m.id -eq 'cmd')
  if($m.type -eq 'error'){throw "Command: $($m.error)"}
  $m.payload | ConvertTo-Json -Depth 10
} catch { "Failed: $($_.Exception.Message)"; exit 1 } finally { $ws.Dispose() }
