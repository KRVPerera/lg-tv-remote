# LG TV Remote

A small Windows remote for LG webOS TVs, written in [Odin](https://odin-lang.org) with raylib,
plus PowerShell scripts that do the same from a terminal.

## Set up

You need PowerShell 7, Odin, and Visual Studio's C++ tools.

1. Pair with your TV while it is on, and accept the message on its screen:

   ```powershell
   .\scripts\pair-tv.ps1 -Ip <your TV's address>
   ```

   This saves the TV's details in `scripts/lg-tv-key.json`. Git ignores that file: keep it private.
   `scripts/lg-tv-key.example.json` shows what it looks like.

2. Build the app (add `-Odin <folder>` if Odin isn't in `D:\Odin`):

   ```powershell
   .\remote\build.ps1
   ```

3. Run `remote\bin\tv-remote.exe`.

To turn the TV on from the app, the TV must allow being turned on over the network.

## From a terminal

```powershell
.\scripts\tv.ps1 status
.\scripts\tv.ps1 volume 15
.\scripts\tv.ps1 open youtube
```

The top of `scripts/tv.ps1` lists every command.
