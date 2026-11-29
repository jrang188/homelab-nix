{ config, ... }:
{
  # The flake lives in a public GitHub repo, so the unattended rebuild
  # fetches it anonymously: no token in nix.conf, nothing to rotate. An
  # earlier revision kept an access-tokens fragment in /run/secrets while
  # the repo was private; older commits and docs may still mention it.
  system.autoUpgrade = {
    enable = true;
    flake = "github:jrang188/homelab-nix#${config.networking.hostName}";
    operation = "switch";
    dates = "Sun *-*-* 03:00:00";
    randomizedDelaySec = "30min";
    persistent = true;
    allowReboot = true;
  };
}
