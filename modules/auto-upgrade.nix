{ config, lib, ... }:
let
  repo = "jrang188/homelab-nix";
  host = config.networking.hostName;
  branch = "deploy-${host}";
  flake = "github:${repo}";
in
{
  system.autoUpgrade = {
    enable = true;
    flake = "${flake}/${branch}#${host}";
    upgrade = false;
    # The native service may call both `boot` and `switch`. Pin both to the
    # same revision so a newly published commit cannot bypass the reboot check.
    flags = lib.mkForce [
      ''--flake "${flake}/$revision#${host}"''
      "--no-update-lock-file"
    ];
    operation = "switch";
    dates = "*:0/15";
    persistent = true;
    allowReboot = true;
    rebootWindow = {
      lower = "03:00";
      upper = "05:00";
    };
  };

  systemd.services.nixos-upgrade = {
    serviceConfig = {
      RuntimeDirectory = "nixos-upgrade";
      RuntimeDirectoryPreserve = "yes";
    };
    script = lib.mkMerge [
      (lib.mkBefore ''
        ref=$(git ls-remote --exit-code "https://github.com/${repo}.git" "refs/heads/${branch}")
        read -r revision _ <<< "$ref"
        current=$(readlink -f /run/current-system)
        if [[ -f "$RUNTIME_DIRECTORY/applied" && "$(cat "$RUNTIME_DIRECTORY/applied")" == "$revision $current" ]]; then
          exit 0
        fi
        echo "Deploying ${branch} at $revision"
      '')
      (lib.mkAfter ''
        # A staged reboot is not an applied deployment. Keep checking for it.
        current=$(readlink -f /run/current-system)
        if [[ "$current" == "$(readlink -f /nix/var/nix/profiles/system)" ]]; then
          echo "$revision $current" > "$RUNTIME_DIRECTORY/applied"
        fi
      '')
    ];
  };
}
