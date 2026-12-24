{ lib, ... }:

{
  # Cross, not emulated: native armv6l derivations hash differently and miss
  # every cache.
  nixpkgs.buildPlatform = "x86_64-linux";
  nixpkgs.hostPlatform = "armv6l-linux";

  # buildGoModule passes GOOS and GOARCH but not GOARM, so a cross build gets
  # Go's default of 7: instructions the ARM1176 lacks. See docs/build-notes.md.
  nixpkgs.overlays = [
    (final: prev: {
      tailscale = prev.tailscale.overrideAttrs (old: {
        env = (old.env or { }) // { GOARM = "6"; };
      });
    })
  ];

  networking.useNetworkd = true;
  networking.useDHCP = true;

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "prohibit-password";
    };
  };

  # 426 MB visible to Linux.
  zramSwap.enable = true;

  systemd.settings.Manager.RuntimeWatchdogSec = "1min";

  # The board cannot evaluate nixpkgs: closures arrive with
  # `nixos-rebuild --target-host` or `nix copy`, never built here.
  nix.settings = {
    experimental-features = [ "nix-command" "flakes" ];
    trusted-users = [ "root" "@wheel" ];
  };
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
  };

  # Its bcachefs-tools dependency does not cross-build for armv6l (io-uring).
  system.tools.nixos-generate-config.enable = false;

  documentation.enable = false;
  documentation.man.enable = false;

  time.timeZone = lib.mkDefault "UTC";

  system.stateVersion = "26.11";
}
