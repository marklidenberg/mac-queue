---
when: mac-queue's daemon has to be tried out, or installed, while agents use the live one
---

- A restart harms the clients: those waiting exit 2, the holders' locks are forgotten
- To try: a copy of the repo in `/tmp`, in its `main.swift`
  - `socketPath` and the `UserDefaults` suite renamed — else it takes the live socket
  - `item.isVisible = false`
- To install: `./install.sh` with a `swift` wrapper first in `PATH`
  - It builds, then polls `mac-queue status` till every line ends `held by —  waiting —`
  - Given up: `exit 1`, `set -e` stops before the binary is touched
