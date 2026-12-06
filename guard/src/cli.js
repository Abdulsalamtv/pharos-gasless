#!/usr/bin/env node
// gasless-guard CLI — preflight / usage / sponsor / verify.
// Keys are read from environment variables only, never from CLI arguments
// (so they do not leak into shell history or process listings):
//   GUARD_USER_KEY     — the gasless user's private key (signs the EIP-712 call)
//   GUARD_RELAYER_KEY  — the sponsor relayer's private key (submits on-chain)
// Addresses / RPC come from flags or deployments.json in the project root.
"use strict";

const fs = require("fs");
const path = require("path");
const { ethers } = require("ethers");
const { PolicyClient } = require("./policy");
const { preflight, verifySponsorship, buildSponsoredCall, submitSponsoredCall } = require("./preflight");

const PROJECT_ROOT = path.resolve(__dirname, "..", "..");
const DEFAULT_RPC = "https://atlantic.dplabs-internal.com";

function loadDeployments() {
  const p = path.join(PROJECT_ROOT, "deployments.json");
  if (!fs.existsSync(p)) return {};
  try {
    return JSON.parse(fs.readFileSync(p, "utf8"));
  } catch {
    return {};
  }
}

function arg(name, def) {
  const i = process.argv.indexOf(`--${name}`);
  if (i >= 0 && process.argv[i + 1]) return process.argv[i + 1];
  return process.env[`GASLESS_${name.toUpperCase().replace(/-/g, "_")}`] ?? def;
}

function need(value, label) {
  if (!value) {
    console.error(`Missing --${label} (or set it in deployments.json / env).`);
    process.exit(2);
  }
  return value;
}

function fmtWei(bn) {
  return `${ethers.formatEther(bn)} PHRS`;
}

async function cmdPreflight() {
  const dep = loadDeployments();
  const rpc = arg("rpc", DEFAULT_RPC);
  const policy = need(arg("policy", dep.policy), "policy");
  const user = need(arg("user"), "user");
  const target = need(arg("target", dep.board), "target");
  const data = need(arg("data"), "data");
  const gasLimit = arg("gas-limit") ? BigInt(arg("gas-limit")) : undefined;
  const d = await preflight({ rpcUrl: rpc, policyAddress: policy, user, target, data, gasLimit });
  console.log(JSON.stringify(d, (k, v) => (typeof v === "bigint" ? v.toString() : v), 2));
  process.exit(d.approved ? 0 : 1);
}

async function cmdUsage() {
  const dep = loadDeployments();
  const rpc = arg("rpc", DEFAULT_RPC);
  const policy = need(arg("policy", dep.policy), "policy");
  const user = need(arg("user"), "user");
  const client = new PolicyClient(rpc, policy);
  const [config, usage] = await Promise.all([client.getConfig(), client.getUsage(user)]);
  console.log(`Policy: ${policy}`);
  console.log(`Paused: ${config.paused} | Allowlist: ${config.allowlistEnabled}`);
  console.log(`Caps: user ${fmtWei(config.userCap)} / period, global ${fmtWei(config.globalCap)} / period`);
  console.log(`Max gas price: ${ethers.formatUnits(config.maxGasPrice, "gwei")} gwei | max gas/call: ${config.maxGasPerCall}`);
  console.log(`Period ${usage.periodId}: user used ${fmtWei(usage.userUsed)}, remaining ${fmtWei(usage.userRemaining)}`);
  console.log(`Period ${usage.periodId}: global used ${fmtWei(usage.globalUsed)}, remaining ${fmtWei(usage.globalRemaining)}`);
}

async function cmdSponsor() {
  const dep = loadDeployments();
  const rpc = arg("rpc", DEFAULT_RPC);
  const policy = need(arg("policy", dep.policy), "policy");
  const executor = need(arg("executor", dep.executor), "executor");
  const target = need(arg("target", dep.board), "target");
  const data = need(arg("data"), "data");
  const userKey = need(process.env.GUARD_USER_KEY, "GUARD_USER_KEY (env)");
  const relayerKey = need(process.env.GUARD_RELAYER_KEY, "GUARD_RELAYER_KEY (env)");
  const provider = new ethers.JsonRpcProvider(rpc);
  const userWallet = new ethers.Wallet(userKey, provider);
  const relayerWallet = new ethers.Wallet(relayerKey, provider);

  // 1. Preflight — refuse to submit a call the policy would deny.
  const d = await preflight({
    rpcUrl: rpc, policyAddress: policy, user: userWallet.address, target, data,
  });
  console.log(`Preflight: approved=${d.approved} reason=${d.reason} maxCost=${fmtWei(d.maxCost)}`);
  if (!d.approved) {
    console.error("Denied by the policy — not submitting.");
    process.exit(1);
  }

  // 2. User signs the EIP-712 sponsored call (no gas needed from the user).
  const { call, signature } = await buildSponsoredCall({
    rpcUrl: rpc, executorAddress: executor, userWallet, target,
    value: 0, data, maxGasCost: d.maxCost,
  });
  console.log(`Signed call: nonce=${call.nonce} deadline=${call.deadline}`);

  // 3. Relayer submits; the executor enforces the quota on-chain.
  const tx = await submitSponsoredCall({ rpcUrl: rpc, executorAddress: executor, relayerWallet, call, signature });
  console.log(`Submitted: ${tx.hash}`);
  const receipt = await tx.wait();
  console.log(`Confirmed in block ${receipt.blockNumber} (status ${receipt.status})`);

  // 4. Verify the quota booking on-chain.
  const v = await verifySponsorship({ rpcUrl: rpc, policyAddress: policy, txHash: tx.hash, user: userWallet.address });
  console.log(`On-chain verification: ${JSON.stringify(v, (k, val) => (typeof val === "bigint" ? val.toString() : val))}`);
  process.exit(v.confirmed && receipt.status === 1 ? 0 : 1);
}

async function cmdVerify() {
  const dep = loadDeployments();
  const rpc = arg("rpc", DEFAULT_RPC);
  const policy = need(arg("policy", dep.policy), "policy");
  const txHash = need(arg("tx"), "tx");
  const user = need(arg("user"), "user");
  const v = await verifySponsorship({ rpcUrl: rpc, policyAddress: policy, txHash, user });
  console.log(JSON.stringify(v, (k, val) => (typeof val === "bigint" ? val.toString() : val), 2));
  process.exit(v.confirmed ? 0 : 1);
}

async function main() {
  const cmd = process.argv[2];
  if (cmd === "preflight") return cmdPreflight();
  if (cmd === "usage") return cmdUsage();
  if (cmd === "sponsor") return cmdSponsor();
  if (cmd === "verify") return cmdVerify();
  console.error("Usage: gasless-guard <preflight|usage|sponsor|verify> [options]");
  console.error("  preflight --policy <addr> --user <addr> --target <addr> --data <hex> [--gas-limit N] [--rpc URL]");
  console.error("  usage     --policy <addr> --user <addr> [--rpc URL]");
  console.error("  sponsor   --policy <addr> --executor <addr> --target <addr> --data <hex> [--rpc URL]");
  console.error("            (needs GUARD_USER_KEY and GUARD_RELAYER_KEY in env)");
  console.error("  verify    --policy <addr> --tx <hash> --user <addr> [--rpc URL]");
  process.exit(2);
}

main().catch((e) => {
  console.error("Error:", e.message ?? e);
  process.exit(1);
});
