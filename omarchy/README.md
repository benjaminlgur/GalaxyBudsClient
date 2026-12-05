# Galaxy Buds for the Omarchy bar

An [Omarchy](https://omarchy.org) shell plugin that puts Galaxy Buds controls in the top bar. The earbuds icon appears only while a pair you registered in GalaxyBudsClient is connected over Bluetooth. Clicking it opens a keyboard-driven panel with:

- battery for each bud and the case, and whether each bud is in your ear, out, or in the case
- noise control: the modes your model supports (Off, Ambient, Adaptive, ANC)
- the ambient sound level, while Ambient is on
- a way to start GalaxyBudsClient when it isn't running, or to reconnect it when it can't reach your buds

The buds only take noise-control changes while at least one is in your ear, so the panel greys those controls out otherwise.

## How it works

Only one program can talk to the buds at a time, so the plugin doesn't talk to them itself. GalaxyBudsClient keeps running in the background, and the plugin reads and changes the buds through the app's D-Bus interface (`me.timschneeberger.GalaxyBudsClient`). It needs a build of this fork's `omarchy` branch. Release 5.2.1 lacks the noise-control methods and the `SupportedNoiseControlModes` property.

## Install

1. Build the app and put it on your PATH (needs the .NET SDK version pinned in `global.json`):

   ```bash
   dotnet publish -f net11.0 -r linux-x64 -c Release -o out \
     -p:PublishSingleFile=true --self-contained true GalaxyBudsClient/GalaxyBudsClient.csproj
   install -Dm755 out/GalaxyBudsClient ~/.local/bin/galaxybudsclient
   ```

   If the AUR package `galaxybudsclient-bin` is installed, remove it, since `/usr/bin` comes before `~/.local/bin` on Omarchy's PATH.

2. Pair and register your buds in GalaxyBudsClient once. The plugin reads the registered addresses from `~/.local/share/GalaxyBudsClient/settings.json`.

3. Link the plugin and put it on the bar:

   ```bash
   ln -s "$PWD/omarchy/benjaminlgur.galaxybuds" ~/.config/omarchy/plugins/benjaminlgur.galaxybuds
   omarchy restart shell
   omarchy bar put benjaminlgur.galaxybuds --section right
   ```

   After pulling changes to the plugin, run `omarchy restart shell` again. A symlinked plugin isn't hot-reloaded.

4. Optional: start GalaxyBudsClient with the session, so the controls are ready when the buds connect. In `~/.config/hypr/autostart.lua`:

   ```lua
   o.launch_on_start("galaxybudsclient /StartMinimized")
   ```

If GalaxyBudsClient lives somewhere else, set the plugin's `command` setting to its path in the widget's entry in `~/.config/omarchy/shell.json`.

## Keys

Open the panel from anywhere with a keybinding, for example in `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + ALT + B", "Galaxy Buds", "omarchy-shell benjaminlgur.galaxybuds toggle")
```

| Key | Does |
| --- | --- |
| j / k, ↓ / ↑ | move between rows |
| h / l, ← / → | previous / next noise mode; lower / raise the ambient level |
| Enter, Space | activate the row (cycle mode, Connect, Open); starts the app when it isn't running |
| 1–9 | pick a noise mode directly |
| o | open GalaxyBudsClient |
| r | refresh |
| Tab | move to the next bar panel |
| Esc | close |

Left-click the bar icon to open the panel; right-click opens the full GalaxyBudsClient window.
