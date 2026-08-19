// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PullPayment} from "../primitives/PullPayment.sol";

/// @dev Models Arc USDC's runtime blocklist: transfers to (or from) a blocked
///      address revert. Also models a token that returns false without reverting.
contract MockUSDC {
    mapping(address => uint256) public balanceOf;
    mapping(address => bool) public blocked;
    bool public returnsFalse;

    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function setBlocked(address a, bool b) external { blocked[a] = b; }
    function setReturnsFalse(bool b) external { returnsFalse = b; }

    function transfer(address to, uint256 amount) external returns (bool) {
        // Arc reverts a transfer TO a blocked address at runtime. There is no
        // blocked-SENDER case to model: a blocked address cannot originate any
        // transaction at all, because gas is USDC and paying it is a transfer from
        // a blocked origin. Measured against 0x70997970...79C8 on testnet. Modelling
        // it here would let tests pass that describe scenarios the chain forbids.
        require(!blocked[to], "blocked recipient");
        if (returnsFalse) return false;
        require(balanceOf[msg.sender] >= amount, "insufficient");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract Harness is PullPayment {
    address public immutable token;
    constructor(address t) { token = t; }
    function payoutToken() public view override returns (address) { return token; }
    function payOrCredit(address to, uint256 amount) external returns (bool) {
        return _payOrCredit(to, amount);
    }
}

contract PullPaymentTest is Test {
    MockUSDC usdc;
    Harness h;
    address alice = address(0xA11CE);
    address clean = address(0xC1EA);

    function setUp() public {
        usdc = new MockUSDC();
        h = new Harness(address(usdc));
        usdc.mint(address(h), 1_000_000);
    }

    function test_PushSucceeds() public {
        assertTrue(h.payOrCredit(alice, 100_000));
        assertEq(usdc.balanceOf(alice), 100_000);
        assertEq(h.claimable(alice), 0);
        assertEq(h.totalClaimable(), 0);
    }

    /// @notice The core reason this primitive exists.
    function test_BlockedRecipientCreditsInsteadOfReverting() public {
        usdc.setBlocked(alice, true);
        assertFalse(h.payOrCredit(alice, 100_000));
        assertEq(usdc.balanceOf(alice), 0);
        assertEq(h.claimable(alice), 100_000);
        assertEq(h.totalClaimable(), 100_000);
    }

    function test_TokenReturningFalseIsAFailure() public {
        usdc.setReturnsFalse(true);
        assertFalse(h.payOrCredit(alice, 100_000));
        assertEq(h.claimable(alice), 100_000);
    }

    /// @notice The escape hatch: a blocklisted recipient nominates a clean address.
    function test_WithdrawClaimableToCleanAddress() public {
        usdc.setBlocked(alice, true);
        h.payOrCredit(alice, 100_000);

        vm.prank(alice);
        uint256 got = h.withdrawClaimableTo(clean);

        assertEq(got, 100_000);
        assertEq(usdc.balanceOf(clean), 100_000);
        assertEq(h.claimable(alice), 0);
        assertEq(h.totalClaimable(), 0);
    }

    /// @notice A failed claim must restore state, never trap funds.
    function test_FailedClaimRevertsAndPreservesBalance() public {
        usdc.setBlocked(alice, true);
        h.payOrCredit(alice, 100_000);
        usdc.setBlocked(clean, true);

        vm.prank(alice);
        vm.expectRevert(PullPayment.TransferFailed.selector);
        h.withdrawClaimableTo(clean);

        assertEq(h.claimable(alice), 100_000, "balance must survive a failed claim");
        assertEq(h.totalClaimable(), 100_000);

        // and a retry to a clean address still works
        usdc.setBlocked(clean, false);
        vm.prank(alice);
        h.withdrawClaimableTo(clean);
        assertEq(usdc.balanceOf(clean), 100_000);
    }

    function test_CreditsAccumulate() public {
        usdc.setBlocked(alice, true);
        h.payOrCredit(alice, 40_000);
        h.payOrCredit(alice, 60_000);
        assertEq(h.claimable(alice), 100_000);
        assertEq(h.totalClaimable(), 100_000);
    }

    function test_ZeroAmountIsNoop() public {
        assertTrue(h.payOrCredit(alice, 0));
        assertEq(h.claimable(alice), 0);
        assertEq(h.totalClaimable(), 0);
    }

    function test_ZeroAddressReverts() public {
        vm.expectRevert(PullPayment.ZeroAddress.selector);
        h.payOrCredit(address(0), 100_000);

        vm.prank(alice);
        vm.expectRevert(PullPayment.ZeroAddress.selector);
        h.withdrawClaimableTo(address(0));
    }

    function test_NothingClaimableReverts() public {
        vm.prank(alice);
        vm.expectRevert(PullPayment.NothingClaimable.selector);
        h.withdrawClaimableTo(clean);
    }

    /// @notice Dust donations must never break anything. Native and ERC-20 USDC share
    ///         one ledger on Arc, so anyone can donate; a balance assert would brick this.
    function test_DustDonationIsInert() public {
        usdc.mint(address(h), 1);
        assertTrue(h.payOrCredit(alice, 100_000));
        assertEq(usdc.balanceOf(alice), 100_000);
    }

    function testFuzz_TotalClaimableAccounting(uint96 a, uint96 b) public {
        vm.assume(a > 0 && b > 0);
        vm.assume(uint256(a) + uint256(b) <= 1_000_000);
        usdc.setBlocked(alice, true);
        h.payOrCredit(alice, a);
        h.payOrCredit(alice, b);
        assertEq(h.totalClaimable(), uint256(a) + uint256(b));

        usdc.setBlocked(alice, false);
        vm.prank(alice);
        h.withdrawClaimableTo(alice);
        assertEq(h.totalClaimable(), 0);
    }
}
