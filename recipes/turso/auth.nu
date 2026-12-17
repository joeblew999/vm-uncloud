#!/usr/bin/env nu
# JWT auth for the turso/libSQL server — using libSQL's NATIVE Ed25519/JWT auth
# (SQLD_AUTH_JWT_KEY), not anything hand-rolled. Verified: a minimal EdDSA token
# (claims {"a":"rw"}) signed by the private key is accepted; no/!bad token → 401.
#
#   mise run turso:token    # print the client auth token (for other projects)
#
# Keys are generated ONCE in an alpine+openssl container (macOS LibreSSL has no
# Ed25519) and kept in NodeWarden (Projects/vm-uncloud; listed in fnox.toml
# [profiles.recipes.secrets]), stable across redeploys — rotating would
# invalidate every client's token. Stored items:
#   VMU_TURSO_JWT_PRIV   base64(priv.pem)        — to mint more/scoped tokens
#   VMU_TURSO_JWT_PUB    base64url raw pubkey     — SQLD_AUTH_JWT_KEY (env-safe)
#   VMU_TURSO_JWT_TOKEN  the full-access client token (Bearer)
# A new keypair is made only when NodeWarden can be read and holds none of the
# three, in any folder. Anything else stops without making one (see
# scripts/secrets.nu).
use ../../scripts/secrets.nu [vault-read vault-store not-stored-elsewhere]

const NAMES = ["VMU_TURSO_JWT_PRIV" "VMU_TURSO_JWT_PUB" "VMU_TURSO_JWT_TOKEN"]

# Generate keypair + mint a full-access token, all inside one container.
# Emits three KEY=VALUE lines on stdout.
const GEN = "
apk add -q openssl >/dev/null 2>&1
openssl genpkey -algorithm ed25519 -out /tmp/priv.pem 2>/dev/null
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
PUB=$(openssl pkey -in /tmp/priv.pem -pubout -outform DER | tail -c 32 | b64url)
H=$(printf '%s' '{\"alg\":\"EdDSA\",\"typ\":\"JWT\"}' | b64url)
P=$(printf '%s' '{\"a\":\"rw\"}' | b64url)
printf '%s' \"$H.$P\" > /tmp/si
SIG=$(openssl pkeyutl -sign -inkey /tmp/priv.pem -rawin -in /tmp/si | b64url)
echo \"PRIV=$(openssl base64 -A -in /tmp/priv.pem)\"
echo \"PUB=$PUB\"
echo \"TOKEN=$H.$P.$SIG\"
"

# Get-or-create the keypair + token. Returns { pub, token }.
export def ensure-keys [] {
  let got = ($NAMES | each {|n| {name: $n} | merge (vault-read $n) })
  let pub = ($got | where name == "VMU_TURSO_JWT_PUB" | first)
  let tok = ($got | where name == "VMU_TURSO_JWT_TOKEN" | first)
  if $pub.stored and $tok.stored { return { pub: $pub.value, token: $tok.value } }
  let have = ($got | where stored == true | get name)
  if ($have | is-not-empty) {
    print -e $"✗ only some turso keys are in NodeWarden \(have: ($have | str join ', ')\). A new keypair"
    print -e "  would break every client's token, so none was made. Put the missing items back,"
    print -e "  or delete all three on purpose to start over."
    exit 1
  }
  for n in $NAMES { not-stored-elsewhere $n }
  print -e "turso: generating Ed25519 JWT keypair (one-time, stored in NodeWarden)…"
  let r = (^docker run --rm --entrypoint sh alpine:latest -c $GEN | complete)
  if $r.exit_code != 0 { print -e $"key generation failed: ($r.stderr)"; exit 1 }
  let kv = ($r.stdout | lines | parse "{k}={v}" | reduce -f {} {|it, acc| $acc | upsert $it.k $it.v })
  vault-store "VMU_TURSO_JWT_PRIV"  $kv.PRIV
  vault-store "VMU_TURSO_JWT_PUB"   $kv.PUB
  vault-store "VMU_TURSO_JWT_TOKEN" $kv.TOKEN
  { pub: $kv.PUB, token: $kv.TOKEN }
}

def main [] { main token }
def "main pubkey" [] { print (ensure-keys | get pub) }
def "main token" [] {
  let t = (ensure-keys | get token)
  print -e "Client auth token (use as the libSQL `authToken`). Keep it secret."
  print $t
}
