{
  description = "homelab-nix: NixOS host configurations for the homelab";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    { self, nixpkgs, disko, sops-nix }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
    in
    {
      nixosConfigurations.liberty-prime = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          disko.nixosModules.disko
          sops-nix.nixosModules.sops
          ./hosts/liberty-prime/configuration.nix
        ];
      };

      # Compatibility shim for one release: the host's own
      # nixos-upgrade.timer may still request github:...#k3s-agent-hml until
      # it has switched to the new name. Drop once liberty-prime has been
      # rebuilt and its timer re-armed.
      nixosConfigurations.k3s-agent-hml = self.nixosConfigurations.liberty-prime;

      checks.${system} = {
        secrets-decrypt = import ./tests/vm/secrets-decrypt.nix { inherit pkgs sops-nix disko; };
      };
    };
}
