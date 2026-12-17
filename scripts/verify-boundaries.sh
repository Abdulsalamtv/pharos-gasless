#!/usr/bin/env bash
# Reproducible boundary verification for Build Gasless on Pharos.
# Run from the repo root. Read-only: unit tests + printed on-chain receipts.
set -euo pipefail
echo "== Boundary cases (unit) =="
forge test --match-test "testWillPayDeniesUnlistedTarget|testWillPayDeniesUnlistedSelector|testWillPayDeniesHighGasPrice|testWillPayDeniesHighGasLimit|testConsumeBooksQuotaAndDeniesOverCap|testGlobalCapBlocksAcrossUsers|testDisallowedTargetIsRejected|testQuotaExceededReverts" -vv
echo
echo "== On-chain receipts (Pharos Atlantic, chain 688689) =="
echo "Allowed gasless post (0-balance user, quota booked): 0x85ff0788485d8491322e623835423d27953a640138bbda11defeb39c23880628"
echo "Account B control (acceptOwnership):                  0x3d605a5c2d5ae8afbed53dc1fefa30e7ca1faa0f4e2db079d635764fe12b06ff"
echo "Policy owner check:"
echo "  cast call 0x527321769bAd96601265a99f1E329b0ceB2915F6 \"owner()(address)\" --rpc-url https://atlantic.dplabs-internal.com"
