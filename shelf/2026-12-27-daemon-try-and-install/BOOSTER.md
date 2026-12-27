---
when: mac-queue's daemon has to be tried out, or installed, while agents use the live one
---

- A restart harms the clients: those waiting exit 2, the holders' locks are forgotten
- To try: `try.sh <repo> <name>` — a copy built in `/tmp/<name>/`, apart from the live one, its icon hidden
  - `/tmp/<name>/<name> daemon &`, the client the same binary: `/tmp/<name>/<name> status`
  - Its icon wanted: the `item.isVisible = false` line out of its `main.swift`, built again, copied to `<name>` again
  - Still shared with the live one: the clipboard, restored once its `clipboard` lock is released
  - After: the daemon killed, `rm -rf /tmp/<name>; defaults delete <name>; defaults delete <name>-suite`
- Never a trial binary named `mac-queue`
  - `isVisible = false` is kept in the defaults of the process's name: the live icon gone too, from its next start
  - Seen: `defaults read mac-queue` — `"NSStatusItem VisibleCC Item-0" = 0`
- To install: `install-idle.sh <repo> [<seconds>]` — `install.sh`, held after its build till no lock is held or waited for
  - Given up after `<seconds>`, 600 by default: exit 1, the live one untouched
