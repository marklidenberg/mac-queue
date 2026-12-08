> Read [[skill://marklidenberg/wise/flow]] before editing this file

# What

The menu's ⓘ buttons open a popover with their info, on click — now a bare tooltip, no action.

# Plan

- wise-plan
- [ ] @mac-queue-info-popover
  - [ ] - 🔨 popover
    - [ ] - ⓘ a toggle, its popover the tip
    - [ ] - The popover closed with the menu, or a rebuild
    - [ ] - Checked, merged, installed

# Open Questions

# Reflection Inbox

# Research

- `Sources/mac-queue/main.swift` `row(…)`: ⓘ an `NSButton`, `target: nil, action: nil`, its text a `toolTip` alone
  - A tooltip in a tracked menu: shown late or never
