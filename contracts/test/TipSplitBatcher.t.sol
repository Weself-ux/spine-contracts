// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TipSplitBatcher} from "../executor/TipSplitBatcher.sol";
import {PullPayment} from "../primitives/PullPayment.sol";
import {TimelockedAdmin} from "../primitives/TimelockedAdmin.sol";

/// @dev Models Arc USDC blocklist accurately: blocked RECIPIENT reverts transfer.
///      Blocked senders cannot originate transactions on Arc (gas is USDC).
contract MockSplitUSDC {
    mapping(address => uint256) public balanceOf;
    mapping(address => bool) public blocked;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setBlocked(address account, bool isBlocked) external {
        blocked[account] = isBlocked;
    }

    function move(address from, address to, uint256 amount) external {
        require(!blocked[to], "Blocked recipient");
        require(balanceOf[from] >= amount, "insufficient");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(!blocked[to], "Blocked recipient");
        require(balanceOf[msg.sender] >= amount, "insufficient");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MockSplitPermit2 {
    mapping(address => mapping(address => mapping(address => uint160))) public allow;

    function setAllowance(address owner, address token, address spender, uint160 amt) external {
        allow[owner][token][spender] = amt;
    }

    function transferFrom(address from, address to, uint160 amount, address token) external {
        uint160 a = allow[from][token][msg.sender];
        require(a >= amount, "InsufficientAllowance");
        allow[from][token][msg.sender] = a - amount;
        MockSplitUSDC(token).move(from, to, amount);
    }
}

contract TipSplitBatcherTest is Test {
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address constant USDC    = 0x3600000000000000000000000000000000000000;

    TipSplitBatcher batcher;
    address owner   = address(0xA11CE);
    address keeper  = address(0x4EE9);
    address primary = address(0xC001);
    address co1     = address(0xC002);
    address co2     = address(0xC003);
    address co3     = address(0xC004);

    function setUp() public {
        vm.warp(1_780_000_000);
        vm.etch(USDC, address(new MockSplitUSDC()).code);
        vm.etch(PERMIT2, address(new MockSplitPermit2()).code);

        batcher = new TipSplitBatcher(owner, 0, 500_000_000); // 500 USDC daily limit
        vm.prank(owner);
        batcher.setKeeper(keeper, true);

        MockSplitUSDC(USDC).mint(primary, 1_000_000_000); // 1,000 USDC
        MockSplitPermit2(PERMIT2).setAllowance(primary, USDC, address(batcher), 1_000_000_000);
    }

    function _rule(TipSplitBatcher.SplitShare[] memory shares)
        internal
        view
        returns (TipSplitBatcher.SplitRule memory)
    {
        return TipSplitBatcher.SplitRule({
            primary: primary,
            cohosts: shares,
            maxPerExecution: 500_000_000,
            maxTotal: 1_000_000_000,
            expiry: uint64(block.timestamp + 30 days),
            salt: 0
        });
    }

    function _twoCohosts(uint16 bps1, uint16 bps2)
        internal
        view
        returns (TipSplitBatcher.SplitRule memory)
    {
        TipSplitBatcher.SplitShare[] memory shares = new TipSplitBatcher.SplitShare[](2);
        shares[0] = TipSplitBatcher.SplitShare({recipient: co1, bps: bps1});
        shares[1] = TipSplitBatcher.SplitShare({recipient: co2, bps: bps2});
        return _rule(shares);
    }

    function test_RegisterAndExecuteMultiCohostSplit() public {
        TipSplitBatcher.SplitRule memory r = _twoCohosts(2500, 1500); // 25% + 15% = 40%; primary keeps 60%
        vm.prank(primary);
        bytes32 h = batcher.registerSplitRule(r);

        bytes32 idem = keccak256(abi.encodePacked(h, bytes32(uint256(1)), uint256(0)));
        vm.prank(keeper);
        uint256 totalOut = batcher.executeSplit(r, 94_000_000, idem); // $94 net tip

        // 25% of 94 = 23.50; 15% of 94 = 14.10; totalOut = 37.60; primary retains 56.40
        assertEq(totalOut, 37_600_000);
        assertEq(MockSplitUSDC(USDC).balanceOf(co1), 23_500_000);
        assertEq(MockSplitUSDC(USDC).balanceOf(co2), 14_100_000);
        assertEq(MockSplitUSDC(USDC).balanceOf(primary), 1_000_000_000 - 37_600_000);
        assertEq(MockSplitUSDC(USDC).balanceOf(address(batcher)), 0);
    }

    function test_RoundingDustStaysWithPrimaryCreator() public {
        // 3 co-hosts at 3333 bps each (9999 bps total; primary keeps 1 bps + all rounding dust)
        TipSplitBatcher.SplitShare[] memory shares = new TipSplitBatcher.SplitShare[](3);
        shares[0] = TipSplitBatcher.SplitShare({recipient: co1, bps: 3333});
        shares[1] = TipSplitBatcher.SplitShare({recipient: co2, bps: 3333});
        shares[2] = TipSplitBatcher.SplitShare({recipient: co3, bps: 3333});
        TipSplitBatcher.SplitRule memory r = _rule(shares);

        vm.prank(primary);
        bytes32 h = batcher.registerSplitRule(r);

        vm.prank(keeper);
        uint256 totalOut = batcher.executeSplit(r, 1_000_001, keccak256(abi.encode(h, 1)));

        // Each co-host gets floor(1_000_001 * 3333 / 10_000) = 333_300
        assertEq(MockSplitUSDC(USDC).balanceOf(co1), 333_300);
        assertEq(MockSplitUSDC(USDC).balanceOf(co2), 333_300);
        assertEq(MockSplitUSDC(USDC).balanceOf(co3), 333_300);
        assertEq(totalOut, 999_900);
        // Contract retains zero unallocated dust
        assertEq(MockSplitUSDC(USDC).balanceOf(address(batcher)), 0);
    }

    function test_BlocklistedCohostIsIsolatedAndOthersStillPaid() public {
        TipSplitBatcher.SplitRule memory r = _twoCohosts(2500, 1500);
        vm.prank(primary);
        bytes32 h = batcher.registerSplitRule(r);

        // Block co2 on Arc USDC
        MockSplitUSDC(USDC).setBlocked(co2, true);

        vm.prank(keeper);
        batcher.executeSplit(r, 100_000_000, keccak256(abi.encode(h, 1)));

        // co1 paid immediately; co2 preserved in PullPayment.claimable
        assertEq(MockSplitUSDC(USDC).balanceOf(co1), 25_000_000);
        assertEq(MockSplitUSDC(USDC).balanceOf(co2), 0);
        assertEq(batcher.claimable(co2), 15_000_000);
        assertEq(batcher.totalClaimable(), 15_000_000);
        assertEq(MockSplitUSDC(USDC).balanceOf(address(batcher)), 15_000_000);

        // Once block lifts, co2 withdraws preserved balance cleanly
        MockSplitUSDC(USDC).setBlocked(co2, false);
        vm.prank(co2);
        uint256 claimed = batcher.withdrawClaimableTo(co2);
        assertEq(claimed, 15_000_000);
        assertEq(MockSplitUSDC(USDC).balanceOf(co2), 15_000_000);
        assertEq(batcher.claimable(co2), 0);
        assertEq(batcher.totalClaimable(), 0);
    }

    function test_EnforcesMax8CohostsAndValidationGuards() public {
        // 0 co-hosts rejected
        TipSplitBatcher.SplitShare[] memory empty = new TipSplitBatcher.SplitShare[](0);
        TipSplitBatcher.SplitRule memory rEmpty = _rule(empty);
        vm.prank(primary);
        vm.expectRevert(TipSplitBatcher.InvalidCohostCount.selector);
        batcher.registerSplitRule(rEmpty);

        // 9 co-hosts rejected
        TipSplitBatcher.SplitShare[] memory nine = new TipSplitBatcher.SplitShare[](9);
        for (uint160 i = 0; i < 9; i++) {
            nine[i] = TipSplitBatcher.SplitShare({recipient: address(0x1000 + i), bps: 500});
        }
        TipSplitBatcher.SplitRule memory rNine = _rule(nine);
        vm.prank(primary);
        vm.expectRevert(TipSplitBatcher.InvalidCohostCount.selector);
        batcher.registerSplitRule(rNine);

        // Exactly 8 co-hosts succeeds
        TipSplitBatcher.SplitShare[] memory eight = new TipSplitBatcher.SplitShare[](8);
        for (uint160 i = 0; i < 8; i++) {
            eight[i] = TipSplitBatcher.SplitShare({recipient: address(0x2000 + i), bps: 1000});
        }
        TipSplitBatcher.SplitRule memory rEight = _rule(eight);
        vm.prank(primary);
        batcher.registerSplitRule(rEight);

        // Sum >= 10_000 rejected (primary must keep positive remainder)
        TipSplitBatcher.SplitRule memory rFull = _twoCohosts(5000, 5000);
        vm.prank(primary);
        vm.expectRevert(TipSplitBatcher.TotalBpsTooHigh.selector);
        batcher.registerSplitRule(rFull);

        // Duplicate co-host rejected
        TipSplitBatcher.SplitShare[] memory dup = new TipSplitBatcher.SplitShare[](2);
        dup[0] = TipSplitBatcher.SplitShare({recipient: co1, bps: 1000});
        dup[1] = TipSplitBatcher.SplitShare({recipient: co1, bps: 500});
        TipSplitBatcher.SplitRule memory rDup = _rule(dup);
        vm.prank(primary);
        vm.expectRevert(TipSplitBatcher.DuplicateCohost.selector);
        batcher.registerSplitRule(rDup);

        // Self-split rejected
        TipSplitBatcher.SplitShare[] memory selfShare = new TipSplitBatcher.SplitShare[](1);
        selfShare[0] = TipSplitBatcher.SplitShare({recipient: primary, bps: 1000});
        TipSplitBatcher.SplitRule memory rSelf = _rule(selfShare);
        vm.prank(primary);
        vm.expectRevert(TipSplitBatcher.SelfSplitNotAllowed.selector);
        batcher.registerSplitRule(rSelf);

        // Zero address reuses PullPayment.ZeroAddress
        TipSplitBatcher.SplitShare[] memory zeroShare = new TipSplitBatcher.SplitShare[](1);
        zeroShare[0] = TipSplitBatcher.SplitShare({recipient: address(0), bps: 1000});
        TipSplitBatcher.SplitRule memory rZero = _rule(zeroShare);
        vm.prank(primary);
        vm.expectRevert(PullPayment.ZeroAddress.selector);
        batcher.registerSplitRule(rZero);
    }

    function test_IdempotencyReplayRejectedAndRevokeWorksWhilePaused() public {
        TipSplitBatcher.SplitRule memory r = _twoCohosts(2000, 1000);
        vm.prank(primary);
        bytes32 h = batcher.registerSplitRule(r);

        bytes32 idem = keccak256("tip-tx-1:0");
        vm.prank(keeper);
        batcher.executeSplit(r, 10_000_000, idem);

        // Replay reverts
        vm.prank(keeper);
        vm.expectRevert(TipSplitBatcher.Replay.selector);
        batcher.executeSplit(r, 10_000_000, idem);

        // Pause system -> user can STILL revoke their split rule
        vm.prank(owner);
        batcher.pause();

        vm.prank(primary);
        batcher.revokeSplitRule(h);

        // Unpause -> revoked rule stays permanently blocked
        vm.prank(owner);
        batcher.unpause();

        vm.prank(keeper);
        vm.expectRevert(TipSplitBatcher.SplitRuleRevokedError.selector);
        batcher.executeSplit(r, 10_000_000, keccak256("tip-tx-2:0"));

        // Re-registering identical revoked rule reverts (must increment salt)
        vm.prank(primary);
        vm.expectRevert(TipSplitBatcher.AlreadyRegistered.selector);
        batcher.registerSplitRule(r);
    }

    function test_VelocityCapAndDustDonationInert() public {
        TipSplitBatcher.SplitRule memory r = _twoCohosts(2500, 2500); // 50% total
        vm.prank(primary);
        bytes32 h = batcher.registerSplitRule(r);

        // Stray dust donated directly to batcher does not brick execution
        MockSplitUSDC(USDC).mint(address(batcher), 777);

        // $1,000 net -> $500 split hits dailyLimit exactly -> succeeds
        vm.prank(keeper);
        batcher.executeSplit(r, 1_000_000_000, keccak256(abi.encode(h, 1)));

        // Any further execution same UTC day reverts VelocityExceeded
        MockSplitUSDC(USDC).mint(primary, 10_000_000);
        MockSplitPermit2(PERMIT2).setAllowance(primary, USDC, address(batcher), 10_000_000);
        vm.prank(keeper);
        vm.expectRevert(TipSplitBatcher.VelocityExceeded.selector);
        batcher.executeSplit(r, 10_000_000, keccak256(abi.encode(h, 2)));

        // Next UTC day resets velocity
        vm.warp(block.timestamp + 1 days);
        vm.prank(keeper);
        batcher.executeSplit(r, 10_000_000, keccak256(abi.encode(h, 2)));
    }

    function test_RenounceDisabledInheritedFromTimelockedAdmin() public {
        vm.prank(owner);
        vm.expectRevert(TimelockedAdmin.RenounceDisabled.selector);
        batcher.renounceOwnership();
    }

    function testFuzz_SplitConservationAndZeroDustInContract(
        uint64 netTip,
        uint16 rawBps1,
        uint16 rawBps2,
        bool blockSecond
    ) public {
        uint256 tip = bound(uint256(netTip), 10_000, 500_000_000);
        uint16 bps1 = uint16(bound(uint256(rawBps1), 1, 4999));
        uint16 bps2 = uint16(bound(uint256(rawBps2), 1, 4999));

        TipSplitBatcher.SplitRule memory r = _twoCohosts(bps1, bps2);
        vm.prank(primary);
        bytes32 h = batcher.registerSplitRule(r);

        if (blockSecond) {
            MockSplitUSDC(USDC).setBlocked(co2, true);
        }

        uint256 primaryBefore = MockSplitUSDC(USDC).balanceOf(primary);
        vm.prank(keeper);
        uint256 totalOut = batcher.executeSplit(r, tip, keccak256(abi.encode(h, tip, bps1, bps2)));

        uint256 expected1 = (tip * bps1) / 10_000;
        uint256 expected2 = (tip * bps2) / 10_000;
        assertEq(totalOut, expected1 + expected2);
        assertLe(totalOut, tip);
        assertEq(MockSplitUSDC(USDC).balanceOf(primary), primaryBefore - totalOut);
        assertEq(MockSplitUSDC(USDC).balanceOf(co1), expected1);

        if (blockSecond) {
            assertEq(MockSplitUSDC(USDC).balanceOf(co2), 0);
            assertEq(batcher.claimable(co2), expected2);
            assertEq(MockSplitUSDC(USDC).balanceOf(address(batcher)), expected2);
        } else {
            assertEq(MockSplitUSDC(USDC).balanceOf(co2), expected2);
            assertEq(MockSplitUSDC(USDC).balanceOf(address(batcher)), 0);
        }
    }
}
