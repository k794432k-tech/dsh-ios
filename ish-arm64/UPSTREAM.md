# Upstream

This directory is a vendored copy of https://github.com/OpenMinis/ish-arm64
(branch `master`, commit `8a61cd5d`, the emulator MinisApp ships), itself a
fork of https://github.com/ish-app/ish.

`deps/libarchive` and `deps/libapps` were git submodules upstream and are
vendored here as plain directories (`fc6563f5130d8a7ee1fc27c0e55baef35119f26c`
and `b8cacae35e5b11d64bb736a053921c16ca7faf9e`).

DSH-specific changes kept on top of upstream:
- `DSH_APP`: no iosfs mounts, no /dev/clipboard or /dev/location (gated by the
  capability registry instead); terminal links limited to http/https/mailto
- `ContainerURL()` falls back to the app container without an app group
- `ISHShellExecutor` returns shell-style exit codes and drains pipes after exit
- VDSO build requires a working lld (no silent stub)
- fatal guest signals are written to the kernel log (`DSHCRASH`, see dmesg)
- Simplified Chinese UI strings in the settings screens
