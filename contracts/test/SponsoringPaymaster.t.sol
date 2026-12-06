// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/WillPayPolicy.sol";
import "../src/SponsoringPaymaster.sol";
import "../src/GaslessBoard.sol";

/// @notice Minimal stand-in for the ERC-4337 EntryPoint: it calls the
/// paymaster exactly the way the real EntryPoint v0.7 would, so the
/// paymaster's validate/postOp logic can be tested without a bundler.
contract MockEntryPoint {
    function validate(
        address paymaster,
        PackedUserOperation calldata userOp,
        bytes32 userOpHash,
        uint256 maxCost
    ) external returns (bytes memory context, uint256 validationData) {
        return IPaymaster(paymaster).validatePaymasterUserOp(userOp, userOpHash, maxCost);
    }

    function postOp(
        address paymaster,
        IPaymaster.PostOpMode mode,
        bytes calldata context,
        uint256 actualGasCost,
        uint256 actualUserOpFeePerGas
    ) external {
        IPaymaster(paymaster).postOp(mode, context, actualGasCost, actualUserOpFeePerGas);
    }
}

contract SponsoringPaymasterTest is Test {
    WillPayPolicy policy;
    SponsoringPaymaster paymaster;
    MockEntryPoint entryPoint;
    GaslessBoard board;

    address owner = address(0xA11CE);
    address user = address(0xCAFE);

    uint256 constant PERIOD = 1 days;
    uint256 constant USER_CAP = 1 ether;
    uint256 constant GLOBAL_CAP = 10 ether;

    function setUp() public {
        vm.startPrank(owner);
        policy = new WillPayPolicy(PERIOD, USER_CAP, GLOBAL_CAP, 100 gwei, 500_000);
        entryPoint = new MockEntryPoint();
        paymaster = new SponsoringPaymaster(address(entryPoint), address(policy));
        board = new GaslessBoard(address(0)); // no trusted forwarder in this test
        policy.setTarget(address(board), true);
        policy.setSelector(GaslessBoard.increment.selector, true);
        policy.setPayer(address(paymaster), true);
        vm.stopPrank();
    }

    function _userOp(uint256 maxCost) internal view returns (PackedUserOperation memory) {
        // paymasterAndData: [20B paymaster][20B target][4B selector]
        bytes memory pmData = abi.encodePacked(
            address(paymaster), address(board), GaslessBoard.increment.selector
        );
        // accountGasLimits: verificationGasLimit (high 128) | callGasLimit (low 128)
        bytes32 accountGasLimits = bytes32((uint256(100_000) << 128) | uint256(200_000));
        // gasFees: maxPriorityFeePerGas (high 128) | maxFeePerGas (low 128)
        bytes32 gasFees = bytes32((uint256(1 gwei) << 128) | uint256(10 gwei));
        return PackedUserOperation({
            sender: user,
            nonce: 0,
            initCode: "",
            callData: abi.encodeWithSelector(GaslessBoard.increment.selector),
            accountGasLimits: accountGasLimits,
            preVerificationGas: 50_000,
            gasFees: gasFees,
            paymasterAndData: pmData,
            signature: ""
        });
    }

    function testValidateBooksQuota() public {
        uint256 maxCost = 0.05 ether;
        PackedUserOperation memory op = _userOp(maxCost);
        (bytes memory context, uint256 validationData) =
            entryPoint.validate(address(paymaster), op, bytes32(0), maxCost);
        assertEq(validationData, 0);
        (address ctxUser, uint256 booked) = abi.decode(context, (address, uint256));
        assertEq(ctxUser, user);
        // The paymaster books the EntryPoint maxCost (the true upper bound).
        assertEq(booked, maxCost);
        assertEq(policy.userUsage(policy.periodId(), user), maxCost);
    }

    function testPostOpSettlesAndRefunds() public {
        uint256 maxCost = 0.05 ether;
        PackedUserOperation memory op = _userOp(maxCost);
        (bytes memory context,) = entryPoint.validate(address(paymaster), op, bytes32(0), maxCost);
        assertEq(policy.userUsage(policy.periodId(), user), maxCost);
        // Actual gas cost was only 0.0005 ether: the rest is refunded.
        entryPoint.postOp(address(paymaster), IPaymaster.PostOpMode.opSucceeded, context, 0.0005 ether, 10 gwei);
        assertEq(policy.userUsage(policy.periodId(), user), 0.0005 ether);
    }

    function testValidateDeniesOverCap() public {
        // Drain the user's quota first via the policy directly.
        vm.prank(address(paymaster));
        policy.consume(user, address(board), GaslessBoard.increment.selector, USER_CAP);
        PackedUserOperation memory op = _userOp(0.05 ether);
        vm.expectRevert(abi.encodeWithSelector(SponsoringPaymaster.PolicyDenied.selector, "USER_CAP_EXCEEDED"));
        entryPoint.validate(address(paymaster), op, bytes32(0), 0.05 ether);
    }

    function testOnlyEntryPointCanCallValidate() public {
        PackedUserOperation memory op = _userOp(0.05 ether);
        vm.expectRevert(SponsoringPaymaster.NotEntryPoint.selector);
        paymaster.validatePaymasterUserOp(op, bytes32(0), 0.05 ether);
    }

    function testOnlyEntryPointCanCallPostOp() public {
        vm.expectRevert(SponsoringPaymaster.NotEntryPoint.selector);
        paymaster.postOp(IPaymaster.PostOpMode.opSucceeded, "", 0, 0);
    }
}
