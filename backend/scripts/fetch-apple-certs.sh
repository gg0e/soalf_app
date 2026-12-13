#!/usr/bin/env bash
# Downloads Apple's root certificates used to verify App Store signed transactions.
set -euo pipefail
dir="$(dirname "$0")/../functions/certs"; mkdir -p "$dir"
for c in AppleRootCA-G3 AppleRootCA-G2 AppleIncRootCertificate; do
  curl -fsSL "https://www.apple.com/certificateauthority/$c.cer" -o "$dir/$c.cer"
done
echo "saved to $dir"
