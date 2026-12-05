{ lib, pkgs, ... }:
{
  imports = [
    ./disko.nix
    ./hardware-configuration.nix
    ../../modules/secrets.nix
    ../../modules/tailscale.nix
    ../../modules/tailscale-serve.nix
    ../../modules/observability
    ../../modules/postgres.nix
    ../../modules/miniflux.nix
    ../../modules/paperless.nix
    ../../modules/pocket-id.nix
    ../../modules/glance.nix
    ../../modules/karakeep.nix
    ../../modules/auto-upgrade.nix
  ];

  homelab = {
    tailnet.domain = "tail8255cc.ts.net";
    miniflux = {
      enable = true;
      baseUrl = "https://miniflux.tail8255cc.ts.net";
    };
    paperless.enable = true;
    pocketId.enable = true;
    glance.enable = true;
    karakeep = {
      enable = true;
      disableSignups = true;
    };

  };

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking = {
    hostName = "liberty-prime";
    useDHCP = lib.mkDefault true;
    firewall.enable = true;
  };

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = "prohibit-password";
    };
  };

  # Fallback access outside Tailscale SSH (services.tailscale's --ssh flag,
  # see ../../modules/tailscale.nix), and for nixos-anywhere on a reinstall.
  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGy4mAWMh9Ts5qlE2ollxo4CtHGKdtSQ91z6xcXRUcj5"
  ];

  environment.systemPackages = [
    pkgs.git
    pkgs.curl
    pkgs.jq
  ];

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  time.timeZone = "America/Vancouver";

  system.stateVersion = "25.05";
}
