<#
Everyday controls for the LG TV. Examples:
  .\scripts\tv.ps1 status          .\scripts\tv.ps1 message "Dinner!"
  .\scripts\tv.ps1 volume 15       .\scripts\tv.ps1 mute | unmute | volup | voldown
  .\scripts\tv.ps1 inputs          .\scripts\tv.ps1 input HDMI_2
  .\scripts\tv.ps1 apps            .\scripts\tv.ps1 open youtube
  .\scripts\tv.ps1 play | pause | stop
  .\scripts\tv.ps1 off | on
#>
param(
  [Parameter(Mandatory,Position=0)]
  [ValidateSet('status','message','volume','volup','voldown','mute','unmute','inputs','input','apps','open','play','pause','stop','off','on')]
  [string]$Action,
  [Parameter(Position=1)][string]$Value
)
$ErrorActionPreference='Stop'

function Invoke-Tv([string]$Uri,[hashtable]$Payload=@{}) {
  $out = & "$PSScriptRoot\tv-command.ps1" -Uri "ssap://$Uri" -PayloadJson ($Payload | ConvertTo-Json -Compress) | Out-String
  if ($out.StartsWith('Failed:')) { throw $out.Trim() }
  $r = $out | ConvertFrom-Json
  if ($r.returnValue -eq $false) { throw "TV refused: $($r.errorText)" }
  $r
}
function Assert-Value([string]$Example) { if (-not $Value) { throw "This needs a value, for example: tv.ps1 $Action $Example" } }
function Get-Apps { (Invoke-Tv 'com.webos.applicationManager/listLaunchPoints').launchPoints | Sort-Object title }

try {
  switch ($Action) {
    'status' {
      $v = Invoke-Tv 'audio/getVolume'
      $s = if ($v.volumeStatus) { $v.volumeStatus } else { $v }
      $level = $s.volume
      $muted = if ($null -ne $s.muteStatus) { $s.muteStatus } else { $s.muted }
      $app = (Invoke-Tv 'com.webos.applicationManager/getForegroundAppInfo').appId
      [pscustomobject]@{ App=$app; Volume=$level; Muted=$muted } | Format-List
    }
    'message' { Assert-Value '"Hello"'; [void](Invoke-Tv 'system.notifications/createToast' @{message=$Value}); 'Message sent' }
    'volume'  {
      $n = 0
      if (-not [int]::TryParse($Value,[ref]$n) -or $n -lt 0 -or $n -gt 100) { throw 'Volume must be a number from 0 to 100' }
      [void](Invoke-Tv 'audio/setVolume' @{volume=$n}); "Volume set to $n"
    }
    'volup'   { [void](Invoke-Tv 'audio/volumeUp'); 'Volume up' }
    'voldown' { [void](Invoke-Tv 'audio/volumeDown'); 'Volume down' }
    'mute'    { [void](Invoke-Tv 'audio/setMute' @{mute=$true}); 'Muted' }
    'unmute'  { [void](Invoke-Tv 'audio/setMute' @{mute=$false}); 'Unmuted' }
    'inputs'  { (Invoke-Tv 'tv/getExternalInputList').devices | Select-Object id,label,connected | Format-Table -AutoSize }
    'input'   { Assert-Value 'HDMI_2'; [void](Invoke-Tv 'tv/switchInput' @{inputId=$Value}); "Switched to $Value" }
    'apps'    { Get-Apps | Select-Object title,id | Format-Table -AutoSize }
    'open'    {
      Assert-Value 'youtube'
      $apps = @(Get-Apps)
      $hit = @($apps | Where-Object { $_.title -eq $Value -or $_.id -eq $Value })
      if (-not $hit) { $hit = @($apps | Where-Object { $_.title.Contains($Value,[StringComparison]::OrdinalIgnoreCase) }) }
      if (-not $hit) { throw "No app matches '$Value'. Run: tv.ps1 apps" }
      if ($hit.Count -gt 1) { throw "Several apps match: $($hit.title -join ', '). Use the full name." }
      [void](Invoke-Tv 'system.launcher/launch' @{id=$hit[0].id}); "Opened $($hit[0].title)"
    }
    'play'    { [void](Invoke-Tv 'media.controls/play'); 'Play sent' }
    'pause'   { [void](Invoke-Tv 'media.controls/pause'); 'Pause sent' }
    'stop'    { [void](Invoke-Tv 'media.controls/stop'); 'Stop sent' }
    'off'     { [void](Invoke-Tv 'system/turnOff'); 'Turning off' }
    'on'      {
      $cfg = Get-Content "$PSScriptRoot\lg-tv-key.json" -Raw | ConvertFrom-Json
      if (-not $cfg.mac) { throw 'No MAC address saved in lg-tv-key.json' }
      $mac = [byte[]]($cfg.mac -split '[-:]' | ForEach-Object { [Convert]::ToByte($_,16) })
      $packet = [byte[]](,[byte]255 * 6 + $mac * 16)
      $broadcast = $cfg.ip -replace '\.\d+$','.255'   # assumes a /24 home network
      $udp = [Net.Sockets.UdpClient]::new(); $udp.EnableBroadcast = $true
      1..3 | ForEach-Object { [void]$udp.Send($packet,$packet.Length,$broadcast,9) }
      $udp.Dispose(); 'Wake signal sent (the TV must allow being turned on over the network)'
    }
  }
} catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
