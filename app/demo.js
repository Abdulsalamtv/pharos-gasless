// Demo app — end-to-end gasless flow against a local anvil chain (or the
// Atlantic Testnet once deployed and funded). No real funds: on anvil the
// relayer is a funded test account; on testnet the sponsor key funds the
// relayer from faucet PHRS.
//   1. node app/demo.js            (expects deployments.json + anvil running)
//   2. Env overrides: PHAROS_RPC, DEPLOYMENTS
// The demo:
//   - creates a fresh gasless user wallet (0 balance),
//   - preflights a GaslessBoard.post through the guard,
//   - has the user sign an EIP-712 SponsoredCall,
//   - has the relayer submit it through the GaslessExecutor,
//   - verifies the post + the on-chain quota booking,
//   - then shows a DENIED case (a call to a non-allowlisted target).
"use strict";

const fs = require("fs");
const path = require("path");
const { ethers } = require("ethers");
const { preflight, verifySponsorship, buildSponsoredCall, submitSponsoredCall } = require("../guard/src/preflight");

const PROJECT_ROOT = path.resolve(__dirname, "..");
const RPC = process.env.PHAROS_RPC || "http://127.0.0.1:8545";
const DEPLOYMENTS = process.env.DEPLOYMENTS || path.join(PROJECT_ROOT, "deployments.json");
// Anvil's default funded account #0 — ONLY for local demo runs.
const ANVIL_RELAYER_KEY = "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80";

const BOARD_ABI = [
  "function post(string message) returns (uint256)",
  "function increment() returns (uint256)",
  "function postCount() view returns (uint256)",
  "function getPost(uint256) view returns (address author, string message, uint256 timestamp)",
  "function counter() view returns (uint256)",
];

async function main() {
  if (!fs.existsSync(DEPLOYMENTS)) {
    console.error(`No deployments file at ${DEPLOYMENTS}. Run the deploy script first:`);
    console.error("  forge script contracts/script/Deploy.s.sol --rpc-url http://127.0.0.1:8545 --broadcast");
    process.exit(2);
  }
  const dep = JSON.parse(fs.readFileSync(DEPLOYMENTS, "utf8"));
  const provider = new ethers.JsonRpcProvider(RPC);
  const network = await provider.getNetwork();
  console.log(`== Pharos Gasless demo ==`);
  console.log(`Chain ${network.chainId} @ ${RPC}`);
  console.log(`Policy:   ${dep.policy}`);
  console.log(`Executor: ${dep.executor}`);
  console.log(`Board:    ${dep.board}\n`);

  // Fresh gasless user — zero balance, never funded.
  const user = ethers.Wallet.createRandom().connect(provider);
  const relayer = new ethers.Wallet(process.env.GUARD_RELAYER_KEY || ANVIL_RELAYER_KEY, provider);
  console.log(`Gasless user: ${user.address} (balance ${ethers.formatEther(await provider.getBalance(user.address))} PHRS)`);
  console.log(`Relayer:      ${relayer.address}\n`);

  const board = new ethers.Contract(dep.board, BOARD_ABI, provider);
  const iface = new ethers.Interface(BOARD_ABI);
  const data = iface.encodeFunctionData("post", ["hello from a gasless user"]);

  // 1. Preflight.
  const d = await preflight({ rpcUrl: RPC, policyAddress: dep.policy, user: user.address, target: dep.board, data });
  console.log(`1. Preflight: approved=${d.approved} reason=${d.reason} maxCost=${ethers.formatEther(d.maxCost)} PHRS`);
  if (!d.approved) {
    console.error("   Preflight denied — stopping.");
    process.exit(1);
  }

  // 2. User signs (free — no gas).
  const { call, signature } = await buildSponsoredCall({
    rpcUrl: RPC, executorAddress: dep.executor, userWallet: user,
    target: dep.board, value: 0, data, maxGasCost: d.maxCost,
  });
  console.log(`2. User signed SponsoredCall (nonce ${call.nonce}, deadline ${call.deadline})`);

  // 3. Relayer submits.
  const tx = await submitSponsoredCall({ rpcUrl: RPC, executorAddress: dep.executor, relayerWallet: relayer, call, signature });
  console.log(`3. Relayer submitted: ${tx.hash}`);
  const receipt = await tx.wait();
  console.log(`   Confirmed in block ${receipt.blockNumber}, status ${receipt.status}`);

  // 4. Verify on-chain.
  const [count, post, v] = await Promise.all([
    board.postCount(),
    board.getPost(0),
    verifySponsorship({ rpcUrl: RPC, policyAddress: dep.policy, txHash: tx.hash, user: user.address }),
  ]);
  console.log(`4. Board posts: ${count} — post #0 by ${post.author}: "${post.message}"`);
  console.log(`   Quota booked on-chain: ${v.confirmed} (${v.reason})`);
  console.log(`   Post author is the gasless user: ${post.author.toLowerCase() === user.address.toLowerCase()}\n`);

  // 5. Denied case: a call to a target the policy does not allow.
  const badData = iface.encodeFunctionData("increment", []);
  const bad = await preflight({
    rpcUrl: RPC, policyAddress: dep.policy, user: user.address,
    target: "0x0000000000000000000000000000000000001234", data: badData,
  });
  console.log(`5. Denied case (unlisted target): approved=${bad.approved} reason=${bad.reason}`);
  console.log("\nDemo complete. The gasless user never held gas; the sponsor's");
  console.log("exposure was capped by the on-chain policy, and the booking is");
  console.log("provable from the QuotaConsumed event.");
}

main().catch((e) => {
  console.error("Demo failed:", e.message ?? e);
  process.exit(1);
});
