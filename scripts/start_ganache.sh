#!/usr/bin/env bash
# Starts a local Ganache blockchain for the UrbanMove Taxi prototype.
# Requires: npm install -g ganache
# Deterministic mode = same 10 accounts/keys every run (easy to re-import into MetaMask).

set -e

PORT=8545
CHAIN_ID=1337

if ! command -v ganache >/dev/null 2>&1; then
  echo "Ganache not found. Install it with: npm install -g ganache"
  exit 1
fi

echo "Starting Ganache on http://127.0.0.1:${PORT} (chain id ${CHAIN_ID})..."
ganache \
  --wallet.deterministic \
  --wallet.totalAccounts 5 \
  --wallet.defaultBalance 100 \
  --chain.chainId ${CHAIN_ID} \
  --server.port ${PORT}
