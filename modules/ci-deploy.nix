# Lets CI ask for a deploy instead of waiting for the next
# nixos-upgrade.timer tick (see modules/auto-upgrade.nix). This is not a second
# deploy path: the unit still resolves `deploy-<host>` and applies that, and the
# timer keeps running as the fallback for when the host is offline or the
# trigger fails.
#
# Authentication is Tailscale SSH. The GitHub runner joins the tailnet as
# `tag:ci-deploy` and the tailnet policy (../opentofu-infra) allows that tag to
# log in as this account on `tag:homelab`. Nothing here grants key-based access:
# the account exists for one command, so there is no private key in GitHub
# secrets to leak.
{ pkgs, ... }:
{
  users.users.ci-deploy = {
    isNormalUser = true;
    description = "GitHub Actions deploy trigger (Tailscale SSH only)";
    # Tailscale SSH starts the account's login shell, so nologin would refuse
    # the session rather than the command.
    shell = pkgs.bashInteractive;
  };

  # Exactly one argv and no wildcards: extra or reordered arguments do not
  # match, so a compromised workflow cannot start, stop or mask anything else.
  # The path is the stable /run/current-system one because sudo canonicalises
  # the command before comparing it.
  security.sudo.extraRules = [
    {
      users = [ "ci-deploy" ];
      commands = [
        {
          command = "/run/current-system/sw/bin/systemctl start --no-block nixos-upgrade.service";
          options = [ "NOPASSWD" ];
        }
      ];
    }
  ];
}
