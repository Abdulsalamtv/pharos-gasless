# Pharos Gasless — reusable gas sponsorship with on-chain quota protection

Entry for the Pharos **"Build Gasless"** 10-day developer challenge (closes ~16 Dec 2026,
1,500 $PROS for the top 5). Built on the **Pharos Atlantic Testnet**. Testnet only —
no real funds, no mainnet.

## What it is

A sponsor pays gas so a user with **zero balance** can call an app. The sponsor's
exposure is capped by an on-chain policy contract, so one bad actor cannot drain
the sponsor. "Activate once, run gasless afterwards": the sponsor deploys the
policy once, funds the relayer/paymaster once, and every later call is gasless
for the user until the quota for the period is used up.

Three deliverables, as the challenge asks:

| Deliverable | Where | What it does |
|---|---|---|
| Custom willPay Policy Contract | `contracts/src/` | `WillPayPolicy` — per-user caps, per-period global cap, target/selector allowlist, max gas price, max gas per call, pause, two-step ownership |
| Preflight Guard / Monitor (SDK + CLI) | `guard/` | Preflights a call against the policy before anyone sponsors it; verifies the quota booking on-chain afterwards |
| Minimal Gasless App | `app/` | `GaslessBoard` (a tiny message board) + a demo that runs the whole flow, plus a read-only dashboard |

**Boundary verification (challenge requirement):** run `bash scripts/verify-boundaries.sh` — it runs the 8 boundary tests (unlisted target/selector, gas price/limit caps, quota over-cap, global cap, disallowed target, quota-exceeded revert) and prints the two on-chain receipts: the allowed gasless post and the Account B control transaction. Full proof in `SUBMISSION_PROOF.md`.

## The honest finding: there is no official `willPay` spec

The Pharos docs (`docs.pharos.xyz`) describe **x402 payments**, not gas
sponsorship, and the docs' own ask endpoint confirmed it: **no `willPay`
function, ABI, or quota mechanism is documented anywhere**. "willPay" is the
challenge's name for the deliverable, so **this project defines the interface**:

```solidity
// IWillPayPolicy.sol
function willPay(address user, address target, bytes4 selector, uint256 gasLimit, uint256 gasPrice)
    external view returns (bool approved, uint256 maxCost, string memory reason);
function consume(address user, uint256 cost) external; // books quota; reverts when denied
function settle(address user, uint256 actualCost) external; // refunds unused quota
```

## How sponsorship works here (two paths)

Pharos Sponsored Transactions separate the transaction initiator from the gas
payer (live since the Korea Blockchain Week "Agent Native" upgrade, 30 Sep 2026;
native programmable gas is in testnet validation, mainnet H1 2027). Until a
bundler exists on Atlantic, this project ships **two working app-layer paths**:

1. **ERC-4337 Paymaster** — `SponsoringPaymaster.sol` implements the v0.7
   paymaster interface against the canonical EntryPoint
   `0x0000000071727De22E5E9d8BAf0edAc6f37da032`. It asks the policy in
   `validatePaymasterUserOp`, books the EntryPoint `maxCost`, and settles the
   real cost in `postOp`. Needs a bundler on Atlantic to be used live — none
   is known yet, so this path is unit-tested (with a mock EntryPoint) but not
   live-demoed.
2. **Relayer / meta-transaction** (the live path) — `GaslessExecutor.sol`.
   The user signs an EIP-712 `SponsoredCall` (free — no gas). A relayer
   submits it; the executor calls `policy.consume` **before** executing and
   `policy.settle` after, so the quota is enforced on-chain even if the
   off-chain preflight is skipped. Posts are attributed to the gasless user
   via EIP-2771-style sender forwarding (the user address is appended to
   calldata). Needs no bundler — this is what the demo runs.

Known limitation, stated plainly: in the paymaster path the declared
target/selector in `paymasterAndData` is taken on trust — the hard protection
is the gas-cost cap, not a re-check of the inner call. The executor path does
not have this gap: it checks the real target/selector on-chain.

## Quota protection — the on-chain proof

`WillPayPolicy` enforces, in `willPay` (view) and again in `consume` (state-changing):

- **per-user cap** per period (default 0.05 PHRS) and **global cap** per period (default 1 PHRS)
- **allowlist** of targets and function selectors
- **max gas price** (default 100 gwei) and **max gas per call** (default 500,000)
- **auto-rolling periods** (default 1 day), pause, payer authorisation, two-step ownership

Proof is the `QuotaConsumed` event: every sponsored call emits
`(user, payer, cost, periodId, userUsed, globalUsed)`. The guard's
`verifySponsorship` reads that event from the transaction receipt — if the
event is not there, the call was not quota-booked.

## Pharos Atlantic Testnet — connection details

| Item | Value |
|---|---|
| Chain ID | **688689** (`0xa8231`) |
| RPC (HTTP) | https://atlantic.dplabs-internal.com |
| RPC (WSS) | wss://atlantic.dplabs-internal.com |
| Explorer | https://atlantic.pharosscan.xyz/ |
| Faucets | https://zan.top/faucet/pharos · https://testnet.pharosnetwork.xyz |
| ERC-4337 EntryPoint v0.7 | `0x0000000071727De22E5E9d8BAf0edAc6f37da032` |
| SenderCreator | `0xEFC2c1444eBCC4Db75e7613d20C6a62fF67A167C` |
| MultiCall3 | `0xcA11bde05977b3631167028862bE2a173976CA11` |
| Permit2 | `0x000000000022D473030F116dDEE9F6B43aC78BA3` |
| Gas model | EIP-1559; base fee burned, priority fee to validators; set gas limit ~20% above estimate |
| Rate limits | 500 requests / 5 min; max 64 pending txs per address |
| Mainnet (for reference only) | chain 1672, RPC https://rpc.pharos.xyz |

Docs: https://docs.pharos.xyz (GitBook) · https://pharos.xyz · research notes in `research/`.

## Run it (local, free)

Prerequisites: [Foundry](https://getfoundry.sh) (`forge`, `cast`, `anvil`), Node ≥ 18.

```bash
# 1. Unit tests — 26 tests, all passing
forge test

# 2. Start a local chain and deploy the full stack
anvil &
forge script contracts/script/Deploy.s.sol --rpc-url http://127.0.0.1:8545 \
  --private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80 \
  --broadcast
# → writes deployments.json (policy, paymaster, executor, board)

# 3. Guard CLI
cd guard && npm install
node src/cli.js usage --rpc http://127.0.0.1:8545 --user <address>
node src/cli.js preflight --rpc http://127.0.0.1:8545 --target <board> \
  --data $(cast calldata "post(string)" "hello") --user <address>
# Sponsor a call (keys from env only — never CLI args):
GUARD_USER_KEY=<user key> GUARD_RELAYER_KEY=<relayer key> \
  node src/cli.js sponsor --rpc http://127.0.0.1:8545 --target <board> \
  --data $(cast calldata "post(string)" "hello")
node src/cli.js verify --rpc http://127.0.0.1:8545 --tx <hash> --user <address>

# 4. End-to-end demo (fresh zero-balance user posts gaslessly; denied case shown)
cd ../app && npm install && node demo.js

# 5. Dashboard — open app/index.html in a browser (reads the public RPC;
#    needs deployments.json from a real deployment)
```

Verified end-to-end on anvil (6 Dec 2026): fresh user with 0 balance posted to
the board, post attributed to the user, `QuotaConsumed` verified on-chain, and
an unlisted-target call correctly denied (`TARGET_NOT_ALLOWED`).

## Deploy to Atlantic Testnet

```bash
export SPONSOR=0xcb945e00765f79ef2cfcbce2728d3133002a7d0b   # challenge address
forge script contracts/script/Deploy.s.sol --rpc-url atlantic --broadcast \
  --verify --verifier blockscout \
  --verifier-url https://api.socialscan.io/pharos-atlantic-testnet/v1/explorer/command_api/contract
# then fund the relayer (and the paymaster, via deposit()) with faucet PHRS
```

Needs a funded deployer key + faucet PHRS. No keys are stored in this repo.

## Layout

```
contracts/src/   IWillPayPolicy, WillPayPolicy, SponsoringPaymaster,
                 GaslessExecutor, GaslessBoard
contracts/test/  WillPayPolicy.t.sol, GaslessExecutor.t.sol,
                 SponsoringPaymaster.t.sol (26 tests, all passing)
contracts/script/ Deploy.s.sol
guard/src/       policy.js (PolicyClient), preflight.js, cli.js
app/             demo.js (end-to-end flow), index.html (read-only dashboard)
research/        Atlantic testnet, gas model, canonical contracts,
                 x402 on Atlantic, GitBook ask answer on willPay
```

## What remains

1. **Deploy to Atlantic Testnet** with a funded key + faucet PHRS (see above).
2. **Live demo on testnet**: run `app/demo.js` against the Atlantic deployment
   and record the board post + `QuotaConsumed` event (explorer links for the
   submission).
3. **Paymaster live test** once a bundler is available on Atlantic (or run one
   locally against the testnet EntryPoint).
4. **Submission** via the challenge's Google Form (registration form first —
   currently blocked on a Google sign-in; see the parent agent's track).
5. Optional: a short screen recording of the dashboard + CLI for the submission.
