// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimelockedAdmin} from "../primitives/TimelockedAdmin.sol";

contract Harness is TimelockedAdmin {
    uint256 public value;
    constructor(address o, uint48 d) TimelockedAdmin(o, d) {}
    function setValue(uint256 v) external onlyOwner timelocked { value = v; }

    /// @dev Deliberately returns a value, to pin the propose-returns-zero behaviour.
    function setValueReturning(uint256 v) external onlyOwner timelocked returns (uint256) {
        value = v;
        return v;
    }
}

contract TimelockedAdminTest is Test {
    Harness h;
    address owner = address(0xA11CE);
    address notOwner = address(0xB0B);
    uint48 constant DELAY = 48 hours;

    function setUp() public { h = new Harness(owner, 0); }

    function _arm() internal {
        vm.prank(owner);
        h.setDelay(DELAY);
    }

    function test_ZeroDelayExecutesImmediately() public {
        vm.prank(owner);
        h.setValue(42);
        assertEq(h.value(), 42);
    }

    function test_FirstCallProposesOnly() public {
        _arm();
        vm.prank(owner);
        h.setValue(42);
        assertEq(h.value(), 0, "must not execute on propose");
        bytes32 id = keccak256(abi.encodeCall(Harness.setValue, (42)));
        assertGt(h.proposedAt(id), 0);
    }

    function test_RevertBeforeEta() public {
        _arm();
        vm.startPrank(owner);
        h.setValue(42);
        vm.warp(block.timestamp + DELAY - 1);
        vm.expectRevert();
        h.setValue(42);
        vm.stopPrank();
    }

    function test_ExecutesAtEta() public {
        _arm();
        vm.startPrank(owner);
        h.setValue(42);
        vm.warp(block.timestamp + DELAY);
        h.setValue(42);
        vm.stopPrank();
        assertEq(h.value(), 42);
    }

    function test_StaleAfterGracePeriod() public {
        _arm();
        vm.startPrank(owner);
        h.setValue(42);
        vm.warp(block.timestamp + DELAY + h.GRACE_PERIOD() + 1);
        vm.expectRevert();
        h.setValue(42);
        vm.stopPrank();
    }

    function test_DifferentArgsAreDifferentProposals() public {
        _arm();
        vm.startPrank(owner);
        h.setValue(42);
        vm.warp(block.timestamp + DELAY);

        // Different argument = different proposal id. This proposes; it must not
        // ride the matured proposal belonging to a different argument.
        h.setValue(99);
        assertEq(h.value(), 0, "different args must not execute a matured proposal");
        assertGt(h.proposedAt(keccak256(abi.encodeCall(Harness.setValue, (99)))), 0);

        // The original proposal is untouched and still executable.
        h.setValue(42);
        assertEq(h.value(), 42);
        vm.stopPrank();
    }

    function test_CancelProposal() public {
        _arm();
        bytes32 id = keccak256(abi.encodeCall(Harness.setValue, (42)));
        vm.startPrank(owner);
        h.setValue(42);
        h.cancelProposal(id);
        assertEq(h.proposedAt(id), 0, "cancel must clear the timer");

        // Cancelling resets the clock: the call after the original eta re-proposes
        // rather than executing. If cancel had not worked, value would be 42 here.
        vm.warp(block.timestamp + DELAY);
        h.setValue(42);
        assertEq(h.value(), 0, "cancelled proposal must not execute");
        assertEq(h.proposedAt(id), block.timestamp, "must have re-proposed");
        vm.stopPrank();
    }

    function test_DelayCannotDecrease() public {
        _arm();
        vm.startPrank(owner);
        h.setDelay(24 hours);
        vm.warp(block.timestamp + DELAY);
        vm.expectRevert(TimelockedAdmin.DelayCannotDecrease.selector);
        h.setDelay(24 hours);
        vm.stopPrank();
    }

    function test_DelayCeiling() public {
        vm.prank(owner);
        vm.expectRevert(TimelockedAdmin.DelayTooLong.selector);
        h.setDelay(31 days);
    }

    function test_PauseIsNeverTimelocked() public {
        _arm();
        vm.prank(owner);
        h.pause();
        assertTrue(h.paused());
        vm.prank(owner);
        h.unpause();
        assertFalse(h.paused());
    }

    function test_OnlyOwner() public {
        vm.prank(notOwner);
        vm.expectRevert();
        h.setValue(42);
        vm.prank(notOwner);
        vm.expectRevert();
        h.pause();
    }

    /// @notice FOOTGUN, pinned: on the propose call the modifier returns early, so a
    ///         timelocked function with a return value silently yields zero. Consumers
    ///         MUST keep timelocked functions void-returning.
    function test_ProposeSilentlyReturnsZero() public {
        _arm();
        vm.startPrank(owner);
        uint256 r = h.setValueReturning(42);
        assertEq(r, 0, "propose returns zero - keep timelocked functions void");
        assertEq(h.value(), 0);

        vm.warp(block.timestamp + DELAY);
        r = h.setValueReturning(42);
        assertEq(r, 42, "execute returns the real value");
        assertEq(h.value(), 42);
        vm.stopPrank();
    }

    function test_TwoStepOwnership() public {
        vm.prank(owner);
        h.transferOwnership(notOwner);
        assertEq(h.owner(), owner, "must not transfer until accepted");
        vm.prank(notOwner);
        h.acceptOwnership();
        assertEq(h.owner(), notOwner);
    }
}
