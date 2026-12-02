# Sonora

Control the Sonora music app with Droppy's own media player. The Music widget,
the Floating Liquid Player, the Lock Screen Expanded Stage, Lyrics and the
Companion app treat Sonora like a built-in player. It needs
[Sonora](https://github.com/sonorahq/sonora) running on the same Mac.

A Droplet for [Droppy](https://getdroppy.app), built with
[DroppyKit](https://getdroppy.app/docs/droppykit).

## What it does

- **Like, shuffle and repeat.** Droppy's buttons show Sonora's state and change
  it in Sonora. Repeat cycles off, all and one.
- **Playing Next.** Sonora's upcoming queue, up to 25 tracks with their covers.
  Jump to a track or move it up next. While another device steers playback,
  the queue is shown but cannot be edited.
- **Lyrics.** Sonora's synced lyrics for the track playing now. When Sonora has
  none, Droppy looks them up on LRCLIB as it does for any player.
- **Direct playback controls.** Play, pause, skip and seek go straight to
  Sonora over its socket. Switch this off and Droppy sends them through macOS
  media controls instead.
- **Sharp covers.** YouTube Music covers are asked for at a higher resolution
  than the thumbnail Sonora reports.

## How to use it

1. Install and open Sonora.
2. Play something. Droppy's media player picks Sonora up like any other player.

## Settings

- **Connection:** whether the droplet reaches Sonora, with a button to open it,
  and the provider playing now.
- **Sonora lyrics:** uses Sonora's lyrics before LRCLIB.
- **Suggested tracks in queue:** shows Sonora's autoplay suggestions in
  Playing Next.
- **Direct playback controls:** sends play, skip and seek over Sonora's socket
  instead of macOS media controls.

## Privacy

The droplet talks to the Sonora app on this Mac through Sonora's own local
socket, and stores only the settings above, in Droppy's preferences. It sends
nothing anywhere itself. Droppy loads the cover art Sonora names from the
provider that hosts it.

- `network-client`: Sonora's local socket.
- `media-read`: Sonora's queue and lyrics in Droppy's media player.
- `media-transport`: Droppy's like, shuffle, repeat, queue and playback
  controls acting on Sonora.

## Credits

Sonora is made by its contributors at
[sonorahq/sonora](https://github.com/sonorahq/sonora). This droplet speaks the
protocol Sonora documents for its command line and contains none of its code.

## License

MIT. See [LICENSE](LICENSE).
