# Don't Show Sidebar with Menu Bar, for Dia

You use [Dia](https://www.diabrowser.com) in full screen with the sidebar hidden. You move the pointer to the top of the screen to check the time, and macOS slides the menu bar down. Dia's sidebar slides out with it.

This is a small tweak for [DiaTweaks](https://github.com/JaceThings/DiaTweaks) that stops that. The menu bar still shows, but the sidebar stays hidden. Pointing at the **left edge** still opens the sidebar, exactly as before.

It adds one switch, **Don't Show Sidebar with Menu Bar**, under **Dia → Settings → Patches → Sidebar & Tab Bar**. Turning it off brings Dia's own behaviour back at once, without a relaunch.

## What you need

- A Mac with Apple silicon (M1 or later). The tweak changes arm64 code, so it doesn't run on Intel Macs.
- [DiaTweaks](https://github.com/JaceThings/DiaTweaks). This is a DiaTweaks *local tweak*: DiaTweaks compiles it, loads it into Dia, and rebuilds it after Dia and DiaTweaks updates.
- Apple's command line developer tools, so DiaTweaks can compile it: `xcode-select --install`.

## Install

### In Dia's Settings

1. Download [`NoSidebarOnMenuBar.m`](https://raw.githubusercontent.com/KussymYerke/dia-no-sidebar-on-menu-bar/main/NoSidebarOnMenuBar.m) (right-click → Save Link As…).
2. In Dia, open **Settings → Patches → App → Local Tweaks** and click **Add Tweak…**, then choose the file.
3. Quit Dia (⌘Q) and open it again.
4. Turn on **Don't Show Sidebar with Menu Bar** under **Sidebar & Tab Bar**.

### In Terminal

```sh
curl -fsSL -o ~/Downloads/NoSidebarOnMenuBar.m https://raw.githubusercontent.com/KussymYerke/dia-no-sidebar-on-menu-bar/main/NoSidebarOnMenuBar.m
diatweaks local add ~/Downloads/NoSidebarOnMenuBar.m
diatweaks enable noSidebarOnMenuBar
```

Then quit Dia and open it again.

## Turn it off or remove it

- **Turn it off:** switch off **Don't Show Sidebar with Menu Bar** in Settings, or run `diatweaks disable noSidebarOnMenuBar`. The change is immediate.
- **Remove it:** `diatweaks local remove NoSidebarOnMenuBar`, or remove it in **Settings → Patches → App → Local Tweaks**.

## How it works

In full screen, macOS reveals the menu bar when the pointer reaches the top of the screen. Dia then calls a method on its window controller, `Window.WindowController`, that takes a *tab surface visibility lock*. It keeps that lock in the controller's `fullscreenMenuBarTabSurfaceVisibilityLockToken` ivar. While any such lock is held, Dia shows the sidebar, or the tab bar if your tabs are at the top, even when it is hidden.

The method starts like this (Dia 1.62.2):

```asm
adrp x8, …                 ; where the ivar's offset is stored
ldr  x21, [x8, #…]
ldr  x20, [x20, x21]       ; the lock held now, if any
tbz  w0, #0, release       ; menu bar hidden → let go of the lock
cbnz x20, done             ; menu bar shown → take the lock, unless already held
mov  w0, #1
mov  w1, #0
```

The tweak changes one instruction. It replaces `tbz w0, #0, release` with `b release`, so the menu bar never takes the lock, and a lock it already holds is released. Showing the sidebar when the pointer reaches the left edge is separate code, and the tweak doesn't touch it. Turning the tweak off puts the original instruction back.

### Finding the right place

The tweak only patches if both of these are true:

- The seven instructions above occur exactly once in Dia.
- The ivar offset they load is the one the Objective-C runtime reports for `fullscreenMenuBarTabSurfaceVisibilityLockToken`.

If a Dia update changes that code, the tweak changes nothing. It stays off and shows as unavailable in Settings, and Dia works as usual.

## Check it against your Dia

`tests/check.sh` compiles the tweak's search code into a small program and runs it on the Dia binary on your Mac, without launching Dia. It checks five things:

- the code appears exactly once;
- the new instruction branches to the same place as the old one;
- the ivar it loads is `fullscreenMenuBarTabSurfaceVisibilityLockToken`, which it reads from Dia's own Objective-C metadata;
- that ivar belongs to `Window.WindowController`, the class the tweak checks when Dia launches;
- the code isn't found again once it's patched.

```sh
tests/check.sh                     # DiaTweaks' untouched copy of Dia, else /Applications/Dia.app
tests/check.sh /path/to/Dia.app
```

## Tested with

- Dia 1.62.2 (93918) on macOS 15.1, Apple silicon
- DiaTweaks at commit `d643fd6`

If a newer Dia breaks it, please open an issue and include the output of `tests/check.sh`.

## License

MIT. See [LICENSE](LICENSE).

This project isn't affiliated with The Browser Company or with DiaTweaks.
