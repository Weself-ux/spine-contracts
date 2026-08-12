// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ReferenceVaultFactory, ReferenceVault} from "../reference/ReferenceVaultFactory.sol";

contract ReferenceVaultFactoryTest is Test {
    ReferenceVaultFactory f;
    address alice = address(0xA11CE);
    address mallory = address(0x4A11);
    bytes32 constant WID = keccak256("weself_id:alice");

    function setUp() public { f = new ReferenceVaultFactory(); }

    function _bind(address who) internal returns (bytes32 id) {
        vm.prank(who);
        f.bind(WID);
        id = f.idFor(WID, who);
    }

    /// @notice THE VULNERABILITY. An unbound id must never deploy: owner would be
    ///         address(0), initialise() is one-shot, and funds would be stranded
    ///         forever at a deterministic address anyone can compute from public data.
    function test_EnsureVaultRevertsWhenUnbound() public {
        bytes32 id = f.idFor(WID, alice);
        vm.prank(mallory);
        vm.expectRevert(ReferenceVaultFactory.NotBound.selector);
        f.ensureVault(id);
    }

    function test_MalloryCannotPreDeployAliceVault() public {
        bytes32 aliceId = f.idFor(WID, alice);
        vm.prank(mallory);
        vm.expectRevert(ReferenceVaultFactory.NotBound.selector);
        f.ensureVault(aliceId);

        bytes32 id = _bind(alice);
        assertEq(id, aliceId);
        address v = f.ensureVault(id);
        assertEq(ReferenceVault(payable(v)).owner(), alice, "owner must be alice");
    }

    /// @notice Owner is in the salt, so a squatter gets a different address entirely.
    function test_SameWeselfIdDifferentOwnersDifferentVaults() public {
        bytes32 a = _bind(alice);
        bytes32 m = _bind(mallory);
        assertTrue(a != m);
        assertTrue(f.predictVault(a) != f.predictVault(m));
        assertFalse(f.isSoleOwner(a, mallory));
        assertFalse(f.isSoleOwner(m, alice));
    }

    function test_PredictMatchesDeployed() public {
        bytes32 id = _bind(alice);
        address predicted = f.predictVault(id);
        assertEq(f.ensureVault(id), predicted);
    }

    /// @notice The spine watches addresses before they exist. Must never revert.
    function test_PredictDoesNotRevertForUnknownId() public view {
        f.predictVault(keccak256("never_seen"));
        assertFalse(f.isDeployed(keccak256("never_seen")));
        assertFalse(f.isSoleOwner(keccak256("never_seen"), alice));
    }

    function test_EnsureVaultIsIdempotent() public {
        bytes32 id = _bind(alice);
        address v1 = f.ensureVault(id);
        address v2 = f.ensureVault(id);
        assertEq(v1, v2);
        assertEq(ReferenceVault(payable(v1)).owner(), alice);
    }

    function test_IsDeployedFlips() public {
        bytes32 id = _bind(alice);
        assertFalse(f.isDeployed(id));
        f.ensureVault(id);
        assertTrue(f.isDeployed(id));
    }

    function test_IsSoleOwnerRejectsZeroAddress() public {
        _bind(alice);
        assertFalse(f.isSoleOwner(keccak256("unbound"), address(0)));
    }

    /// @notice The implementation must be locked, or someone claims it directly.
    function test_ImplementationIsLocked() public {
        address impl = f.implementation();
        assertEq(ReferenceVault(payable(impl)).owner(), address(0xdead));
        vm.expectRevert();
        ReferenceVault(payable(impl)).initialise(mallory);
    }

    function test_VaultCannotBeReinitialised() public {
        bytes32 id = _bind(alice);
        address v = f.ensureVault(id);
        vm.prank(mallory);
        vm.expectRevert();
        ReferenceVault(payable(v)).initialise(mallory);
    }

    function test_VaultReceivesNativeUSDC() public {
        bytes32 id = _bind(alice);
        address v = f.ensureVault(id);
        vm.deal(address(this), 1 ether);
        (bool ok, ) = v.call{value: 0.5 ether}("");
        assertTrue(ok, "vault must accept native USDC");
        assertEq(v.balance, 0.5 ether);
    }

    function testFuzz_IdIsUniquePerOwner(address a, address b) public view {
        vm.assume(a != b);
        assertTrue(f.idFor(WID, a) != f.idFor(WID, b));
    }
}
