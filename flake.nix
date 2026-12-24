{
  description = "NixOS for the Raspberry Pi 1 (armv6l), cross-built from x86_64-linux";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    { self, nixpkgs, nixos-hardware }:
    {
      nixosModules.default = ./pi1.nix;

      # Builds with this flake's pinned nixpkgs. A binary cache can only serve
      # what was built from the same lock, so downstream flakes should call
      # this rather than nixpkgs.lib.nixosSystem with their own nixpkgs.
      lib.mkSystem =
        { modules ? [ ] }:
        nixpkgs.lib.nixosSystem {
          modules = [
            "${nixos-hardware}/raspberry-pi/1/sd-image.nix"
            self.nixosModules.default
          ] ++ modules;
        };

      nixosConfigurations.pi1 = self.lib.mkSystem {
        modules = [ { networking.hostName = "pi1"; } ];
      };

      packages.x86_64-linux = {
        sd-image = self.nixosConfigurations.pi1.config.system.build.sdImage;
        default = self.packages.x86_64-linux.sd-image;
      };
    };
}
