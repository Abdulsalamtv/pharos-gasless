// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/WillPayPolicy.sol";
import "../src/GaslessExecutor.sol";
import "../src/GaslessBoard.sol";

contract GaslessExecutorTest is Test {
    WillPayPolicy policy;
    GaslessExecutor executor;
    GaslessBoard board;

    address owner = address(0xA11CE);
    address relayer = address(0xBEEF);
    uint256 userPk = 0xC0FFEE;
    address user;

    uint256 constant PERIOD = 1 days;
    uint256 constant USER_CAP = 1 ether;
    uint256 constant GLOBAL_CAP = 10 ether;

    function setUp() public {
        user = vm.addr(userPk);
        vm.startPrank(owner);
        policy = new WillPayPolicy(PERIOD, USER_CAP, GLOBAL_CAP, 100 gwei, 500_000);
        executor = new GaslessExecutor(address(policy));
        board = new GaslessBoard(address(executor));
        policy.setTarget(address(board), true);
        policy.setSelector(GaslessBoard.post.selector, true);
        policy.setSelector(GaslessBoard.increment.selector, true);
        policy.setPayer(address(executor), true);
        vm.stopPrank();
        vm.txGasPrice(10 gwei);
        vm.deal(relayer, 10 ether);
    }

    function _signCall(GaslessExecutor.SponsoredCall memory call) internal view returns (bytes memory) {
        bytes32 digest = executor.hashCall(call);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(userPk, digest);
        return abi.encodePacked(r, s, v);
    }

    function _incrementCall(uint256 maxGasCost) internal view returns (GaslessExecutor.SponsoredCall memory) {
        return GaslessExecutor.SponsoredCall({
            user: user,
            target: address(board),
            value: 0,
            data: abi.encodeWithSelector(GaslessBoard.increment.selector),
            nonce: executor.nonces(user),
            deadline: block.timestamp + 1 hours,
            maxGasCost: maxGasCost
        });
    }

    function testGaslessIncrementWorksWithNoUserFunds() public {
        // The user holds zero native tokens; the relayer submits and pays.
        assertEq(user.balance, 0);
        GaslessExecutor.SponsoredCall memory call = _incrementCall(0.01 ether);
        bytes memory sig = _signCall(call);
        vm.prank(relayer);
        bool ok = executor.execute(call, sig);
        assertTrue(ok);
        assertEq(board.counter(), 1);
        // Quota was consumed on-chain (and partially refunded by settle).
        uint256 used = policy.userUsage(policy.periodId(), user);
        assertGt(used, 0);
        assertLe(used, 0.01 ether);
    }

    function testGaslessPostWorks() public {
        GaslessExecutor.SponsoredCall memory call = GaslessExecutor.SponsoredCall({
            user: user,
            target: address(board),
            value: 0,
            data: abi.encodeWithSelector(GaslessBoard.post.selector, "hello gasless world"),
            nonce: executor.nonces(user),
            deadline: block.timestamp + 1 hours,
            maxGasCost: 0.01 ether
        });
        bytes memory sig = _signCall(call);
        vm.prank(relayer);
        executor.execute(call, sig);
        assertEq(board.postCount(), 1);
        (address author, string memory message,) = board.getPost(0);
        assertEq(author, user);
        assertEq(message, "hello gasless world");
    }

    function testQuotaExceededReverts() public {
        // Fill the user's whole quota first (booked directly as the
        // executor, the authorised payer) — the sponsored call must then
        // revert on-chain and the board must not change.
        vm.prank(address(executor));
        policy.consume(user, address(board), GaslessBoard.increment.selector, USER_CAP);
        GaslessExecutor.SponsoredCall memory small = _incrementCall(0.001 ether);
        bytes memory sigSmall = _signCall(small);
        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(WillPayPolicy.Denied.selector, "USER_CAP_EXCEEDED"));
        executor.execute(small, sigSmall);
        assertEq(board.counter(), 0); // the denied call did not execute
    }

    function testReplayIsRejected() public {
        GaslessExecutor.SponsoredCall memory call = _incrementCall(0.01 ether);
        bytes memory sig = _signCall(call);
        vm.prank(relayer);
        executor.execute(call, sig);
        // Same signed call again: nonce already used.
        vm.prank(relayer);
        vm.expectRevert(GaslessExecutor.BadNonce.selector);
        executor.execute(call, sig);
    }

    function testExpiredCallIsRejected() public {
        GaslessExecutor.SponsoredCall memory call = _incrementCall(0.01 ether);
        call.deadline = block.timestamp - 1;
        bytes memory sig = _signCall(call);
        vm.prank(relayer);
        vm.expectRevert(GaslessExecutor.Expired.selector);
        executor.execute(call, sig);
    }

    function testWrongSignerIsRejected() public {
        GaslessExecutor.SponsoredCall memory call = _incrementCall(0.01 ether);
        // Sign with a different key.
        bytes32 digest = executor.hashCall(call);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(0xBAD, digest);
        bytes memory sig = abi.encodePacked(r, s, v);
        vm.prank(relayer);
        vm.expectRevert(GaslessExecutor.BadSignature.selector);
        executor.execute(call, sig);
    }

    function testDisallowedTargetIsRejected() public {
        GaslessExecutor.SponsoredCall memory call = GaslessExecutor.SponsoredCall({
            user: user,
            target: address(0x1234), // not allowlisted on the policy
            value: 0,
            data: abi.encodeWithSelector(GaslessBoard.increment.selector),
            nonce: executor.nonces(user),
            deadline: block.timestamp + 1 hours,
            maxGasCost: 0.01 ether
        });
        bytes memory sig = _signCall(call);
        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(WillPayPolicy.Denied.selector, "TARGET_NOT_ALLOWED"));
        executor.execute(call, sig);
    }
}
