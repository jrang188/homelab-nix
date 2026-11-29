terraform {
  required_version = ">= 1.8"

  required_providers {
    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.30"
    }
  }
}

# Credentials come from the environment, never from this repo:
#   TAILSCALE_API_KEY
# or an OAuth client:
#   TAILSCALE_OAUTH_CLIENT_ID + TAILSCALE_OAUTH_CLIENT_SECRET
#
# `tailnet` defaults to the tailnet the credential belongs to.
provider "tailscale" {}
