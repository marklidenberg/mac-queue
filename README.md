# mac-queue

Locks on a Mac, each a FIFO queue, so agents and the user never collide.

## Installation

```bash
git clone https://github.com/marklidenberg/mac-queue && cd mac-queue
./install.sh  # ~/.local/bin/mac-queue, its daemon a LaunchAgent
```

## Usage

```bash
mac-queue <lock>[,<lock>...] --who <name> -- <command>  # the locks held together while the command runs
mac-queue status
```

- `--who`: a display name, required
- Exit code: the command's
- The holder killed: its locks released, the command stopped

## Locks

```text
screen      auto: agents' after 30 min idle
clipboard   auto: agents' after 30 min idle; the user's clipboard restored after
sound       auto: agents' except during calls
mic         auto: agents' except during calls
user        the user's attention, one ask at a time
phone       the iPhone
watch       the Apple Watch
system      system settings
heavy       half the cores, as slots
<any>       a named lock: port:3000, repo:wise
```

## Modes

Each lock's mode, in the menu bar:

```text
A   auto: screen, clipboard, sound, mic
✦   agents'
👤  the user's: agents wait
```

- At the Mac: screen, clipboard the user's; sound, mic auto
- Away: all four agents'

## Development

```bash
swift test
```

## License

MIT License

## Author

Mark Lidenberg [marklidenberg@gmail.com](mailto:marklidenberg@gmail.com)
