// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./IWillPayPolicy.sol";

/// @title ERC-4337 v0.7 minimal interfaces (vendored)
/// @dev Minimal subset of the official @account-abstraction/contracts v0.7
/// interfaces, vendored so this repo compiles without external dependencies.
/// For a production deployment, replace with the official package.
/// EntryPoint v0.7 on Pharos Atlantic Testnet (canonical, per docs):
/// 0x0000000071727De22E5E9d8BAf0edAc6f37da032
struct PackedUserOperation {
    address sender;
    uint256 nonce;
    bytes initCode;
    bytes callData;
    bytes32 accountGasLimits; // verificationGasLimit (high 128) | callGasLimit (low 128)
    uint256 preVerificationGas;
    bytes32 gasFees; // maxPriorityFeePerGas (high 128) | maxFeePerGas (low 128)
    bytes paymasterAndData;
    bytes signature;
}

interface IEntryPointMinimal {
    function depositTo(address account) external payable;
    function withdrawTo(address payable withdrawAddress, uint256 amount) external;
    function balanceOf(address account) external view returns (uint256);
}

interface IPaymaster {
    enum PostOpMode {
        opSucceeded,
        opReverted,
        postOpReverted
    }

    function validatePaymasterUserOp(
        PackedUserOperation calldata userOp,
        bytes32 userOpHash,
        uint256 maxCost
    ) external returns (bytes memory context, uint256 validationData);

    function postOp(
        PostOpMode mode,
        bytes calldata context,
        uint256 actualGasCost,
        uint256 actualUserOpFeePerGas
    ) external;
}

/// @title SponsoringPaymaster
/// @notice ERC-4337 v0.7 paymaster that sponsors UserOperations only when the
/// attached WillPayPolicy approves them, and books the gas against the
/// policy quota on-chain.
/// @dev Flow:
///   1. The user (or their bundler) builds a UserOperation whose
///      `paymasterAndData` is: <20-byte paymaster address>
///      <32-byte target> <4-byte selector>. The guard CLI builds this.
///   2. EntryPoint calls `validatePaymasterUserOp`. We decode the declared
///      target/selector, run the policy `willPay` check, then `consume`
///      the max cost against the user's quota. A denied policy REVERTS here,
///      so the UserOp is rejected before any gas is spent.
///   3. EntryPoint executes the UserOperation, paying gas from this
///      paymaster's EntryPoint deposit.
///   4. EntryPoint calls `postOp`, where we `settle` the booked cost
///      against the actual gas cost, refunding unused quota.
/// @dev LIMITATION (documented honestly): the declared target/selector in
/// `paymasterAndData` is taken on trust — the paymaster cannot cheaply
/// verify it matches the smart account's inner `execute()` call. The HARD
/// protection is the gas-cost cap: no UserOp can ever cost the sponsor more
/// than the `maxCost` booked against the quota, whatever it calls. A strict
/// deployment would additionally decode the account's `execute()` calldata;
/// see README.md.
contract SponsoringPaymaster is IPaymaster {
    IEntryPointMinimal public immutable entryPoint;
    IWillPayPolicy public immutable policy;
    address public owner;

    event PaymasterValidated(address indexed user, address indexed target, uint256 maxCost);
    event PaymasterSettled(address indexed user, uint256 actualCost, uint256 refunded);

    error NotEntryPoint();
    error NotOwner();
    error PolicyDenied(string reason);

    modifier onlyEntryPoint() {
        if (msg.sender != address(entryPoint)) revert NotEntryPoint();
        _;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(address _entryPoint, address _policy) {
        entryPoint = IEntryPointMinimal(_entryPoint);
        policy = IWillPayPolicy(_policy);
        owner = msg.sender;
    }

    receive() external payable {}

    /// @notice Deposit native gas tokens into the EntryPoint for this paymaster.
    function deposit() external payable onlyOwner {
        entryPoint.depositTo{value: msg.value}(address(this));
    }

    /// @notice Withdraw this paymaster's EntryPoint deposit.
    function withdrawTo(address payable to, uint256 amount) external onlyOwner {
        entryPoint.withdrawTo(to, amount);
    }

    function getDeposit() external view returns (uint256) {
        return entryPoint.balanceOf(address(this));
    }

    /// @dev Decode the declared target/selector from paymasterAndData.
    /// Layout: [20B paymaster][20B target][4B selector].
    function _decodeTarget(PackedUserOperation calldata userOp)
        internal
        pure
        returns (address target, bytes4 selector)
    {
        bytes calldata pmData = userOp.paymasterAndData;
        require(pmData.length >= 44, "bad paymasterAndData");
        target = address(bytes20(pmData[20:40]));
        selector = bytes4(pmData[40:44]);
    }

    /// @dev Total gas the UserOp can consume and the fee per gas.
    function _gasTerms(PackedUserOperation calldata userOp)
        internal
        pure
        returns (uint256 totalGas, uint256 maxFeePerGas)
    {
        uint256 verificationGasLimit = uint256(uint256(userOp.accountGasLimits) >> 128);
        uint256 callGasLimit = uint256(uint128(uint256(userOp.accountGasLimits)));
        totalGas = verificationGasLimit + callGasLimit + userOp.preVerificationGas;
        maxFeePerGas = uint256(uint128(uint256(userOp.gasFees)));
    }

    function validatePaymasterUserOp(
        PackedUserOperation calldata userOp,
        bytes32 /* userOpHash */,
        uint256 maxCost
    ) external onlyEntryPoint returns (bytes memory context, uint256 validationData) {
        (address target, bytes4 selector) = _decodeTarget(userOp);
        (uint256 totalGas, uint256 maxFeePerGas) = _gasTerms(userOp);
        (bool approved,, string memory reason) =
            policy.willPay(userOp.sender, target, selector, totalGas, maxFeePerGas);
        if (!approved) revert PolicyDenied(reason);
        // Book the EntryPoint's maxCost (true upper bound incl. paymaster
        // overhead). `consume` re-checks the caps with it, so a UserOp is
        // rejected slightly early rather than ever over-booking.
        policy.consume(userOp.sender, target, selector, maxCost);
        emit PaymasterValidated(userOp.sender, target, maxCost);
        return (abi.encode(userOp.sender, maxCost), 0);
    }

    function postOp(
        PostOpMode /* mode */,
        bytes calldata context,
        uint256 actualGasCost,
        uint256 /* actualUserOpFeePerGas */
    ) external onlyEntryPoint {
        (address user, uint256 booked) = abi.decode(context, (address, uint256));
        policy.settle(user, booked, actualGasCost);
        uint256 refunded = booked > actualGasCost ? booked - actualGasCost : 0;
        emit PaymasterSettled(user, actualGasCost, refunded);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "zero owner");
        owner = newOwner;
    }
}
