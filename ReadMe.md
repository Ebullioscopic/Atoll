<p align="center">
  <img src=".github/assets/atoll-logo.png" alt="Atoll" width="112">
</p>

<h1 align="center">Atoll</h1>

<p align="center">The notch, made useful.</p>

<p align="center">
  <a href="https://github.com/Ebullioscopic/Atoll/releases/latest"><img src="https://img.shields.io/github/v/release/Ebullioscopic/Atoll?style=flat-square&label=release&color=1f2937" alt="Latest release"></a>
  <a href="https://github.com/Ebullioscopic/Atoll/releases"><img src="https://img.shields.io/github/downloads/Ebullioscopic/Atoll/total?style=flat-square&color=1f2937" alt="Downloads"></a>
  <a href="https://discord.gg/PaqFkRTDF8"><img src="https://img.shields.io/badge/discord-join-1f2937?style=flat-square" alt="Discord"></a>
  <a href="https://github.com/sponsors/Ebullioscopic"><img src="https://img.shields.io/badge/sponsor-Ebullioscopic-1f2937?style=flat-square" alt="Sponsor"></a>
</p>

<p align="center">
  <img src=".github/assets/readme/hero.png" alt="Atoll's expanded notch showing the media player" width="900">
</p>

Atoll turns the MacBook notch into a quiet, native surface for media, live activities, timers, and system HUDs. It stays out of the way until you reach for it.

<table>
  <tr>
    <td width="50%"><img src=".github/assets/readme/live-activity.png" alt="Timer live activity in the closed notch"><p align="center"><sub>Live activities, right in the closed notch</sub></p></td>
    <td width="50%"><img src=".github/assets/readme/timer.png" alt="Timer tab with presets"><p align="center"><sub>Timers and presets, one hover away</sub></p></td>
  </tr>
  <tr>
    <td width="50%"><img src=".github/assets/readme/settings.png" alt="Atoll Settings window"><p align="center"><sub>Settings for every surface</sub></p></td>
    <td width="50%"><img src=".github/assets/readme/onboarding.png" alt="Atoll welcome screen"><p align="center"><sub>A guided first launch</sub></p></td>
  </tr>
</table>

## Install

Download the latest DMG from [Releases](https://github.com/Ebullioscopic/Atoll/releases/latest), drag Atoll to Applications, and grant the permissions it asks for. Updates arrive in-app.

## Requirements

macOS 14.6 or later. Designed for MacBooks with a notch; external displays are supported.

## Build from source

```sh
git clone https://github.com/Ebullioscopic/Atoll.git && cd Atoll
open DynamicIsland.xcodeproj   # Xcode 16 or later
# Select the DynamicIsland scheme and run
```

## Extensions

- [AtollExtensionKit](https://github.com/Ebullioscopic/AtollExtensionKit): Swift package for building Atoll extensions.
- [AtollRPC](https://github.com/Ebullioscopic/AtollRPC): Swift SDK for live activities, lock screen widgets, and notch experiences over JSON-RPC.
- [atoll-js](https://github.com/Ebullioscopic/atoll-js): the same, for JavaScript and TypeScript.

## Contributing

Issues and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md) and the [Code of Conduct](CODE_OF_CONDUCT.md), or say hello on [Discord](https://discord.gg/PaqFkRTDF8).

## License

GPL-3.0. See [LICENSE](LICENSE), [NOTICE](NOTICE), and [TRADEMARKS](TRADEMARKS). Atoll is not affiliated with Apple.

## Credits

Atoll is built on [boring.notch](https://github.com/TheBoredTeam/boring.notch) (GPL-3.0), which provided the original media player, AirDrop, shelf, and calendar foundations. Thank you to [TheBoredTeam](https://github.com/TheBoredTeam) for their support.

Also with thanks to
[Stats](https://github.com/exelban/stats) (CPU temperature, frequency, and per-core metrics),
[SkyLightWindow](https://github.com/Lakr233/SkyLightWindow) (lock screen windows),
[rtaudio](https://github.com/ZephyrCodesStuff/rtaudio) (music visualizer),
[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (terminal tab),
[DynamicNotch](https://github.com/jackson-storm/DynamicNotch) (battery HUDs),
[OpenUsage](https://github.com/robinebers/openusage) (LLM usage tracking),
[OpenRouter](https://openrouter.ai) (model pricing),
[Open-Meteo](https://open-meteo.com) (weather),
Wick (lock screen timer design),
[Alcove](https://tryalcove.com) (inspiration for Minimalistic Mode and lock screen widgets),
and the Fingerprint Scan animation by Eddy Gann via LottieFiles.

<p align="center">
  <a href="https://github.com/Ebullioscopic/Atoll/graphs/contributors"><img src="https://contrib.rocks/image?repo=Ebullioscopic/Atoll" alt="Contributors"></a>
</p>

<p align="center">
  <sub>Backed by the iOS Development Centre, SRM Institute of Science and Technology, Chennai, powered by Apple and Infosys.<br>
  <a href="https://www.buymeacoffee.com/kryoscopic">Buy me a coffee</a>. Your support helps fund teaching children software development.</sub>
</p>
