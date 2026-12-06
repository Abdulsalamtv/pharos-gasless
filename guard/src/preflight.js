// Preflight guard — the off-chain half of quota protection.
// A call is sponsored ONLY if this preflight approves it AND the on-chain
// policy approves it again at execution time (the executor/paymaster calls
// policy.consume, which reverts when denied). The off-chain check saves the
// sponsor from even submitting a doomed transaction; the on-chain check is
// the proof, because it cannot be bypassed.
"use strict";

const { ethers } = require("ethers");
const { PolicyClient } = require("./policy");

// Pharos docs recommend a ~20% buffer over the estimated gas limit.
const GAS_LIMIT_BUFFER_NUM = 12;
const GAS_LIMIT_BUFFER_DEN = 10;

function selectorOf(data) {
  if (!data || data === "0x") return "0x00000000";
  return data.slice(0, 10);
}

async function estimateGasLimit(provider, from, to, data) {
  const est = await provider.estimateGas({ from, to, data });
  return (est * BigInt(GAS_LIMIT_BUFFER_NUM)) / BigInt(GAS_LIMIT_BUFFER_DEN);
}

async function currentGasPrice(provider) {
  const fees = await provider.getFeeData();
  // Prefer EIP-1559 maxFeePerGas; fall back to legacy gasPrice.
  return fees.maxFeePerGas ?? fees.gasPrice ?? 0n;
}

// Full preflight for one sponsored call. Returns a decision object; never
// throws for a policy denial (denial is a normal outcome).
async function preflight({ rpcUrl, policyAddress, user, target, data, gasLimit }) {
  const policy = new PolicyClient(rpcUrl, policyAddress);
  const provider = policy.provider;
  const selector = selectorOf(data);
  const price = await currentGasPrice(provider);
  const limit = gasLimit ?? (await estimateGasLimit(provider, user, target, data));
  const decision = await policy.willPay(user, target, selector, limit, price);
  const usage = await policy.getUsage(user);
  return {
    approved: decision.approved,
    reason: decision.reason,
    maxCost: decision.maxCost,
    gasLimit: limit,
    gasPrice: price,
    selector,
    usage: {
      periodId: usage.periodId.toString(),
      userUsed: usage.userUsed.toString(),
      userRemaining: usage.userRemaining.toString(),
      globalUsed: usage.globalUsed.toString(),
      globalRemaining: usage.globalRemaining.toString(),
    },
  };
}

// Verify after the fact: confirm a transaction's quota booking on-chain.
async function verifySponsorship({ rpcUrl, policyAddress, txHash, user }) {
  const policy = new PolicyClient(rpcUrl, policyAddress);
  const receipt = await policy.provider.getTransactionReceipt(txHash);
  if (!receipt) return { confirmed: false, reason: "NO_RECEIPT" };
  const events = await policy.quotaEvents(user, receipt.blockNumber, receipt.blockNumber);
  const mine = events.filter((e) => e.txHash.toLowerCase() === txHash.toLowerCase());
  return {
    confirmed: mine.length > 0,
    reason: mine.length > 0 ? "QUOTA_BOOKED_ON_CHAIN" : "NO_QUOTA_EVENT",
    status: receipt.status,
    blockNumber: receipt.blockNumber,
    events: mine,
  };
}

// EIP-712 signing for the GaslessExecutor SponsoredCall.
const EXECUTOR_ABI = [
  "function execute((address user,address target,uint256 value,bytes data,uint256 nonce,uint256 deadline,uint256 maxGasCost) call, bytes signature) returns (bool)",
  "function nonces(address) view returns (uint256)",
  "function hashCall((address user,address target,uint256 value,bytes data,uint256 nonce,uint256 deadline,uint256 maxGasCost) call) view returns (bytes32)",
];

async function buildSponsoredCall({ rpcUrl, executorAddress, userWallet, target, value, data, maxGasCost, deadlineSecs = 3600 }) {
  const provider = new ethers.JsonRpcProvider(rpcUrl);
  const executor = new ethers.Contract(executorAddress, EXECUTOR_ABI, provider);
  const nonce = await executor.nonces(userWallet.address);
  const block = await provider.getBlock("latest");
  const deadline = BigInt(block.timestamp) + BigInt(deadlineSecs);
  const call = {
    user: userWallet.address,
    target,
    value: BigInt(value ?? 0),
    data,
    nonce,
    deadline,
    maxGasCost: BigInt(maxGasCost),
  };
  const domain = {
    name: "GaslessExecutor",
    version: "1",
    chainId: (await provider.getNetwork()).chainId,
    verifyingContract: executorAddress,
  };
  const types = {
    SponsoredCall: [
      { name: "user", type: "address" },
      { name: "target", type: "address" },
      { name: "value", type: "uint256" },
      { name: "data", type: "bytes" },
      { name: "nonce", type: "uint256" },
      { name: "deadline", type: "uint256" },
      { name: "maxGasCost", type: "uint256" },
    ],
  };
  const signature = await userWallet.signTypedData(domain, types, call);
  return { call, signature };
}

async function submitSponsoredCall({ rpcUrl, executorAddress, relayerWallet, call, signature }) {
  const executor = new ethers.Contract(executorAddress, EXECUTOR_ABI, relayerWallet);
  const tx = await executor.execute(call, signature);
  return tx;
}

module.exports = {
  preflight,
  verifySponsorship,
  buildSponsoredCall,
  submitSponsoredCall,
  selectorOf,
  EXECUTOR_ABI,
};
