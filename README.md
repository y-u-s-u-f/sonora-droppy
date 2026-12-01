# Sonora

Control the Sonora music app from Droppy's shelf: the cover, the track, the
playhead and the synced lyric line sit beside the notch, and a panel holds the
queue, the full lyrics, search and the rest of Sonora's controls. It needs
[Sonora](https://github.com/sonorahq/sonora) running on the same Mac.

A Droplet for [Droppy](https://getdroppy.app), built with
[DroppyKit](https://getdroppy.app/docs/droppykit).

## What it does

- **Now playing on the shelf.** The cover, title, artist and where the music
  comes from, a playhead you can click or drag to seek, and previous, play or
  pause and next. Alone on the shelf it adds two controls you pick (like,
  shuffle, repeat, mute, queue or lyrics); beside other widgets it keeps to the
  transport.
- **The synced lyric line.** The line playing now replaces the source line
  under the artist while the track has synced lyrics.
- **A panel beside the notch.** Queue, Lyrics, Search and More, from the
  widget's options button or a shortcut:
  - Queue: what plays next. Play a track now, move it next, remove it or
    clear the queue (Droppy asks first).
  - Lyrics: every line, following the song. Click a line to play from it.
  - Search: songs, albums, artists or playlists from Sonora's current
    provider. Play a result now, next or at the end of the queue.
  - More: volume and mute, shuffle and repeat, switching between the
    providers you signed in to, and listen-together sessions (host, join with
    a code, copy the code, leave).
- **The options button.** Like, shuffle, repeat, add the track to one of your
  playlists, switch provider, open Sonora, open this page.
- **Optional extras, all off until you switch them on:** a live activity
  beside the notch, a line on the lock screen and a tile in Droppy's Command
  Center. Short notch confirmations for likes, shuffle, repeat and queue
  changes are on, and switch off on this droplet's page.
- **Shortcuts.** Play or pause, next track, like, and the panel. None has
  keys until you pick them on Droppy's Shortcuts page.
- **Links.** `droppy://droplet/sonora/toggle` (also `play`, `pause`, `next`,
  `prev`, `like`, `shuffle`, `repeat`, `queue`, `lyrics`, `providers`, and
  `search?q=words`) for Shortcuts, scripts and other apps.
- **Tools for AI assistants.** Droppy's MCP server offers what is playing,
  playback control, the queue, search and providers to an assistant you
  connect to Droppy.

## How to use it

1. Install and open Sonora.
2. Open the shelf, press the grid button and pick Sonora.
3. Open the options button on the widget for the queue, lyrics and search.

## Settings

- **Sonora:** whether the droplet reaches Sonora, with a button to open it.
- **Left control, Right control:** the two controls beside play and pause when
  the widget is alone.
- **Lyric line:** shows the synced line playing now under the artist.
- **Provider:** names the service that plays the track.
- **Live activity, Action HUDs, Lock screen, Command Center:** where else
  Sonora shows up.
- **Keyboard shortcuts:** opens Droppy's Shortcuts page to pick the keys.

## Privacy

The droplet talks to the Sonora app on this Mac through Sonora's own local
socket, and stores only the settings above, in Droppy's preferences. Nothing
is sent anywhere by the droplet except requests for the cover art Sonora
names, which go to the provider that hosts it.

- `network-client`: Sonora's local socket and the cover art.
- `expanded-surface`: the panel with the queue, lyrics, search and more.
- `hud`: the confirmations after an action you took.
- `global-shortcuts`: the shortcuts you assign.
- `menu-bar`: the Command Center tile, when switched on.
- `lock-screen`: the lock screen line, when switched on.
- `shelf-write`: lets the panel's search field take your typing.
- `clipboard-write`: copies a session code or a link when you ask.

## Credits

Sonora is made by its contributors at
[sonorahq/sonora](https://github.com/sonorahq/sonora). This droplet speaks the
protocol Sonora documents for its command line and contains none of its code.

## License

MIT. See [LICENSE](LICENSE).
