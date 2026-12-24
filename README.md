# nixos-pi1

NixOS for the **Raspberry Pi 1** (BCM2835, armv6l), cross-compiled from
x86_64-linux. The Zero and Zero W use the same SoC and should work, but have
not been tested.

Nobody upstream builds armv6l NixOS, so a minimal system means compiling about
450 derivations, nearly two hours on a desktop CPU. And the board cannot do it
itself. This flake is a working, pinned base for these boards. The plan is to
publish it with a **binary cache** that holds exactly what this lock builds, so
the expensive part is built once instead of by every user.

> [!note] Status
> Boots and runs on a Model B+ Rev 1.2, tested as a Tailscale exit node. The
> binary cache is not public yet. Until then, expect the full build.

## What you get

- `nixosModules.default` (`pi1.nix`): the cross-build platform, systemd-networkd
  with DHCP, OpenSSH (keys only), zram swap, the hardware watchdog, and fixes
  for what does not cross-build (see [docs/build-notes.md](docs/build-notes.md))
- `lib.mkSystem { modules = [ … ]; }`: a `nixosSystem` on **this flake's pinned
  nixpkgs**, with nixos-hardware's `raspberry-pi/1` SD image module
- `nixosConfigurations.pi1` / `packages.x86_64-linux.sd-image`: the base alone,
  hostname `pi1`, no users

Hardware support (vendor kernel, firmware, `config.txt`, U-Boot) comes from
[nixos-hardware](https://github.com/NixOS/nixos-hardware/tree/master/raspberry-pi/1).

## Use it

```nix
{
  inputs.nixos-pi1.url = "github:salvgrd/nixos-pi1";

  outputs = { nixos-pi1, ... }: {
    nixosConfigurations.mypi = nixos-pi1.lib.mkSystem {
      modules = [
        {
          networking.hostName = "mypi";
          users.users.root.openssh.authorizedKeys.keys = [ "ssh-ed25519 AAAA…" ];
        }
      ];
    };
  };
}
```

Use `lib.mkSystem`, not `nixpkgs.lib.nixosSystem` with your own nixpkgs. A cache
hit needs the identical derivation, which means this lock. Do not let
`nixos-pi1`'s `nixpkgs` follow yours.

Build and flash:

```bash
nix build .#nixosConfigurations.mypi.config.system.build.sdImage
lsblk -o NAME,SIZE,TRAN,MODEL      # find the card; check it twice
zstdcat result/sd-image/*.img.zst | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
```

First boot takes a few minutes: SSH host keys are generated and the root
partition grows to the card. After that, deploy from the build machine:

```bash
nixos-rebuild switch --flake .#mypi --target-host root@mypi
```

## Requirements

- An **x86_64-linux** build machine. The configuration is cross-compiled; the
  Pi never evaluates nixpkgs, and 426 MB of RAM could not.
- Several GB of free store space for the build.

## Caveats

- **Go packages need `GOARM=6` by hand.** nixpkgs' `buildGoModule` drops it in
  cross builds, and the result is ARMv7 code that will not run. Tailscale is
  fixed here; anything else you add is not. Details and a check script in
  [docs/build-notes.md](docs/build-notes.md#failure-go-binaries-are-built-for-armv7).
- **Throughput.** Tailscale tops out at about 4–5 Mbit/s on this CPU.
- **Stable only.** On unstable, almost every armv6l derivation changes on every
  bump, so a cache would never hit. The lock moves only when a cache has the new
  closure.

## Roadmap

- [ ] Public binary cache for every locked revision, runtime and build-time
      paths (the musl toolchain behind the setuid wrappers)
- [ ] CI that builds on lock bumps and pushes to the cache
- [ ] Report the `GOARM` gap in `buildGoModule` upstream

## License

MIT
