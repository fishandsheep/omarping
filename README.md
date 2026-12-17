# Omarping

An Omarchy shell bar widget plugin (`io.github.fishandsheep.omarping`) for viewing live ITTF/WTT table tennis world rankings directly from the status bar.

![Omarping preview](preview.png)

## Features

- **Minimal bar icon**: Displays a Nerd Font table-tennis glyph (`󰹨`) on the Omarchy bar with a markup-safe tooltip showing the current #1 player or pair.
- **All 5 senior categories**: Men's Singles (`MS`), Women's Singles (`WS`), Men's Doubles (`MD`), Women's Doubles (`WD`), and Mixed Doubles (`XD`), Top 100 each.
- **Hover preview & pinned profile drawer**: Hover over any row (320ms debounce) to preview the player or pair's official WTT headshot avatar (locally cached, bounded at 120 files), bilingual name, association, youth age category badge (`U19`/`U17`/`U15`), points gap to `#1` and the rank above, and cross-event combined rankings across all 5 categories. Click a row (or press `Enter`) to pin the profile drawer, use `j`/`k` to step through profiles while pinned, and press `Esc` to close it cleanly.
- **Cross-event favorites & bilingual/pinyin search**: Filter by Chinese or English name, pinyin initials (`wcq`, `sys`, `sdhk`, `lbl`), association code/name, or `#rank`. Press `p` to view all pinned favorites across all 5 categories at once.
- **Live theme & language switching**: Built with Omarchy's `KeyboardPanel`, `PanelKeyCatcher`, `Style`, `Color`, and `Translations` (`en` and `zh-CN`), automatically switching both UI strings and player names when Omarchy switches language.
- **Explicit opt-in auto-refresh**: Starts no background timers or network processes while idle; optionally toggle `Auto 6h` in the footer for periodic 6-hour refreshes.

## Installation

```bash
omarchy plugin add https://github.com/fishandsheep/omarping --enable
```

Or manage it visually via **Setup > Plugins** in the Omarchy menu.

## Removal

```bash
omarchy plugin remove io.github.fishandsheep.omarping
```

To also delete local cache, downloaded avatars, and pinned preferences:

```bash
rm -rf ~/.local/state/omarchy/omarping
```

## Dependencies & Network Access

- **Runtime dependencies**: `curl`, `python3`, `xdg-open`, and a Nerd Font (all included in a standard Omarchy installation). Runs entirely as your normal user without elevated privileges.
- **Network endpoints**: Fixed HTTPS requests to official WTT public static endpoints only:
  - `https://wtt-web-frontdoor-cthahjeqhbh6aqe3.a01.azurefd.net/ranking/SEN_SINGLES.json`
  - `https://wtt-web-frontdoor-cthahjeqhbh6aqe3.a01.azurefd.net/ranking/SEN_DOUBLES.json`
  - `https://photofiles.worldtabletennis.com/wtt-media/...` (on-demand player headshots cached locally under `~/.local/state/omarchy/omarping/avatars/`, capped at 640 KiB per image and 120 cached files with oldest-first eviction)
- **Local state**: Saved under `~/.local/state/omarchy/omarping/` (`state.json`, `cache.json`, `avatars/`). Does not modify any Omarchy system or user configuration files.

## Keyboard Shortcuts (when popup is open)

- `1`–`5` or `h`/`l` (`←`/`→`): Switch category (`MS`, `WS`, `MD`, `WD`, `XD`)
- `j`/`k` (`↓`/`↑`): Move selection cursor
- `Click` / `Enter`: Pin player/pair profile drawer
- `Space`: Pin or unpin highlighted player/pair to favorites
- `/`: Focus search filter (supports Chinese, English, pinyin initials, association, `#rank`)
- `p`: Toggle cross-event "My Pinned" view
- `?`: Toggle keyboard shortcuts reference bar
- `r`: Refresh rankings now
- `Esc`: Layered close (shortcuts help → profile drawer → search filter → popup)

## Development & Testing

```bash
# Run unit & UI-safety regression tests
node --test tests/rankings-model.test.mjs

# Validate plugin manifest and structure
omarchy plugin validate .

# Local validate + test + restart omarchy-shell to flush QML/JS cache
./scripts/dev-reload.sh
```

## License

Released under the [MIT License](LICENSE).
