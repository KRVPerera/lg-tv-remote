<a name="readme-top"></a>

[![Odin][odin-shield]][odin-url]
[![raylib][raylib-shield]][raylib-url]
[![PowerShell][powershell-shield]][powershell-url]
![Windows][windows-shield]
[![MIT License][license-shield]][license-url]

<br />
<div align="center">
  <a href="https://github.com/KRVPerera/lg-tv-remote">
    <img src="images/tv-remote.png" alt="The TV Remote window, connected to a TV that is on" width="260">
  </a>
  <h3 align="center">LG TV Remote</h3>

  <p align="center">
    A small Windows remote for LG webOS TVs
    <br />
    <a href="#getting-started"><strong>Get started »</strong></a>
    <br />
    <br />
    <a href="https://github.com/KRVPerera/lg-tv-remote/issues">Report Bug</a>
    ·
    <a href="https://github.com/KRVPerera/lg-tv-remote/issues">Request Feature</a>
  </p>
</div>

<!-- TABLE OF CONTENTS -->
<details>
  <summary>Table of Contents</summary>
  <ol>
    <li>
      <a href="#about-the-project">About The Project</a>
      <ul>
        <li><a href="#features">Features</a></li>
        <li><a href="#high-level-architecture">High Level Architecture</a></li>
        <li><a href="#security">Security</a></li>
        <li><a href="#built-with">Built With</a></li>
      </ul>
    </li>
    <li>
      <a href="#getting-started">Getting Started</a>
      <ul>
        <li><a href="#prerequisites">Prerequisites</a></li>
        <li><a href="#installation">Installation</a></li>
      </ul>
    </li>
    <li>
      <a href="#usage">Usage</a>
      <ul>
        <li><a href="#keyboard-shortcuts">Keyboard shortcuts</a></li>
        <li><a href="#from-a-terminal">From a terminal</a></li>
      </ul>
    </li>
    <li><a href="#project-layout">Project Layout</a></li>
    <li><a href="#license">License</a></li>
    <li><a href="#acknowledgments">Acknowledgments</a></li>
  </ol>
</details>

## About The Project

A remote control for the TV that lives on the laptop. It talks to the TV directly over the home network.
The same controls also work from a terminal through PowerShell scripts.

### Features

- **Finds your TV** on the home network and pairs with it
- **Several TVs:** name them and switch between them from the main screen
- **Power** button that switches between On and Off
- The TV's name and whether it is on, in the window and in the title bar
- Arrows, OK, Back and Home
- Volume and mute, with the current level
- Play, pause and stop
- HDMI 1 to 4
- Shortcuts for YouTube, Netflix, Plex, Disney+, HBO Max and Prime Video
- Typing into a search box on the TV from the laptop's keyboard

<div align="center">
  <img src="images/tv-menu.png" alt="The TV menu, with two saved TVs and the Find my TV button" width="260">
</div>

<p align="right">(<a href="#readme-top">back to top</a>)</p>

### High Level Architecture

```mermaid
flowchart LR
    app["TV Remote app<br/>(Odin + raylib)"]
    scripts["PowerShell scripts"]
    settings[("lg-tv-key.json")]
    tv["LG webOS TV"]

    settings --> app
    settings --> scripts
    app -- "Find: SSDP search" --> tv
    app -- "Commands: secure WebSocket, port 3001" --> tv
    app -- "Turn on: Wake-on-LAN, UDP port 9" --> tv
    scripts -- "The same two ways" --> tv
```

- **Find my TV** asks the network which LG TVs are there. If the router gives a saved TV a new address,
  this also finds it again.
- Commands use the TV's own **SSAP** messages over a secure WebSocket.
- Arrows, OK, Back and Home travel over a second connection that the TV hands out.
- A TV that is off can't take commands, so the On button sends a **Wake-on-LAN** signal instead.
- The app talks to the TV on a background thread, so the window never freezes.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

### Security

- The addresses and pairing keys of your TVs are kept in `scripts/lg-tv-key.json`, never in the code.
- Git ignores that file. **Keep it private:** the key lets a device on your network control the TV.
- The connection is encrypted, but the TV's certificate is not checked. Use this on a network you trust.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

### Built With

* [![Odin][Odin]][odin-url]
* [![raylib][raylib]][raylib-url]
* [![PowerShell][PowerShell-badge]][powershell-url]

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Getting Started

### Prerequisites

- Windows, and an LG webOS TV on the same network
- [PowerShell 7](https://github.com/PowerShell/PowerShell)
- [Odin](https://odin-lang.org/docs/install/)
- Visual Studio's C++ tools (the Windows SDK is not needed)

To turn the TV on from the app, the TV must allow being turned on over the network.

### Installation

1. Get the code

   ```powershell
   git clone https://github.com/KRVPerera/lg-tv-remote.git
   cd lg-tv-remote
   ```

2. Build the app. Add `-Odin <folder>` if Odin isn't in `D:\Odin`

   ```powershell
   .\remote\build.ps1
   ```

3. Run it

   ```powershell
   .\remote\bin\tv-remote.exe
   ```

4. With the TV on, click **Find my TV**, then **Pair**, and accept the message on the TV.
   If your TV isn't found, type its address instead.

The TVs are saved in `scripts/lg-tv-key.json`.
[`lg-tv-key.example.json`](scripts/lg-tv-key.example.json) shows what the file looks like.
To pair without the app, run `.\scripts\pair-tv.ps1 -Ip <your TV's address>`.
<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Usage

The top of the window shows which TV you are using and what it is doing. Click it to switch, rename, remove or add TVs.

| Icon | Status | Power button |
|---|---|---|
| 🟢 | Connected - TV on | **Off** (click again on "Sure?") |
| ⚪ | Not connected - TV off | **On** |
| ⚪ | TV off or not reachable | **On** |
| 🟠 | Turning on... | **...** |
| 🔴 | Needs pairing: click here | **...** |

### Keyboard shortcuts

These work when you are not typing in the text box.

| Key | Button |
|---|---|
| Arrow keys | Arrows |
| Enter | OK |
| Backspace or Esc | Back |
| Home | Home |

### From a terminal

The scripts control the TV that is selected in the app.

```powershell
.\scripts\tv.ps1 status
.\scripts\tv.ps1 volume 15
.\scripts\tv.ps1 open youtube
.\scripts\tv.ps1 message "Dinner!"
```

<details>
<summary>All commands</summary>

| Command | What it does |
|---|---|
| `status` | Shows the open app, volume and mute |
| `on`, `off` | Turns the TV on or off |
| `volume 15`, `volup`, `voldown` | Sets or changes the volume |
| `mute`, `unmute` | Mutes or unmutes |
| `play`, `pause`, `stop` | Controls playback |
| `inputs`, `input HDMI_2` | Lists inputs, or switches to one |
| `apps`, `open youtube` | Lists apps, or opens one |
| `message "Hello"` | Shows a message on the TV |

</details>

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Project Layout

| Path | What it is |
|---|---|
| [`remote/main.odin`](remote/main.odin) | The window and its buttons |
| [`remote/menu.odin`](remote/menu.odin) | The TV menu |
| [`remote/tv.odin`](remote/tv.odin) | The connection to the TV |
| [`remote/find.odin`](remote/find.odin) | Finds TVs and pairs with them |
| [`remote/tvs.odin`](remote/tvs.odin) | The saved TVs |
| [`remote/build.ps1`](remote/build.ps1) | Builds the app |
| [`scripts/tv.ps1`](scripts/tv.ps1) | Everyday controls from a terminal |
| [`scripts/pair-tv.ps1`](scripts/pair-tv.ps1) | Pairs with the TV |
| [`scripts/tv-command.ps1`](scripts/tv-command.ps1) | Sends a single command to the TV |

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## License

Distributed under the MIT License. See [`LICENSE`](LICENSE) for more information.

The pairing request in [`scripts/signed-manifest.json`](scripts/signed-manifest.json) comes from
[aiowebostv](https://github.com/home-assistant-libs/aiowebostv), which uses the Apache License 2.0.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Acknowledgments

- [aiowebostv](https://github.com/home-assistant-libs/aiowebostv), the source of the signed pairing request
- [Best README Template](https://github.com/othneildrew/Best-README-Template)

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- MARKDOWN LINKS & IMAGES -->

[odin-shield]: https://img.shields.io/badge/Odin-language-3882D2?style=plastic
[raylib-shield]: https://img.shields.io/badge/raylib-graphics-black?style=plastic
[powershell-shield]: https://img.shields.io/badge/PowerShell-7-5391FE?style=plastic
[windows-shield]: https://img.shields.io/badge/platform-Windows-0078D4?style=plastic
[license-shield]: https://img.shields.io/badge/license-MIT-green?style=plastic
[license-url]: LICENSE

[Odin]: https://img.shields.io/badge/Odin-3882D2?style=for-the-badge
[odin-url]: https://odin-lang.org
[raylib]: https://img.shields.io/badge/raylib-black?style=for-the-badge
[raylib-url]: https://www.raylib.com
[PowerShell-badge]: https://img.shields.io/badge/PowerShell-5391FE?style=for-the-badge
[powershell-url]: https://github.com/PowerShell/PowerShell
