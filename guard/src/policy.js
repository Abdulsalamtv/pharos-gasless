// PolicyClient — read-only access to the on-chain WillPayPolicy.
// No keys needed: every method here is a read (eth_call).
"use strict";

const { ethers } = require("ethers");

// Minimal ABI for the WillPayPolicy (see contracts/src/WillPayPolicy.sol).
const POLICY_ABI = [
  "function willPay(address user, address target, bytes4 selector, uint256 gasLimit, uint256 gasPrice) view returns (bool approved, uint256 maxCost, string reason)",
  "function periodId() view returns (uint256)",
  "function userUsage(uint256 period, address user) view returns (uint256)",
  "function globalUsage(uint256 period) view returns (uint256)",
  "function userRemaining(address user) view returns (uint256)",
  "function globalRemaining() view returns (uint256)",
  "function periodLength() view returns (uint256)",
  "function userCap() view returns (uint256)",
  "function globalCap() view returns (uint256)",
  "function maxGasPrice() view returns (uint256)",
  "function maxGasPerCall() view returns (uint256)",
  "function paused() view returns (bool)",
  "function allowlistEnabled() view returns (bool)",
  "function allowedTarget(address) view returns (bool)",
  "function allowedSelector(bytes4) view returns (bool)",
  "function allowlisted(address) view returns (bool)",
  "function authorizedPayer(address) view returns (bool)",
  "event QuotaConsumed(address indexed user, address indexed payer, uint256 cost, uint256 indexed periodId, uint256 userUsed, uint256 globalUsed)",
  "event QuotaSettled(address indexed user, address indexed payer, uint256 refunded, uint256 indexed periodId)",
];

class PolicyClient {
  constructor(rpcUrl, policyAddress) {
    this.provider = new ethers.JsonRpcProvider(rpcUrl);
    this.policy = new ethers.Contract(policyAddress, POLICY_ABI, this.provider);
    this.address = policyAddress;
  }

  async getConfig() {
    const [periodLength, userCap, globalCap, maxGasPrice, maxGasPerCall, paused, allowlistEnabled] =
      await Promise.all([
        this.policy.periodLength(),
        this.policy.userCap(),
        this.policy.globalCap(),
        this.policy.maxGasPrice(),
        this.policy.maxGasPerCall(),
        this.policy.paused(),
        this.policy.allowlistEnabled(),
      ]);
    return { periodLength, userCap, globalCap, maxGasPrice, maxGasPerCall, paused, allowlistEnabled };
  }

  async getUsage(user) {
    const pid = await this.policy.periodId();
    const [userUsed, globalUsed, userRemaining, globalRemaining] = await Promise.all([
      this.policy.userUsage(pid, user),
      this.policy.globalUsage(pid),
      this.policy.userRemaining(user),
      this.policy.globalRemaining(),
    ]);
    return { periodId: pid, userUsed, globalUsed, userRemaining, globalRemaining };
  }

  // Read-only sponsorship decision — the same check the paymaster and the
  // executor run on-chain before any gas is spent.
  async willPay(user, target, selector, gasLimit, gasPrice) {
    const [approved, maxCost, reason] = await this.policy.willPay(
      user, target, selector, gasLimit, gasPrice
    );
    return { approved, maxCost, reason };
  }

  // All QuotaConsumed events for a user in a block range (on-chain proof).
  async quotaEvents(user, fromBlock = 0, toBlock = "latest") {
    const filter = this.policy.filters.QuotaConsumed(user);
    const events = await this.policy.queryFilter(filter, fromBlock, toBlock);
    return events.map((e) => ({
      blockNumber: e.blockNumber,
      txHash: e.transactionHash,
      user: e.args.user,
      payer: e.args.payer,
      cost: e.args.cost,
      periodId: e.args.periodId,
      userUsed: e.args.userUsed,
      globalUsed: e.args.globalUsed,
    }));
  }
}

module.exports = { PolicyClient, POLICY_ABI };
