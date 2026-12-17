# Submission Proof — Build Gasless on Pharos

**Network:** Pharos Atlantic Testnet (chain 688689)
**Repo:** https://github.com/Abdulsalamtv/pharos-gasless
**Owner (Account B):** `0xcb945e00765f79ef2cfcbce2728d3133002a7d0b`
**Explorer:** https://atlantic.pharosscan.xyz

**Boundary verification:** `bash scripts/verify-boundaries.sh` runs the 8 boundary tests and prints the allowed-post and Account B control receipts below.

## Deployed contracts

| Contract | Address | Creation tx | Block |
|---|---|---|---|
| WillPayPolicy | `0x527321769bAd96601265a99f1E329b0ceB2915F6` | `0xff0dad22f608c189115357b9c7c16f62ba97da1f007a77db2ebed17b9fd80d38` | 34085321 |
| SponsoringPaymaster (ERC-4337 v0.7) | `0xDe590A6B5455930054E8168406fD731E56EbbBBB` | `0xbc66690777ce454938bf58ed43ecd0506c2850cf9c50126d5930c7429d71d572` | 34085331 |
| GaslessExecutor (EIP-712 relayer) | `0x2C9fd1C537eaE847d8b1fb46ef05943409DFE8fb` | `0xff1461386e73272db1320a505f78b2edaac039a13b860ada7312046ceffabd1b` | 34085339 |
| GaslessBoard | `0xe0c2a6102c73Ef0493c0e119103aB1475B8e5459` | `0xd6b356b16c3f1665c1a822bb23be39ad7776f428b2658b0286b4e39ebd0be4e9` | 34085346 |

All four creation transactions succeeded (status 1). EntryPoint v0.7 used:
`0x0000000071727De22E5E9d8BAf0edAc6f37da032`.

## Account B control transaction

Ownership of WillPayPolicy was transferred to, and accepted by, Account B:

- **Tx:** `0x3d605a5c2d5ae8afbed53dc1fefa30e7ca1faa0f4e2db079d635764fe12b06ff`
- **Block:** 34087312 — status 1
- **Call:** `acceptOwnership()` from `0xcb94...` (MethodID `0x79ba5097`)
- **Result:** `owner()` on WillPayPolicy is now `0xcb945e00765f79ef2cfcbce2728d3133002a7d0b`;
  `pendingOwner()` is zero. Verified on-chain.

## Account A gasless transaction

A fresh zero-balance user posted to GaslessBoard without holding any PHRS,
through the EIP-712 relayer path:

- **Tx:** `0x85ff0788485d8491322e623835423d27953a640138bbda11defeb39c23880628`
- **Block:** 34085403 — status 1
- **Call:** `GaslessExecutor` relayed a signed post to `GaslessBoard` (post #0,
  "hello from a gasless user", from user `0x8b817803302A30B5f2Bef410f213101F0B2476Ec`)
- **Result:** quota was booked on-chain (`QuotaConsumed`, 0.000341204 PHRS).
  The user held 0 PHRS before and after — the relayer paid the gas.

## Quota protection — denied case

The same flow with a target outside the policy allowlist is refused before
any sponsorship: the preflight guard returns `TARGET_NOT_ALLOWED` and no
gas is sponsored. Reproduce with the guard CLI in `guard/`:
`node guard/src/cli.js preflight --target <address>`.

## Other transactions

- Faucet-funded deployer returned 0.002 PHRS to Account B:
  `0xd598b44c9992ecba3943285d05b37c4635c2962267393f49050f1e54e3c31a7a`
  (block 34085439, status 1).

## How to verify

1. `cast call 0x527321769bAd96601265a99f1E329b0ceB2915F6 "owner()(address)" --rpc-url https://atlantic.dplabs-internal.com`
   → `0xcb945e00765f79ef2cfcbce2728d3133002a7d0b`
2. Open the demo tx above on the explorer: the relayer paid, the user paid 0.
3. Run the guard CLI: `node guard/src/cli.js verify` and `preflight`.

## Notes for judges

- No official `willPay` spec exists in the Pharos docs at build time, so this
  project defines the policy interface (`contracts/src/IWillPayPolicy.sol`).
- The ERC-4337 v0.7 paymaster is deployed; live sponsorship is demonstrated
  through the EIP-712 relayer path, because no public bundler was available
  on Atlantic at build time.
- The repo contains zero private keys and no `.env` files.
