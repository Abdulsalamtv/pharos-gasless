// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IWillPayPolicy
/// @notice Interface for a gas-sponsorship quota policy.
/// @dev "willPay" is the challenge's own name for the policy hook: a paymaster
/// (ERC-4337) or a relayer (meta-transaction executor) asks the policy whether
/// it will pay for a given call, and the policy enforces the quota ON-CHAIN.
/// There is no official Pharos `willPay` ABI in the public docs (verified
/// 2026-12-06 via the GitBook ask endpoint); this interface is our definition,
/// designed to be the reusable policy any Pharos sponsor can plug a paymaster
/// into. See README.md for the mechanism and docs links.
interface IWillPayPolicy {
    /// @notice Read-only sponsorship decision.
    /// @param user The account whose transaction would be sponsored.
    /// @param target The contract the sponsored call would hit.
    /// @param selector The 4-byte function selector of the sponsored call.
    /// @param gasLimit The gas limit the call is expected to need.
    /// @param gasPrice The gas price the sponsor would pay.
    /// @return approved True if the policy would pay for this call.
    /// @return maxCost The maximum gas cost (wei) the policy would cover.
    /// @return reason Machine-readable reason ("OK" when approved).
    function willPay(
        address user,
        address target,
        bytes4 selector,
        uint256 gasLimit,
        uint256 gasPrice
    ) external view returns (bool approved, uint256 maxCost, string memory reason);

    /// @notice Book a sponsorship against the quota. Called by an authorised
    /// payer (paymaster / executor) BEFORE the sponsored execution. Reverts
    /// when the policy denies the sponsorship, so a denied call can never
    /// execute gaslessly — this is the on-chain proof that quota is enforced.
    /// @param user The sponsored account.
    /// @param target The contract the sponsored call will hit.
    /// @param selector The 4-byte function selector of the sponsored call.
    /// @param gasCost The gas cost (wei) to book against the quota.
    /// @return ok Always true when it does not revert.
    function consume(
        address user,
        address target,
        bytes4 selector,
        uint256 gasCost
    ) external returns (bool ok);

    /// @notice Reconcile a booked sponsorship with the actual cost, refunding
    /// unused quota to the user. Called by the payer after execution.
    /// @param user The sponsored account.
    /// @param bookedCost The cost booked by `consume`.
    /// @param actualCost The gas actually charged for the sponsored execution.
    function settle(address user, uint256 bookedCost, uint256 actualCost) external;

    /// @notice Current quota period id (block.timestamp / periodLength).
    function periodId() external view returns (uint256);

    /// @notice Gas cost (wei) already sponsored for `user` in `period`.
    function userUsage(uint256 period, address user) external view returns (uint256);

    /// @notice Gas cost (wei) already sponsored in total in `period`.
    function globalUsage(uint256 period) external view returns (uint256);

    event QuotaConsumed(
        address indexed user,
        address indexed payer,
        uint256 cost,
        uint256 indexed periodId,
        uint256 userUsed,
        uint256 globalUsed
    );
    event QuotaSettled(
        address indexed user,
        address indexed payer,
        uint256 refunded,
        uint256 indexed periodId
    );
    event SponsorshipDenied(address indexed user, string reason);
}
