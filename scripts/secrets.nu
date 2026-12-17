# Persisted secrets — the best approach until Uncloud ships native secrets.
#
# A recipe's prepare.nu asks for a secret by name. The first time, a value is
# generated and stored in NodeWarden, the joeblew999 vault (folder
# Projects/vm-uncloud), with `mise run vault:set`; every later deploy reads the
# same value back. That keeps generated credentials STABLE across redeploys —
# a new DB password locks you out of the persistent volume, a new encryption
# key orphans the data — and keeps them off disk. Each name (the NodeWarden item)
# must be listed in fnox.toml under [profiles.recipes.secrets].
#
# A value is generated ONLY when NodeWarden can be read and has no item by that
# name in any folder. Locked, unreachable, a wrong folder, or the item sitting in
# another folder (Unused, say): this stops with the reason and makes nothing,
# because a fresh value would quietly replace the real one.
#
# VMU_SECRET_DRY=1 (mise run ci, recipe:local) skips NodeWarden and returns
# throwaway values.

const ROOT = (path self | path dirname | path dirname)
const FNOX = ($ROOT | path join "fnox.toml")
const PROFILE = "recipes"

def stop [msg: string] {
  print -e $"✗ ($msg)"
  exit 1
}

# fnox's error, on one line. It names items and folders, never values.
def one-line [s: string] { $s | ansi strip | lines | str trim | where {|l| $l != "" } | str join " " }

# Without whitespace and miette's frame characters, so a message fnox wrapped
# over several lines still matches.
def flat [s: string] { $s | ansi strip | str replace -a -r '[\s│╰╭─×]+' '' }

def provider [] { open $FNOX | get providers.project }

# The fnox.toml key that reads item NAME. A key must be an env-var name; an
# item need not be (VMU_RAUTHY_CLIENT_worker-client).
def key-of [name: string] {
  let hit = (open $FNOX | get -o profiles.recipes.secrets | default {} | transpose key spec
    | where {|e| (($e.spec | describe) starts-with "record") and ($e.spec.value? == $name) })
  if ($hit | is-empty) {
    stop $"($name) is not listed in fnox.toml [profiles.recipes.secrets]. List it there \(the name only\), then deploy again."
  }
  $hit.0.key
}

# Reads NAME from its NodeWarden folder: {stored: true, value} or {stored: false}.
# Stops when NodeWarden can't be read; "not stored" is only ever fnox saying the
# folder has no such item.
export def vault-read [name: string] {
  let key = (key-of $name)
  let folder = (provider | get folder)
  let r = (do { ^fnox -c $FNOX -P $PROFILE get --no-daemon $key } | complete)
  if $r.exit_code == 0 {
    let v = ($r.stdout | str trim)
    # An empty item counts as not stored: vault:set fills that item in.
    return (if ($v | is-empty) { {stored: false} } else { {stored: true, value: $v} })
  }
  if ((flat $r.stderr) | str contains (flat $"secret '($folder)/($name)' not found")) {
    return {stored: false}
  }
  stop $"can't read ($name) from NodeWarden \(folder ($folder)\), so nothing was generated.\n  Locked? mise run vault:unlock, then deploy again.\n  fnox: (one-line $r.stderr)"
}

# Stops if NodeWarden holds an item by this name outside our folder (or can't
# tell). Asked only before generating a value.
export def not-stored-elsewhere [name: string] {
  let p = (provider)
  let dir = (mktemp -d)
  let cfg = ($dir | path join "fnox.toml")
  # A provider with no folder: bw looks through every folder.
  {providers: {nw: {type: "bitwarden", profile: $p.profile}}, secrets: {PROBE: {provider: "nw", value: $name}}} | to toml | save $cfg
  let r = (do { ^fnox -c $cfg get --no-daemon PROBE } | complete)
  rm -rf $dir
  if $r.exit_code == 0 {
    stop $"($name) is not in ($p.folder) but NodeWarden has an item by that name in another folder. Move it, don't replace it: mise run vault:rename ($name) ($name)"
  }
  if not ((flat $r.stderr) | str contains "commandfailed:Notfound") {
    stop $"can't tell whether NodeWarden already holds ($name), so nothing was generated.\n  fnox: (one-line $r.stderr)"
  }
}

# Stores a value just made, then reads it back. The value reaches vault:set in
# VAULT_VALUE, in that one command's environment. vault:set's own output goes
# to stderr: a prepare.nu's stdout is the recipe's JSON.
export def vault-store [name: string, value: string] {
  let r = (with-env {VAULT_VALUE: $value} { ^mise run -q vault:set $name | complete })
  if $r.exit_code != 0 { stop $"($name) was generated but not stored: (one-line $r.stderr)" }
  print -e ($r.stdout | str trim)
  let back = (vault-read $name)
  if (not $back.stored) or ($back.value != $value) {
    stop $"($name) was stored but does not read back the same. Look at it in NodeWarden before deploying again."
  }
}

def get-or-make [name: string, make: closure] {
  let got = (vault-read $name)
  if $got.stored { return $got.value }
  not-stored-elsewhere $name
  print -e $"  ($name) is not in NodeWarden yet: generating it \(first deploy\)"
  let val = (do $make)
  vault-store $name $val
  $val
}

# Get-or-create a stable secret of the given length.
export def secret [name: string, length: int = 32] {
  if (($env.VMU_SECRET_DRY? | default "") == "1") { return (random chars --length $length) }
  get-or-make $name {|| random chars --length $length }
}

# Get-or-create a stable base64-encoded random key of `bytes` raw bytes.
# `secret` only yields alphanumeric, but some configs need a real base64 key —
# e.g. Rauthy's ENC_KEYS wants a base64-encoded 32-byte value. Same persistence
# guarantee as `secret`: generated once, stable across redeploys (changing an
# encryption key after data is written makes that data undecryptable).
export def secret-b64 [name: string, bytes: int = 32] {
  if (($env.VMU_SECRET_DRY? | default "") == "1") { return (^openssl rand -base64 $bytes | str trim) }
  get-or-make $name {|| ^openssl rand -base64 $bytes | str trim }
}
