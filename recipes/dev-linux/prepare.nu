#!/usr/bin/env nu
# Config for the dev-linux recipe. recipe.nu runs this with DOMAIN in the env and
# merges the JSON on stdout into the deploy env; stderr is human notes.
#
# Resolves the developer's SSH PUBLIC key (authorized in the container so
# Remote-SSH / rsync / `devcontainer exec` can connect), the login user, and the
# host SSH port. No secret is generated or persisted here.

def main [] {
  let dom = ($env.DOMAIN? | default "")
  if ($dom | is-empty) {
    print -e "no domain — run 'mise run dev:up' first"
    exit 1
  }

  let user = ($env.DEV_USER? | default "vscode")
  let port = ($env.DEV_SSH_PORT? | default "2222")

  # --- SSH public key (authorize the developer in the container) -------------
  let explicit = ($env.DEV_SSH_PUBKEY? | default "")
  mut pubkey = ""
  if ($explicit | is-not-empty) {
    $pubkey = (if ($explicit | path exists) { open --raw $explicit | str trim } else { $explicit | str trim })
  } else {
    let files = ([
        "~/.ssh/id_ed25519.pub"
        "~/.ssh/id_rsa.pub"
        "~/.ssh/gedw99_hetzner.pub"
      ] | each {|p| $p | path expand } | where {|p| $p | path exists })
    if ($files | is-not-empty) { $pubkey = (open --raw ($files | first) | str trim) }
  }
  if ($pubkey | is-empty) {
    print -e "dev-linux: no SSH public key found (set DEV_SSH_PUBKEY or create ~/.ssh/id_ed25519.pub)."
    print -e "dev-linux: deploying WITHOUT an authorized key — nobody can SSH in until you set one + redeploy."
  }

  print -e $"dev-linux: SSH at dev.($dom):($port)  user '($user)'  -> /workspace \(Remote-SSH / rsync / devcontainer exec\)."
  print -e "dev-linux: toolchains come from each project's mise.toml — sync your repo, then run its `mise run build`."

  {
    HOST: $"dev.($dom)",
    SSH_PUBKEY: $pubkey,
    DEV_USER: $user,
    DEV_SSH_PORT: $port
  } | to json
}
