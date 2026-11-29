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
    # No TCP listener: apps connect over the socket in /run/postgresql.
    enableTCPIP = false;
  };
}
