// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/WillPayPolicy.sol";
import "../src/GaslessBoard.sol";

contract WillPayPolicyTest is Test {
    WillPayPolicy policy;
    GaslessBoard board;

    address owner = address(0xA11CE);
    address payer = address(0xBEEF);
    address user = address(0xCAFE);
    address stranger = address(0xDEAD);

    uint256 constant PERIOD = 1 days;
    uint256 constant USER_CAP = 1 ether; // 1 PHRS of gas per user per day
    uint256 constant GLOBAL_CAP = 10 ether;
    uint256 constant MAX_GAS_PRICE = 100 gwei;
    uint256 constant MAX_GAS_PER_CALL = 500_000;

    bytes4 constant POST_SELECTOR = GaslessBoard.post.selector;
    bytes4 constant INC_SELECTOR = GaslessBoard.increment.selector;

    function setUp() public {
        vm.startPrank(owner);
        policy = new WillPayPolicy(PERIOD, USER_CAP, GLOBAL_CAP, MAX_GAS_PRICE, MAX_GAS_PER_CALL);
        board = new GaslessBoard(address(0)); // no trusted forwarder in this test
        policy.setTarget(address(board), true);
        policy.setSelector(POST_SELECTOR, true);
        policy.setSelector(INC_SELECTOR, true);
        policy.setPayer(payer, true);
        vm.stopPrank();
    }

    function testWillPayApprovesCleanCall() public view {
        (bool ok, uint256 cost, string memory reason) =
            policy.willPay(user, address(board), INC_SELECTOR, 100_000, 10 gwei);
        assertTrue(ok);
        assertEq(cost, 100_000 * 10 gwei);
        assertEq(reason, "OK");
    }

    function testWillPayDeniesUnlistedTarget() public view {
        (bool ok,, string memory reason) =
            policy.willPay(user, address(0x1234), INC_SELECTOR, 100_000, 10 gwei);
        assertFalse(ok);
        assertEq(reason, "TARGET_NOT_ALLOWED");
    }

    function testWillPayDeniesUnlistedSelector() public view {
        (bool ok,, string memory reason) =
            policy.willPay(user, address(board), bytes4(0xdeadbeef), 100_000, 10 gwei);
        assertFalse(ok);
        assertEq(reason, "SELECTOR_NOT_ALLOWED");
    }

    function testWillPayDeniesHighGasPrice() public view {
        (bool ok,, string memory reason) =
            policy.willPay(user, address(board), INC_SELECTOR, 100_000, 101 gwei);
        assertFalse(ok);
        assertEq(reason, "GAS_PRICE_TOO_HIGH");
    }

    function testWillPayDeniesHighGasLimit() public view {
        (bool ok,, string memory reason) =
            policy.willPay(user, address(board), INC_SELECTOR, 500_001, 10 gwei);
        assertFalse(ok);
        assertEq(reason, "GAS_LIMIT_TOO_HIGH");
    }

    function testConsumeBooksQuotaAndDeniesOverCap() public {
        vm.startPrank(payer);
        // Book the whole user cap in one go.
        assertTrue(policy.consume(user, address(board), INC_SELECTOR, USER_CAP));
        assertEq(policy.userUsage(policy.periodId(), user), USER_CAP);
        // Any further spend in this period must revert.
        vm.expectRevert(abi.encodeWithSelector(WillPayPolicy.Denied.selector, "USER_CAP_EXCEEDED"));
        policy.consume(user, address(board), INC_SELECTOR, 1);
        vm.stopPrank();
    }

    function testConsumeRejectsNonPayer() public {
        vm.startPrank(stranger);
        vm.expectRevert(WillPayPolicy.NotPayer.selector);
        policy.consume(user, address(board), INC_SELECTOR, 1);
        vm.stopPrank();
    }

    function testSettleRefundsUnusedQuota() public {
        vm.startPrank(payer);
        policy.consume(user, address(board), INC_SELECTOR, 0.5 ether);
        // Actual cost was only 0.1 ether: 0.4 ether of quota comes back.
        policy.settle(user, 0.5 ether, 0.1 ether);
        assertEq(policy.userUsage(policy.periodId(), user), 0.1 ether);
        vm.stopPrank();
    }

    function testSettleWithNoRefundWhenActualExceedsBooked() public {
        vm.startPrank(payer);
        policy.consume(user, address(board), INC_SELECTOR, 0.1 ether);
        policy.settle(user, 0.1 ether, 0.2 ether); // actual > booked: no-op
        assertEq(policy.userUsage(policy.periodId(), user), 0.1 ether);
        vm.stopPrank();
    }

    function testPeriodRolloverResetsQuota() public {
        vm.startPrank(payer);
        policy.consume(user, address(board), INC_SELECTOR, USER_CAP);
        vm.stopPrank();
        // Move to the next period: the full cap is available again.
        vm.warp(block.timestamp + PERIOD);
        (bool ok,,) = policy.willPay(user, address(board), INC_SELECTOR, 100_000, 10 gwei);
        assertTrue(ok);
        assertEq(policy.userUsage(policy.periodId(), user), 0);
    }

    function testGlobalCapBlocksAcrossUsers() public {
        address user2 = address(0xBEE2);
        vm.startPrank(payer);
        // Each user may spend up to USER_CAP (1 ether), but the global cap
        // is 10 ether, so 10 users can fill it; the 11th is denied.
        for (uint256 i = 0; i < 10; i++) {
            address u = address(uint160(0x1000 + i));
            policy.consume(u, address(board), INC_SELECTOR, USER_CAP);
        }
        vm.expectRevert(abi.encodeWithSelector(WillPayPolicy.Denied.selector, "GLOBAL_CAP_EXCEEDED"));
        policy.consume(user2, address(board), INC_SELECTOR, 1);
        vm.stopPrank();
    }

    function testAllowlistGating() public {
        vm.startPrank(owner);
        policy.setAllowlistEnabled(true);
        policy.setAllowlisted(user, true);
        vm.stopPrank();
        (bool ok,,) = policy.willPay(user, address(board), INC_SELECTOR, 100_000, 10 gwei);
        assertTrue(ok);
        (bool ok2,, string memory reason) =
            policy.willPay(stranger, address(board), INC_SELECTOR, 100_000, 10 gwei);
        assertFalse(ok2);
        assertEq(reason, "NOT_ALLOWLISTED");
    }

    function testPauseBlocksEverything() public {
        vm.prank(owner);
        policy.setPaused(true);
        (bool ok,, string memory reason) =
            policy.willPay(user, address(board), INC_SELECTOR, 100_000, 10 gwei);
        assertFalse(ok);
        assertEq(reason, "PAUSED");
    }

    function testOnlyOwnerCanChangeCaps() public {
        vm.startPrank(stranger);
        vm.expectRevert(WillPayPolicy.NotOwner.selector);
        policy.setCaps(1, 1, 1, 1);
        vm.stopPrank();
    }
}
