#!/bin/bash
# Usage: import-cert.sh FILE.p12 KEYCHAIN. Prints the certificate's fingerprint, for codesign.
set -euo pipefail
security create-keychain -p rinse "$2"
security set-keychain-settings "$2"
security unlock-keychain -p rinse "$2"
security import "$1" -k "$2" -P rinse -T /usr/bin/codesign > /dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k rinse "$2" > /dev/null
security list-keychains -d user -s "$2" login.keychain-db
security find-identity "$2" | awk 'NR > 2 && $2 ~ /^[0-9A-F]{40}$/ { print $2; exit }'
