// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ReferenceVaultFactory, ReferenceVault} from "../reference/ReferenceVaultFactory.sol";

contract ReferenceVaultFactoryTest is Test {
    ReferenceVaultFactory f;
    address alice = address(0xA11CE);
    address mallory = address(0x4A11);
    address other = address(0x0DDD);
    address constant USDC = 0x3600000000000000000000000000000000000000;
    bytes32 constant WID = keccak256("weself_id:alice");

    function setUp() public { f = new ReferenceVaultFactory(); }

    function _bind(address who) internal returns (bytes32 id) {
        id = f.bind(WID, who);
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

    // ------------------------------------------------------------- withdrawTo

    /// @dev Etches a token at the Arc USDC address and funds a bound vault.
    function _vaultWith(uint256 amount) internal returns (address v) {
        vm.etch(USDC, address(new MockUSDC()).code);
        bytes32 id = _bind(alice);
        v = f.ensureVault(id);
        if (amount > 0) MockUSDC(USDC).mint(v, amount);
    }

    /// @notice A vault with no exit is not a vault. This is the function the whole
    ///         "griefing, not theft" guarantee rests on: a compromised spine can only
    ///         move a user funds somewhere that user can still empty.
    function test_OwnerCanWithdrawFullBalance() public {
        address v = _vaultWith(1_000_000);
        assertEq(MockUSDC(USDC).balanceOf(v), 1_000_000);

        vm.expectEmit(true, false, false, true, v);
        emit ReferenceVault.Withdrawn(alice, 1_000_000);
        vm.prank(alice);
        uint256 swept = ReferenceVault(payable(v)).withdrawTo(alice);

        assertEq(swept, 1_000_000, "must return the amount swept");
        assertEq(MockUSDC(USDC).balanceOf(alice), 1_000_000);
        assertEq(MockUSDC(USDC).balanceOf(v), 0, "must sweep the full balance");
    }

    /// @notice The surviving purpose of withdrawTo: an owner choosing a different
    ///         destination. NOT a blocklist escape hatch -- a blocklisted address
    ///         cannot originate any transaction on Arc, because gas is USDC and
    ///         paying it is a transfer from a blocked origin.
    function test_OwnerCanWithdrawToADifferentAddress() public {
        address v = _vaultWith(250_000);
        vm.prank(alice);
        ReferenceVault(payable(v)).withdrawTo(other);
        assertEq(MockUSDC(USDC).balanceOf(other), 250_000);
        assertEq(MockUSDC(USDC).balanceOf(alice), 0);
    }

    function test_NonOwnerCannotWithdraw() public {
        address v = _vaultWith(1_000_000);
        vm.prank(mallory);
        vm.expectRevert(ReferenceVault.NotOwner.selector);
        ReferenceVault(payable(v)).withdrawTo(mallory);
        assertEq(MockUSDC(USDC).balanceOf(v), 1_000_000, "balance must be untouched");
    }

    function test_WithdrawToZeroReverts() public {
        address v = _vaultWith(1_000_000);
        vm.prank(alice);
        vm.expectRevert(ReferenceVault.ZeroTo.selector);
        ReferenceVault(payable(v)).withdrawTo(address(0));
    }

    function test_WithdrawEmptyVaultReverts() public {
        address v = _vaultWith(0);
        vm.prank(alice);
        vm.expectRevert(ReferenceVault.NothingToSweep.selector);
        ReferenceVault(payable(v)).withdrawTo(alice);
    }

    function test_SecondWithdrawRevertsAfterSweep() public {
        address v = _vaultWith(1_000_000);
        vm.startPrank(alice);
        ReferenceVault(payable(v)).withdrawTo(alice);
        vm.expectRevert(ReferenceVault.NothingToSweep.selector);
        ReferenceVault(payable(v)).withdrawTo(alice);
        vm.stopPrank();
    }

    /// @notice NOT TESTED HERE, DELIBERATELY: that a NATIVE send to the vault is
    ///         sweepable through withdrawTo. On Arc, native USDC and the ERC-20 at
    ///         0x3600...0000 share one balance via the precompile, so it should be.
    ///         An etched mock has its own storage and cannot express that -- writing
    ///         a mock that invented the behaviour would produce a passing test for a
    ///         property nothing has measured. VERIFIED: the vault accepts a native
    ///         send (test_VaultReceivesNativeUSDC). REASONED, pending a live probe:
    ///         that the balance is then sweepable.
    function test_NativeSweepIsALiveProbeNotAUnitTest() public {
        address v = _vaultWith(0);
        vm.deal(address(this), 1 ether);
        (bool ok, ) = v.call{value: 0.5 ether}("");
        assertTrue(ok);
        assertEq(v.balance, 0.5 ether, "native arrives");
        assertEq(MockUSDC(USDC).balanceOf(v), 0, "the mock does NOT model the shared ledger");
    }

    // ------------------------------------------------------------ permissionless bind

    /// @notice The safety argument, as a test. A third party binding for Alice can
    ///         only ever record ALICE as the owner, because the owner is inside the id.
    function test_AnyoneCanBindForSomeoneElse() public {
        vm.prank(mallory);
        bytes32 id = f.bind(WID, alice);
        assertEq(id, f.idFor(WID, alice));
        assertTrue(f.isSoleOwner(id, alice), "alice must be the sole owner");
        assertFalse(f.isSoleOwner(id, mallory), "the binder gains nothing");
    }

    /// @notice Idempotency is load-bearing: a reverting second bind would let anyone
    ///         front-run a user's bind and fail their transaction.
    function test_BindIsIdempotentAndCannotBeGriefed() public {
        vm.prank(mallory);
        bytes32 first = f.bind(WID, alice);
        vm.prank(alice);
        bytes32 second = f.bind(WID, alice);
        assertEq(first, second, "second bind must not revert or change the id");
        assertTrue(f.isSoleOwner(first, alice));
    }

    function test_BindRejectsZeroOwner() public {
        vm.expectRevert(ReferenceVaultFactory.ZeroOwner.selector);
        f.bind(WID, address(0));
    }
}

/// @dev Minimal ERC-20 for the etched Arc USDC address. Returns true, so SafeERC20
///      is satisfied. Models nothing about the blocklist or the shared native ledger.
contract MockUSDC {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "insufficient");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}
