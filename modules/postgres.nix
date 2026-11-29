{ pkgs, ... }:
{
  # One shared PostgreSQL for every app. Each app module adds its own
  # database and role (`createDatabaseLocally` / `ensureDatabases`), so
  # there is no second server to run, back up or upgrade.
  #
  # Pin the major version on purpose: nixpkgs bumps its default major every
  # so often, and an unpinned bump arriving via autoUpgrade would need a
  # manual pg_upgrade. Bumping this line is a deliberate, planned change.
  services.postgresql = {
    package = pkgs.postgresql_17;
    # Loopback TCP only: enableTCPIP = false makes the module set
    # listen_addresses = "localhost" (not ""), so 127.0.0.1:5432 is listening.
    # Off-host access is impossible because the port is never opened in the
    # firewall, and every app here talks over the /run/postgresql socket.
    enableTCPIP = false;
  };
}
