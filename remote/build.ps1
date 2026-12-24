<#
Builds the TV remote:  .\remote\build.ps1
Needs Odin and Visual Studio's C++ tools. It does NOT need the Windows SDK:
the link files the SDK would provide are generated from Windows' own DLLs.
#>
param([string]$Odin = 'D:\Odin')
$ErrorActionPreference = 'Stop'

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw 'Visual Studio C++ tools not found' }
$vc = (Get-ChildItem "$vs\VC\Tools\MSVC" -Directory | Sort-Object { [version]$_.Name } | Select-Object -Last 1).FullName
$tools = "$vc\bin\Hostx64\x64"

# Folder shaped like the Windows SDK, so Odin accepts it
$sdk = "$PSScriptRoot\winlibs"; $ver = '10.0.0.0'
$um = "$sdk\Lib\$ver\um\x64"
New-Item -ItemType Directory -Force $um, "$sdk\Lib\$ver\ucrt\x64", "$sdk\bin\$ver\x64", "$PSScriptRoot\bin" | Out-Null
$dlls = 'kernel32','user32','gdi32','shell32','winmm','winhttp','ntdll','advapi32','bcrypt','ole32','userenv','dbghelp','ws2_32','shlwapi','iphlpapi'
$dlls | Where-Object { -not (Test-Path "$um\$_.lib") } | ForEach-Object -ThrottleLimit 4 -Parallel {
  $names = & "$using:tools\dumpbin.exe" /nologo /exports "$env:WINDIR\System32\$_.dll" | ForEach-Object {
    if ($_ -match '^\s+\d+\s+[0-9A-F]+\s+(?:[0-9A-F]{8}\s+)?([A-Za-z_?@][^\s]*)') { $Matches[1] }
  }
  @("LIBRARY $_.dll", 'EXPORTS') + $names | Set-Content "$using:um\$_.def"
  & "$using:tools\lib.exe" /nologo "/def:$using:um\$_.def" /machine:x64 "/out:$using:um\$_.lib" 2>&1 | Out-Null
}
if (-not (Test-Path "$um\synchronization.lib")) {
  'LIBRARY api-ms-win-core-synch-l1-2-0.dll','EXPORTS','WaitOnAddress','WakeByAddressSingle','WakeByAddressAll' | Set-Content "$um\synchronization.def"
  & "$tools\lib.exe" /nologo "/def:$um\synchronization.def" /machine:x64 "/out:$um\synchronization.lib" 2>&1 | Out-Null
}

# These only affect this build, not the rest of the computer
$saved = @{}
$vars = @{
  WindowsSdkDir = "$sdk\"; WindowsSDKVersion = "$ver\"; WindowsSDKLibVersion = "$ver\"
  WindowsSdkBinPath = "$sdk\bin\"; WindowsSdkVerBinPath = "$sdk\bin\$ver\"; VCToolsInstallDir = "$vc\"
}
foreach ($k in $vars.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); Set-Item "env:$k" $vars[$k] }
try {
  & "$Odin\odin.exe" build $PSScriptRoot -no-crt -no-thread-local -define:RAYLIB_SHARED=true -o:speed `
    -subsystem:windows "-out:$PSScriptRoot\bin\tv-remote.exe"
  if ($LASTEXITCODE -ne 0) { throw 'Odin build failed' }
} finally {
  foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
}
Copy-Item "$Odin\vendor\raylib\windows\raylib.dll" "$PSScriptRoot\bin" -Force
"Built $PSScriptRoot\bin\tv-remote.exe"
