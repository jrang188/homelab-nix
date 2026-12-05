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

      # The old name is gone: this host's nixos-upgrade.timer now requests
      # #liberty-prime, so no compatibility alias is needed.

      checks.${system} = {
        secrets-decrypt = import ./tests/vm/secrets-decrypt.nix { inherit pkgs sops-nix disko; };

        observability = import ./tests/vm/observability.nix { inherit pkgs sops-nix disko; };

        pocket-id-sso = import ./tests/vm/pocket-id-sso.nix { inherit pkgs sops-nix disko; };

        # `alloy validate` on the store-path config exposed by the module.
        # The NixOS alloy module has no checkConfig of its own (see the
        # comment in modules/observability/default.nix).
        alloy-config = pkgs.runCommand "alloy-config-validate"
          { nativeBuildInputs = [ pkgs.grafana-alloy ]; }
          ''
            alloy validate ${self.nixosConfigurations.liberty-prime.config.homelab.observability.alloyConfigFile}
            touch $out
          '';
      };
    };
}
