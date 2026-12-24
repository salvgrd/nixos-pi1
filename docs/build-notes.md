# Build notes

What it took to get a current NixOS onto a Raspberry Pi 1, and what broke on
the way. Measured on 2026-12-24 with `nixos-26.11` (`a70507a`) and
nixos-hardware `aad6797`, on a Raspberry Pi Model B+ Rev 1.2.

## Why this is harder than any other Pi

The Pi 1 and Zero (BCM2835, ARM1176JZF-S) are **armv6l**. Every other current
Pi is armv7 or aarch64, which Hydra builds and cache.nixos.org serves. For
armv6l there is nothing to substitute, so almost the whole system has to be
built.

The board cannot build it. It has one 700 MHz core and 426 MB of usable RAM,
not enough to evaluate nixpkgs. Everything is cross-compiled on an x86_64
machine and copied over.

## The SD image

nixpkgs' own `installer/sd-card/sd-image-raspberrypi.nix` no longer evaluates.
It uses `linux_rpi1`, which was removed ("linux-rpi series has been removed").

nixos-hardware has had a `raspberry-pi/1` module since 2026-10-19. It supplies
the vendor kernel (`linuxPackagesFor` on its own `kernel.nix` with
`rpiVersion = 1`), the firmware, `config.txt` handling, U-Boot and an adapted
`sd-image.nix`. That `sd-image.nix` is not exported as a flake output; import
it by path, as `flake.nix` does.

The boot chain on the card: GPU firmware (`bootcode.bin`, `start.elf`) reads
`config.txt`, which loads `u-boot.bin`; U-Boot reads `extlinux.conf` from the
root partition. `extlinux.conf` has no `FDT` line, so the device tree is the
one the firmware picked (`bcm2708-rpi-b-plus.dtb`).

## Cross, not emulated

Set both platforms:

```nix
nixpkgs.buildPlatform = "x86_64-linux";
nixpkgs.hostPlatform = "armv6l-linux";
```

A native armv6l build under binfmt/QEMU produces different derivation hashes.
It is also much slower, and it cannot share a binary cache with cross builds.
Cross builds can use cache.nixos.org for the x86_64 side, including the
armv6l cross gcc and binutils.

## Cost of a build

| | |
|---|---|
| Derivations to build | 454 |
| Wall time, cold, both images | 1 h 54 min (i7-7700K, 4C/8T, 16 GB, `--keep-going`) |
| Fetched from cache.nixos.org | 884 paths, 2.2 GiB |
| System closure | 926 MiB |
| SD image | 393 MiB (zstd), 2.4 GB raw |

The long builds were the vendor kernel and an armv6l **musl** cross toolchain
(gcc 16.2.0, built twice: `nolibc` stage, then full).

The musl toolchain is there because NixOS builds its setuid wrappers (`sudo`,
`su`, `mount`, `passwd` and the rest, from `security.wrappers`) with
`pkgsStatic`. Every NixOS system needs them, and cache.nixos.org has no
armv6l musl toolchain. The toolchain is a build-time dependency only, so it
does not show up in the runtime closure. To avoid rebuilding it after a lock
bump, a cache needs the build-time paths too:

```bash
nix-store -qR --include-outputs "$(nix path-info --derivation .#sd-image)" | grep -E 'armv6l|musleabihf'
```

**Churn.** On nixos-unstable, none of about 330 armv6l derivations survived
either of two bumps a few weeks apart. Any change to glibc, gcc or stdenv
invalidates the whole tree. This flake pins a stable branch for that reason;
the lock is the contract with any binary cache.

## Failure: bcachefs-tools does not cross-build

```
bcachefs-tools-armv6l-unknown-linux-gnueabihf> error: The prebuilt `sys.rs` may not be compatible with your target,
bcachefs-tools-armv6l-unknown-linux-gnueabihf> error: could not compile `io-uring` (lib) due to 1 previous error
```

The Rust `io-uring` crate ships prebuilt bindings that do not cover 32-bit
ARM. It is not pulled in by `boot.supportedFilesystems` (that was only
`ext4` and `vfat`) but by **`nixos-generate-config`**, which references
`bcachefs-tools` unless it is marked broken. A board that never installs or
configures itself has no use for that tool:

```nix
system.tools.nixos-generate-config.enable = false;
```

The failure costs a full build: nix fails it at the very end, after 1 h 54 min.
`--keep-going` meant everything else was built and stayed in the store, so the
rebuild after the fix took minutes.

## Failure: Go binaries are built for ARMv7

The most dangerous issue, because the build succeeds. Tailscale's `tailscaled`
came out of the cross build as:

```console
$ go version -m .tailscaled-wrapped | grep GOARM
	build	GOARM=7
```

An ARMv7 binary on an ARM1176 dies with "illegal instruction", typically at
first start, on the device, where it is hardest to debug.

The platform itself is right:

```console
$ nix eval --json .#nixosConfigurations.pi1.pkgs.stdenv.hostPlatform.go
{"GOARCH":"arm","GOARM":"6","GOOS":"linux"}
```

But `pkgs/build-support/go/module.nix` passes only
`inherit (stdenv.hostPlatform.go) GOOS GOARCH;` into the build, not `GOARM`.
The x86_64 Go toolchain then falls back to its own default of GOARM=7.
(`pkgs/development/compilers/go/generic.nix` does inherit `GOARM`, but that
only applies when Go itself is built *for* ARM.)

`pi1.nix` works around it for Tailscale with an overlay:

```nix
tailscale = prev.tailscale.overrideAttrs (old: {
  env = (old.env or { }) // { GOARM = "6"; };
});
```

**Known gap:** libcap's `captree` is also Go and also GOARM=7. It is built by
libcap's Makefile, not `buildGoModule`, and overriding libcap rebuilds most of
the system. Nothing runs `captree`, so it is left as is. Any Go package you add
on top needs the same override. The real fix belongs in nixpkgs:
`buildGoModule` should pass `GOARM` from `hostPlatform.go`.

Find every Go binary in a closure and check it:

```bash
for p in $(nix-store -qR ./result); do
  for f in $p/bin/* $p/bin/.*-wrapped; do
    [ -f "$f" ] && go version -m "$f" 2>/dev/null | grep -H --label="$f" GOARM
  done
done
```

## Checking the whole closure for ARMv7

Because the Go problem built cleanly, every ELF file in the closure was checked
for its `Tag_CPU_arch`:

```bash
for p in $(nix-store -qR ./result); do
  find $p -type f \( -path '*/bin/*' -o -name '*.so*' \)
done | while read f; do readelf -A "$f" 2>/dev/null | sed -n 's/.*Tag_CPU_arch: //p' | head -1; done | sort | uniq -c
```

Result: 1694 `v6KZ` (with `Tag_FP_arch: VFPv2`, correct for the BCM2835),
one `v7` and two `v8`:

- `libatomic.so` from gcc
- `libgcrypt.so`
- `libaws-checksums.so`

All three carry optimised code paths that they choose at runtime from the
CPU's feature bits, so the tag shows the highest instruction set present, not
what runs. Raspberry Pi OS ships the same libraries the same way.

## First boot

On a Model B+ Rev 1.2, from a 16 GB card:

- DHCP lease after about 75 s; SSH accepting after about 2 min, because host
  keys are generated on first boot.
- The root partition grows to the card on first boot.
- No failed units. About 65 MB of RAM used at idle.
- No battery-backed clock: the clock is wrong until `systemd-timesyncd`
  syncs. TLS (for example a Tailscale login) fails until then.

Deploy later changes from the build machine:

```bash
nixos-rebuild switch --flake .#<host> --target-host root@<pi>
```

## Tailscale throughput

Measured with iperf3 over 100 Mbit Ethernet, the other end an x86_64 host on
the same LAN:

| Path | Pi sends | Pi receives |
|------|----------|-------------|
| Plain TCP, no tunnel | 52 Mbit/s | 56 Mbit/s |
| Through Tailscale | 4.7 Mbit/s | 3.1 Mbit/s |

The tunnel is CPU-bound, with 0% idle throughout. WireGuard runs in Go
userspace (wireguard-go), and Go has no assembly ChaCha20-Poly1305 for 32-bit
ARM. The Ethernet controller hangs off the USB bus, so every packet also costs
USB interrupts (`hi` and `si` together were about 20% of CPU).

As an exit node, the Pi encrypts everything it forwards, so about 4–5 Mbit/s
is the ceiling: enough for SD video, not reliably for HD. Any aarch64 board is
in a different class.

Tailscale 1.106.x works on this board. An earlier failure with 1.106
(`wg: Received invalid initiation message` on every handshake) was caused by a
control server older than headscale 0.29.8, not by the armv6 build. See
[tailscale#22842](https://github.com/tailscale/tailscale/issues/22842).
