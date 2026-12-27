# mac-queue

Locks on a Mac, each a FIFO queue, so agents and the user never collide.

## Installation

```bash
git clone https://github.com/marklidenberg/mac-queue && cd mac-queue
./install.sh  # ~/.local/bin/mac-queue, its daemon a LaunchAgent
```

## Usage

```bash
mac-queue <lock>[=<amount>][,<lock>[=<amount>]...] --who <name> -- <command>  # the locks held together while the command runs
mac-queue capacity <lock> <amount>                                            # a lock shared by amount: how much there is
mac-queue status
```

- `--who`: a display name, required
- `=<amount>`: how much of the lock is taken, any positive number, 1 by default
- Exit code: the command's; `75` once revoked
- The holder killed: its locks released, the command stopped

## Locks

```text
screen            auto: agents' after 30 min idle
clipboard         auto: agents' after 30 min idle; the user's clipboard restored after
sound             auto: agents' except during calls
mic               auto: agents' except during calls
network-heavy     auto: agents' after 30 min idle; 60 — the line's Mbit/s
user-contact      the user's attention, one ask at a time
phone             the iPhone
watch             the Apple Watch
system-settings   System Settings, one agent changing them at a time
compute-heavy     the cores
<any>             a named lock: port:3000, repo:wise
```

## Amounts

- A lock: a capacity, continuous, 1 unless set — `mac-queue capacity`, or its `used/capacity` clicked in the menu
- A request: the amount it needs of each lock, granted once all of them are free at once — `compute-heavy=0.5`
- On trust: mac-queue counts the amounts, never limits what a holder uses
- FIFO: one waiting at the head blocks those behind it on its locks, though some is free
- No deadlock: a request's locks granted all at once, released all at once
  - Nested, under a hold already — `MAC_QUEUE_HOLDS` in the command's env: run as is where it holds them all, else refused

## Revoke

A lock closed while held — set to Me, At the Mac, the user back in Auto:

```text
the command's process group   SIGTERM
30 s later, still running     SIGKILL       never expected
mac-queue                     exits 75      the lock taken back: ask again
```

The holder: stop cleanly on SIGTERM, keep what is done, then ask again in a loop:

```bash
while true; do
  mac-queue network-heavy=30 --who fetch -- curl -C - -o file.part "$url"
  [ $? -eq 75 ] || break  # 75: revoked — wait for the lock again
done
```

```python
while subprocess.run(["mac-queue", "network-heavy=30", "--who", "fetch", "--", *command]).returncode == 75:
    pass  # revoked — wait for the lock again
```

## Menu bar

```text
💻 ~2
   └─ the requests waiting, averaged
```

## Modes

Each lock's mode, in the menu bar:

```text
A   auto: screen, clipboard, sound, mic, network-heavy
✦   agents'
👤  the user's: agents wait, its holders revoked
```

- At the Mac: screen, clipboard, network-heavy the user's; sound, mic auto
- Away: all five agents'

## Development

```bash
swift test
```

## License

MIT License

## Author

Mark Lidenberg [marklidenberg@gmail.com](mailto:marklidenberg@gmail.com)
