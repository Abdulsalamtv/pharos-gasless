// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./IWillPayPolicy.sol";

/// @title GaslessExecutor
/// @notice Relayer path for gasless calls: no bundler needed.
/// @dev A gasless user signs an EIP-712 `SponsoredCall` (target, value, data,
/// nonce, deadline, maxGasCost). Any relayer — in practice the sponsor's
/// guard service — submits it on-chain. The executor:
///   1. verifies the signature, nonce and deadline;
///   2. calls `policy.consume(...)` BEFORE executing, so a call that would
///      exceed the quota REVERTS on-chain (quota protection, provable);
///   3. executes the call to the target;
///   4. measures the gas actually used and calls `policy.settle(...)` to
///      refund unused quota.
/// The relayer pays the gas for the wrapping transaction; the policy caps
/// how much gas any one user can consume per period, so the relayer's
/// exposure is bounded. This is the path the demo app uses, because it
/// needs no bundler on Atlantic Testnet.
contract GaslessExecutor {
    IWillPayPolicy public immutable policy;
    address public owner;

    bytes32 public constant SPONSORED_CALL_TYPEHASH =
        keccak256("SponsoredCall(address user,address target,uint256 value,bytes data,uint256 nonce,uint256 deadline,uint256 maxGasCost)");

    bytes32 public immutable domainSeparator;

    struct SponsoredCall {
        address user;
        address target;
        uint256 value;
        bytes data;
        uint256 nonce;
        uint256 deadline;
        uint256 maxGasCost;
    }

    mapping(address => uint256) public nonces;

    event GaslessExecuted(
        address indexed user,
        address indexed target,
        bool success,
        uint256 gasUsed,
        uint256 refunded,
        bytes32 callHash
    );
    event ExecutorFunded(address indexed from, uint256 amount);
    event ExecutorWithdrawn(address indexed to, uint256 amount);

    error BadSignature();
    error BadNonce();
    error Expired();
    error CallFailed(bytes reason);
    error NotOwner();

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(address _policy) {
        policy = IWillPayPolicy(_policy);
        owner = msg.sender;
        domainSeparator = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes("GaslessExecutor")),
                keccak256(bytes("1")),
                block.chainid,
                address(this)
            )
        );
    }

    receive() external payable {
        emit ExecutorFunded(msg.sender, msg.value);
    }

    function withdraw(address payable to, uint256 amount) external onlyOwner {
        (bool ok, ) = to.call{value: amount}("");
        require(ok, "withdraw failed");
        emit ExecutorWithdrawn(to, amount);
    }

    function hashCall(SponsoredCall calldata call) public view returns (bytes32) {
        return keccak256(
            abi.encodePacked(
                "\x19\x01",
                domainSeparator,
                keccak256(
                    abi.encode(
                        SPONSORED_CALL_TYPEHASH,
                        call.user,
                        call.target,
                        call.value,
                        keccak256(call.data),
                        call.nonce,
                        call.deadline,
                        call.maxGasCost
                    )
                )
            )
        );
    }

    /// @notice Execute a sponsored call. Callable by anyone (the relayer);
    /// the gas is paid by the relayer, the quota is enforced by the policy.
    function execute(SponsoredCall calldata call, bytes calldata signature) external returns (bool success) {
        if (block.timestamp > call.deadline) revert Expired();
        if (call.nonce != nonces[call.user]) revert BadNonce();
        bytes32 callHash = hashCall(call);
        address signer = _recover(callHash, signature);
        if (signer != call.user) revert BadSignature();

        bytes4 selector = call.data.length >= 4 ? bytes4(call.data[:4]) : bytes4(0);

        // 1. Book the quota FIRST. Reverts when the policy denies it.
        policy.consume(call.user, call.target, selector, call.maxGasCost);
        nonces[call.user] += 1;

        // 2. Execute the user's call, appending the user address so
        // EIP-2771-style targets can attribute the call to the gasless
        // user instead of this executor (trailing calldata is ignored by
        // standard ABI decoding).
        uint256 gasBefore = gasleft();
        bytes memory ret;
        (success, ret) = call.target.call{value: call.value}(abi.encodePacked(call.data, call.user));
        uint256 gasUsed = gasBefore - gasleft();
        // Charge the executor's gas accounting at the tx gas price so the
        // booked wei matches what the relayer actually paid (approx: the
        // wrapping tx overhead is the relayer's, not the user's).
        uint256 actualCost = gasUsed * tx.gasprice;

        // 3. Refund unused quota.
        policy.settle(call.user, call.maxGasCost, actualCost);
        uint256 refunded = call.maxGasCost > actualCost ? call.maxGasCost - actualCost : 0;

        emit GaslessExecuted(call.user, call.target, success, gasUsed, refunded, callHash);
        if (!success) revert CallFailed(ret);
        return true;
    }

    function _recover(bytes32 digest, bytes calldata signature) internal pure returns (address) {
        require(signature.length == 65, "bad sig length");
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := calldataload(signature.offset)
            s := calldataload(add(signature.offset, 32))
            v := byte(0, calldataload(add(signature.offset, 64)))
        }
        if (v < 27) v += 27;
        require(v == 27 || v == 28, "bad v");
        // Reject malleable signatures (s must be in the lower half).
        require(
            uint256(s) <= 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0,
            "malleable signature"
        );
        return ecrecover(digest, v, r, s);
    }
}
