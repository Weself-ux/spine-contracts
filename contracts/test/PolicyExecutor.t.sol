// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PolicyExecutor} from "../executor/PolicyExecutor.sol";
import {TimelockedAdmin} from "../primitives/TimelockedAdmin.sol";
import {IWeselfVaultFactory} from "../interfaces/IWeselfVaultFactory.sol";

/// @dev Arc USDC cannot be fork-tested: it delegates to a precompile with no bytecode.
///      Mocks etched at the real addresses are the ecosystem standard (see Tiplyfi).
contract MockUSDC {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function move(address from, address to, uint256 a) external {
        require(balanceOf[from] >= a, "insufficient");
        balanceOf[from] -= a;
        balanceOf[to] += a;
    }
}

contract MockPermit2 {
    mapping(address => mapping(address => mapping(address => uint160))) public allow;
    function setAllowance(address owner, address token, address spender, uint160 amt) external {
        allow[owner][token][spender] = amt;
    }
    function transferFrom(address from, address to, uint160 amount, address token) external {
        uint160 a = allow[from][token][msg.sender];
        require(a >= amount, "InsufficientAllowance");
        allow[from][token][msg.sender] = a - amount;
        MockUSDC(token).move(from, to, amount);
    }
}

contract MockFactory is IWeselfVaultFactory {
    mapping(bytes32 => address) public owners;
    mapping(bytes32 => bool) private deployed;
    function setOwner(bytes32 id, address o) external { owners[id] = o; }
    function predictVault(bytes32 id) public view returns (address) {
        return address(uint160(uint256(keccak256(abi.encode(address(this), id)))));
    }
    function isDeployed(bytes32 id) external view returns (bool) { return deployed[id]; }
    function ensureVault(bytes32 id) external virtual returns (address) {
        deployed[id] = true;
        return predictVault(id);
    }
    function isSoleOwner(bytes32 id, address a) external view returns (bool) {
        return owners[id] == a && a != address(0);
    }
}

/// @dev Returns a destination that does not match its own prediction.
contract EvilFactory is MockFactory {
    function ensureVault(bytes32) external pure override returns (address) {
        return address(0xBAD);
    }
}

contract PolicyExecutorTest is Test {
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address constant USDC    = 0x3600000000000000000000000000000000000000;

    PolicyExecutor ex;
    MockFactory factory;
    address owner  = address(0xA11CE);
    address keeper = address(0x4EE9);
    address user   = address(0x5E12);
    address other  = address(0x0DDD);
    address guard  = address(0x6AAA);

    bytes32 constant SUBJECT = keccak256("weself_id:user");
    uint256 constant DAILY   = 150_000;   // 0.15 USDC, 6dp
    uint128 constant PER_EX  = 100_000;
    uint128 constant TOTAL   = 1_000_000;

    function setUp() public {
        vm.warp(1_000_000);
        vm.etch(USDC, address(new MockUSDC()).code);
        vm.etch(PERMIT2, address(new MockPermit2()).code);

        factory = new MockFactory();
        factory.setOwner(SUBJECT, user);

        ex = new PolicyExecutor(owner, 0, DAILY);
        vm.startPrank(owner);
        ex.allowFactory(address(factory));
        ex.setKeeper(keeper, true);
        vm.stopPrank();

        MockUSDC(USDC).mint(user, 10_000_000);
        MockPermit2(PERMIT2).setAllowance(user, USDC, address(ex), type(uint160).max);
    }

    function _rule() internal view returns (PolicyExecutor.Rule memory) {
        return PolicyExecutor.Rule({
            user: user, subjectId: SUBJECT, factory: address(factory), ruleType: 1,
            maxPerExecution: PER_EX, maxTotal: TOTAL,
            expiry: uint64(block.timestamp + 30 days), salt: 0
        });
    }

    function _register() internal returns (PolicyExecutor.Rule memory r) {
        r = _rule();
        vm.prank(user);
        ex.registerRule(r);
    }

    // ------------------------------------------------------------- registration

    function test_RegisterRule() public {
        PolicyExecutor.Rule memory r = _register();
        (address u, bool rev, uint88 tot, ) = ex.state(ex.ruleHash(r));
        assertEq(u, user); assertFalse(rev); assertEq(tot, 0);
    }

    function test_OnlyUserCanRegisterOwnRule() public {
        PolicyExecutor.Rule memory r = _rule();
        vm.prank(other);
        vm.expectRevert(PolicyExecutor.NotRuleOwner.selector);
        ex.registerRule(r);
    }

    function test_UnregisteredFactoryRejected() public {
        MockFactory f2 = new MockFactory();
        f2.setOwner(SUBJECT, user);
        PolicyExecutor.Rule memory r = _rule();
        r.factory = address(f2);
        vm.prank(user);
        vm.expectRevert(PolicyExecutor.FactoryNotRegistered.selector);
        ex.registerRule(r);
    }

    /// @notice A user cannot point a rule at a vault they do not solely own.
    function test_NotSoleOwnerRejected() public {
        PolicyExecutor.Rule memory r = _rule();
        r.subjectId = keccak256("someone_else");
        vm.prank(user);
        vm.expectRevert(PolicyExecutor.NotSoleOwner.selector);
        ex.registerRule(r);
    }

    function test_ExpiryBounds() public {
        PolicyExecutor.Rule memory r = _rule();
        r.expiry = uint64(block.timestamp);
        vm.prank(user);
        vm.expectRevert(PolicyExecutor.Expired.selector);
        ex.registerRule(r);

        r.expiry = uint64(block.timestamp + 366 days);
        vm.prank(user);
        vm.expectRevert(PolicyExecutor.ExpiryTooFar.selector);
        ex.registerRule(r);
    }

    function test_CapBounds() public {
        PolicyExecutor.Rule memory r = _rule();
        r.maxPerExecution = 0;
        vm.prank(user);
        vm.expectRevert(PolicyExecutor.BadCaps.selector);
        ex.registerRule(r);

        r = _rule();
        r.maxTotal = PER_EX - 1;
        vm.prank(user);
        vm.expectRevert(PolicyExecutor.BadCaps.selector);
        ex.registerRule(r);
    }

    function test_NoDuplicateRegistration() public {
        PolicyExecutor.Rule memory r = _register();
        vm.prank(user);
        vm.expectRevert(PolicyExecutor.AlreadyRegistered.selector);
        ex.registerRule(r);
    }

    function test_SaltDistinguishesIdenticalRules() public {
        PolicyExecutor.Rule memory a = _register();
        PolicyExecutor.Rule memory b = _rule();
        b.salt = 1;
        vm.prank(user);
        ex.registerRule(b);
        assertTrue(ex.ruleHash(a) != ex.ruleHash(b));
    }

    // ---------------------------------------------------------------- execution

    function test_ExecuteMovesFunds() public {
        PolicyExecutor.Rule memory r = _register();
        address dest = factory.predictVault(SUBJECT);

        vm.prank(keeper);
        ex.execute(r, 50_000, keccak256("k1"));

        assertEq(MockUSDC(USDC).balanceOf(dest), 50_000);
        assertEq(MockUSDC(USDC).balanceOf(user), 9_950_000);
        (, , uint88 tot, ) = ex.state(ex.ruleHash(r));
        assertEq(tot, 50_000);
    }

    /// @notice Non-custodial: the executor must never hold a balance.
    function test_ExecutorHoldsNothing() public {
        PolicyExecutor.Rule memory r = _register();
        vm.prank(keeper);
        ex.execute(r, 50_000, keccak256("k1"));
        assertEq(MockUSDC(USDC).balanceOf(address(ex)), 0);
    }

    function test_OnlyKeeperExecutes() public {
        PolicyExecutor.Rule memory r = _register();
        vm.prank(other);
        vm.expectRevert(PolicyExecutor.NotKeeper.selector);
        ex.execute(r, 50_000, keccak256("k1"));
    }

    /// @notice A keeper restarting mid-run must not double-execute.
    function test_IdempotencyKeyBlocksReplay() public {
        PolicyExecutor.Rule memory r = _register();
        vm.startPrank(keeper);
        ex.execute(r, 50_000, keccak256("k1"));
        vm.expectRevert(PolicyExecutor.Replay.selector);
        ex.execute(r, 50_000, keccak256("k1"));
        vm.stopPrank();
    }

    function test_UnregisteredRuleRejected() public {
        PolicyExecutor.Rule memory r = _rule();
        vm.prank(keeper);
        vm.expectRevert(PolicyExecutor.NotRegistered.selector);
        ex.execute(r, 50_000, keccak256("k1"));
    }

    /// @notice The user's second kill switch, and it must work while paused.
    function test_RevokeStopsExecutionAndWorksWhilePaused() public {
        PolicyExecutor.Rule memory r = _register();
        bytes32 h = ex.ruleHash(r);

        vm.prank(owner);
        ex.pause();

        vm.prank(user);
        ex.revokeRule(h);

        vm.prank(owner);
        ex.unpause();

        vm.prank(keeper);
        vm.expectRevert(PolicyExecutor.RuleRevokedError.selector);
        ex.execute(r, 50_000, keccak256("k1"));
    }

    function test_OnlyRuleOwnerRevokes() public {
        PolicyExecutor.Rule memory r = _register();
        // Hoisted: ruleHash() is an external call and would consume the cheatcodes.
        bytes32 h = ex.ruleHash(r);
        vm.prank(other);
        vm.expectRevert(PolicyExecutor.NotRuleOwner.selector);
        ex.revokeRule(h);
    }

    function test_ExpiredRuleRejected() public {
        PolicyExecutor.Rule memory r = _register();
        vm.warp(block.timestamp + 31 days);
        vm.prank(keeper);
        vm.expectRevert(PolicyExecutor.Expired.selector);
        ex.execute(r, 50_000, keccak256("k1"));
    }

    function test_AmountBounds() public {
        PolicyExecutor.Rule memory r = _register();
        vm.startPrank(keeper);
        vm.expectRevert(PolicyExecutor.BadAmount.selector);
        ex.execute(r, 0, keccak256("k1"));
        vm.expectRevert(PolicyExecutor.BadAmount.selector);
        ex.execute(r, PER_EX + 1, keccak256("k2"));
        vm.stopPrank();
    }

    function test_CumulativeTotalEnforced() public {
        PolicyExecutor.Rule memory r = _rule();
        r.maxTotal = 120_000;
        vm.prank(user);
        ex.registerRule(r);

        vm.startPrank(keeper);
        ex.execute(r, 100_000, keccak256("k1"));
        vm.warp(block.timestamp + 1 days);
        vm.expectRevert(PolicyExecutor.OverTotal.selector);
        ex.execute(r, 100_000, keccak256("k2"));
        ex.execute(r, 20_000, keccak256("k3"));
        vm.stopPrank();
    }

    /// @notice Per-user, not global: one account must not be able to halt everyone.
    function test_VelocityLimitAndDailyReset() public {
        PolicyExecutor.Rule memory r = _register();
        vm.startPrank(keeper);
        ex.execute(r, 100_000, keccak256("k1"));

        vm.expectRevert(PolicyExecutor.VelocityExceeded.selector);
        ex.execute(r, 100_000, keccak256("k2"));

        vm.warp(block.timestamp + 1 days);
        ex.execute(r, 100_000, keccak256("k3"));
        vm.stopPrank();

        (, , uint88 tot, ) = ex.state(ex.ruleHash(r));
        assertEq(tot, 200_000);
    }

    function test_VelocityIsPerUserNotGlobal() public {
        factory.setOwner(keccak256("other_id"), other);
        PolicyExecutor.Rule memory r1 = _register();
        PolicyExecutor.Rule memory r2 = _rule();
        r2.user = other;
        r2.subjectId = keccak256("other_id");
        vm.prank(other);
        ex.registerRule(r2);
        MockUSDC(USDC).mint(other, 1_000_000);
        MockPermit2(PERMIT2).setAllowance(other, USDC, address(ex), type(uint160).max);

        vm.startPrank(keeper);
        ex.execute(r1, 100_000, keccak256("k1"));
        // user is now near their cap; other must be unaffected
        ex.execute(r2, 100_000, keccak256("k2"));
        vm.stopPrank();
    }

    /// @notice Ownership can change between registration and execution.
    function test_SoleOwnerRecheckedAtExecution() public {
        PolicyExecutor.Rule memory r = _register();
        factory.setOwner(SUBJECT, address(0));   // e.g. a group gains a second member
        vm.prank(keeper);
        vm.expectRevert(PolicyExecutor.NotSoleOwner.selector);
        ex.execute(r, 50_000, keccak256("k1"));
    }

    /// @notice A registered factory that lies about its destination must be caught.
    function test_DestinationMismatchRejected() public {
        EvilFactory evil = new EvilFactory();
        evil.setOwner(SUBJECT, user);
        vm.prank(owner);
        ex.allowFactory(address(evil));

        PolicyExecutor.Rule memory r = _rule();
        r.factory = address(evil);
        vm.prank(user);
        ex.registerRule(r);

        vm.prank(keeper);
        vm.expectRevert(PolicyExecutor.DestinationMismatch.selector);
        ex.execute(r, 50_000, keccak256("k1"));
    }

    function test_PausedBlocksRegisterAndExecute() public {
        PolicyExecutor.Rule memory r = _register();
        vm.prank(owner);
        ex.pause();

        vm.prank(keeper);
        vm.expectRevert();
        ex.execute(r, 50_000, keccak256("k1"));

        PolicyExecutor.Rule memory r2 = _rule();
        r2.salt = 9;
        vm.prank(user);
        vm.expectRevert();
        ex.registerRule(r2);
    }

    // -------------------------------------------------------------------- admin

    function test_KeeperRotationIsNotTimelocked() public {
        PolicyExecutor ex2 = new PolicyExecutor(owner, 48 hours, DAILY);
        vm.prank(owner);
        ex2.setKeeper(keeper, true);
        assertTrue(ex2.keepers(keeper), "keeper rotation must be instant");
    }

    function test_AllowFactoryIsTimelocked() public {
        PolicyExecutor ex2 = new PolicyExecutor(owner, 48 hours, DAILY);
        vm.startPrank(owner);
        ex2.allowFactory(address(factory));
        assertFalse(ex2.factories(address(factory)), "must only propose");
        vm.warp(block.timestamp + 48 hours);
        ex2.allowFactory(address(factory));
        assertTrue(ex2.factories(address(factory)));
        vm.stopPrank();
    }

    function test_DailyLimitBounded() public {
        vm.prank(owner);
        vm.expectRevert(PolicyExecutor.DailyLimitTooLarge.selector);
        ex.setDailyLimit(uint256(type(uint192).max) + 1);
    }

    /// @notice Dust donated to the executor must never break execution.
    function test_DustDonationIsInert() public {
        MockUSDC(USDC).mint(address(ex), 1);
        PolicyExecutor.Rule memory r = _register();
        vm.prank(keeper);
        ex.execute(r, 50_000, keccak256("k1"));
        assertEq(MockUSDC(USDC).balanceOf(factory.predictVault(SUBJECT)), 50_000);
    }

    // --------------------------------------------------------------------- fuzz

    /// @notice No sequence of executions may ever exceed maxTotal.
    function testFuzz_NeverExceedsMaxTotal(uint128 a, uint128 b, uint128 c) public {
        PolicyExecutor.Rule memory r = _register();
        uint128[3] memory amts = [a, b, c];

        vm.startPrank(keeper);
        for (uint256 i = 0; i < 3; i++) {
            uint256 amt = uint256(amts[i]) % (uint256(PER_EX) + 2);
            vm.warp(block.timestamp + 1 days);
            try ex.execute(r, amt, keccak256(abi.encode("k", i))) {} catch {}
        }
        vm.stopPrank();

        (, , uint88 tot, ) = ex.state(ex.ruleHash(r));
        assertLe(uint256(tot), uint256(TOTAL));
        assertEq(MockUSDC(USDC).balanceOf(factory.predictVault(SUBJECT)), uint256(tot));
    }

    // ------------------------------------------------------ authority asymmetry

    /// @notice Granting authority waits; removing it never does. Without the split,
    ///         the only instant answer to a compromised factory is pause(), which
    ///         halts auto-save for every product at once.
    function test_RevokeFactoryIsInstant() public {
        PolicyExecutor ex2 = new PolicyExecutor(owner, 48 hours, DAILY);
        vm.startPrank(owner);
        ex2.allowFactory(address(factory));
        vm.warp(block.timestamp + 48 hours);
        ex2.allowFactory(address(factory));
        assertTrue(ex2.factories(address(factory)));

        ex2.revokeFactory(address(factory));
        assertFalse(ex2.factories(address(factory)), "revocation must never wait");
        vm.stopPrank();
    }

    function test_GuardianCanRevokeFactoryNotAllow() public {
        vm.prank(owner);
        ex.setGuardian(guard);

        vm.prank(guard);
        ex.revokeFactory(address(factory));
        assertFalse(ex.factories(address(factory)), "guardian may remove authority");

        vm.prank(guard);
        vm.expectRevert();
        ex.allowFactory(address(factory));
    }

    /// @notice Revocation must survive a halt, or pause is the only lever there is.
    function test_RevokeFactoryWorksWhilePaused() public {
        vm.startPrank(owner);
        ex.pause();
        ex.revokeFactory(address(factory));
        assertFalse(ex.factories(address(factory)));
        vm.stopPrank();
    }

    function test_AllowFactoryRejectsEOA() public {
        vm.prank(owner);
        vm.expectRevert(PolicyExecutor.NotAContract.selector);
        ex.allowFactory(address(0xE0A));
    }

    function test_AllowFactoryRejectsZeroAddress() public {
        vm.prank(owner);
        vm.expectRevert();
        ex.allowFactory(address(0));
    }

    /// @notice IWeselfVaultFactory requires predictVault never to revert for an
    ///         unknown id. A factory breaking that contract cannot be registered.
    function test_AllowFactoryRejectsRevertingPredict() public {
        RevertingPredictFactory bad = new RevertingPredictFactory();
        vm.prank(owner);
        vm.expectRevert();
        ex.allowFactory(address(bad));
    }

    function test_RenounceOwnershipDisabledOnExecutor() public {
        vm.prank(owner);
        vm.expectRevert();
        ex.renounceOwnership();
        assertEq(ex.owner(), owner, "ownership must survive");
    }

    // -------------------------------------------------------- destination pinning

    function test_DestinationPinnedAtRegistration() public {
        PolicyExecutor.Rule memory r = _register();
        (, , , address dest) = ex.state(ex.ruleHash(r));
        assertEq(dest, factory.predictVault(SUBJECT), "destination must be pinned");
    }

    /// @notice THE guarantee. A factory that changes its derivation after the user
    ///         consented cannot redirect that user money -- it can only fail.
    function test_FactoryCannotRedirectAfterRegistration() public {
        MutableFactory mf = new MutableFactory();
        mf.setOwner(SUBJECT, user);
        vm.prank(owner);
        ex.allowFactory(address(mf));

        PolicyExecutor.Rule memory r = _rule();
        r.factory = address(mf);
        vm.prank(user);
        ex.registerRule(r);

        (, , , address pinned) = ex.state(ex.ruleHash(r));
        assertEq(pinned, mf.predictVault(SUBJECT));

        mf.setTwist(1);
        assertTrue(mf.predictVault(SUBJECT) != pinned, "mock must actually move");

        vm.prank(keeper);
        vm.expectRevert(PolicyExecutor.DestinationMismatch.selector);
        ex.execute(r, 50_000, keccak256("k1"));
    }

    function test_ZeroPredictionRejectedAtRegistration() public {
        ZeroPredictFactory zf = new ZeroPredictFactory();
        vm.prank(owner);
        ex.allowFactory(address(zf));

        PolicyExecutor.Rule memory r = _rule();
        r.factory = address(zf);
        vm.prank(user);
        vm.expectRevert(PolicyExecutor.BadDestination.selector);
        ex.registerRule(r);
    }

    // ----------------------------------------------------------------- the clock

    function test_CurrentPeriodMatchesChainTime() public view {
        assertEq(ex.currentPeriod(1 days), uint64(block.timestamp / 1 days));
        assertEq(ex.currentPeriod(3600), uint64(block.timestamp / 3600));
    }

    function test_CurrentPeriodRejectsZero() public {
        vm.expectRevert(PolicyExecutor.BadPeriod.selector);
        ex.currentPeriod(0);
    }

    /// @notice The velocity window and a keeper period index MUST be one function.
    ///         A disagreement produces a different idempotency key, not a collision,
    ///         so the consumed map cannot catch the resulting double-execution.
    function test_VelocityWindowUsesCurrentPeriod() public {
        PolicyExecutor.Rule memory r = _register();
        vm.prank(keeper);
        ex.execute(r, 100_000, keccak256("k1"));
        (uint64 day, ) = ex.velocity(user);
        assertEq(day, ex.currentPeriod(1 days), "velocity day must be currentPeriod");
    }

    // ------------------------------------------------------------- coverage gaps

    /// @notice setDailyLimit body had never executed in any test.
    function test_SetDailyLimitChangesTheCeiling() public {
        vm.prank(owner);
        ex.setDailyLimit(500_000);
        assertEq(ex.dailyLimit(), 500_000);

        PolicyExecutor.Rule memory r = _register();
        vm.startPrank(keeper);
        ex.execute(r, 100_000, keccak256("k1"));
        ex.execute(r, 100_000, keccak256("k2"));
        ex.execute(r, 100_000, keccak256("k3"));
        vm.stopPrank();
        (, uint192 spent) = ex.velocity(user);
        assertEq(spent, 300_000, "a raised ceiling must actually permit more");
    }

    /// @notice A rule valid at registration that expires before the keeper fires.
    ///         The realistic auto-save failure, and the execute-side expiry branch.
    function test_ExpiryCheckedAtExecutionNotOnlyRegistration() public {
        PolicyExecutor.Rule memory r = _register();
        vm.warp(uint256(r.expiry) + 1);
        vm.prank(keeper);
        vm.expectRevert(PolicyExecutor.Expired.selector);
        ex.execute(r, 50_000, keccak256("k1"));
    }

    function test_ZeroMaxPerExecutionRejected() public {
        PolicyExecutor.Rule memory r = _rule();
        r.maxPerExecution = 0;
        vm.prank(user);
        vm.expectRevert(PolicyExecutor.BadCaps.selector);
        ex.registerRule(r);
    }

    function test_DoubleRevokeReverts() public {
        PolicyExecutor.Rule memory r = _register();
        bytes32 h = ex.ruleHash(r);
        vm.startPrank(user);
        ex.revokeRule(h);
        vm.expectRevert(PolicyExecutor.AlreadyRevoked.selector);
        ex.revokeRule(h);
        vm.stopPrank();
    }

    /// @notice FOOTGUN, pinned: a revoked rule can never be re-registered with the
    ///         same parameters. Any off/on toggle in a product UI MUST increment
    ///         salt, or the second enable reverts and reads as a bug.
    function test_RevokedRuleCannotBeReRegistered() public {
        PolicyExecutor.Rule memory r = _register();
        vm.startPrank(user);
        ex.revokeRule(ex.ruleHash(r));
        vm.expectRevert(PolicyExecutor.AlreadyRegistered.selector);
        ex.registerRule(r);

        r.salt = 1;
        ex.registerRule(r);
        vm.stopPrank();
    }

    // ------------------------------------------- timelock, via a real consumer

    /// @dev TimelockedAdmin's own suite drives a Harness that sets a uint256. These
    ///      drive the same paths through PolicyExecutor, which is what actually
    ///      ships. Every one below is a mainnet runbook operation.

    function test_ConstructorRejectsDelayAboveMax() public {
        vm.expectRevert();
        new PolicyExecutor(owner, 31 days, DAILY);
    }

    function test_ConstructorRejectsDailyLimitTooLarge() public {
        vm.expectRevert(PolicyExecutor.DailyLimitTooLarge.selector);
        new PolicyExecutor(owner, 0, uint256(type(uint192).max) + 1);
    }

    function test_ZeroDelayExecutesImmediatelyOnExecutor() public {
        vm.prank(owner);
        ex.setDailyLimit(400_000);
        assertEq(ex.dailyLimit(), 400_000, "delay 0 must execute in one call");
    }

    function test_AllowFactoryTooEarly() public {
        PolicyExecutor ex2 = new PolicyExecutor(owner, 48 hours, DAILY);
        vm.startPrank(owner);
        ex2.allowFactory(address(factory));
        vm.warp(block.timestamp + 48 hours - 1);
        vm.expectRevert();
        ex2.allowFactory(address(factory));
        vm.stopPrank();
    }

    function test_AllowFactoryGoesStale() public {
        PolicyExecutor ex2 = new PolicyExecutor(owner, 48 hours, DAILY);
        vm.startPrank(owner);
        ex2.allowFactory(address(factory));
        vm.warp(block.timestamp + 48 hours + ex2.GRACE_PERIOD() + 1);
        vm.expectRevert();
        ex2.allowFactory(address(factory));
        assertFalse(ex2.factories(address(factory)), "stale must not take effect");
        vm.stopPrank();
    }

    /// @notice THE RUNBOOK TRAP. A proposal past its grace period blocks that exact
    ///         call forever. cancelProposal is the only way out, and the id has to be
    ///         reconstructed from calldata off-chain -- there is no enumeration.
    function test_CancelProposalUnblocksAStaleCall() public {
        PolicyExecutor ex2 = new PolicyExecutor(owner, 48 hours, DAILY);
        bytes32 id = keccak256(abi.encodeCall(PolicyExecutor.allowFactory, (address(factory))));
        vm.startPrank(owner);
        ex2.allowFactory(address(factory));
        assertEq(ex2.etaOf(id), block.timestamp + 48 hours);

        vm.warp(block.timestamp + 48 hours + ex2.GRACE_PERIOD() + 1);
        ex2.cancelProposal(id);
        assertEq(ex2.etaOf(id), 0, "cancel must clear the stale proposal");

        ex2.allowFactory(address(factory));
        vm.warp(block.timestamp + 48 hours);
        ex2.allowFactory(address(factory));
        assertTrue(ex2.factories(address(factory)), "registerable again after cancel");
        vm.stopPrank();
    }

    function test_CancelNothingReverts() public {
        vm.prank(owner);
        vm.expectRevert();
        ex.cancelProposal(keccak256("nothing"));
    }

    function test_SetDelayCannotDecrease() public {
        PolicyExecutor ex2 = new PolicyExecutor(owner, 48 hours, DAILY);
        vm.startPrank(owner);
        ex2.setDelay(24 hours);
        vm.warp(block.timestamp + 48 hours);
        vm.expectRevert();
        ex2.setDelay(24 hours);
        vm.stopPrank();
    }

    // --------------------------------------------------------- remaining gaps

    /// @notice The payoff of the asymmetry ruling: revoking a factory must stop an
    ///         EXISTING rule, not merely block new ones. Unreachable any other way,
    ///         since registerRule already refuses an unregistered factory.
    function test_RevokedFactoryStopsAnExistingRule() public {
        PolicyExecutor.Rule memory r = _register();
        vm.prank(owner);
        ex.revokeFactory(address(factory));
        vm.prank(keeper);
        vm.expectRevert(PolicyExecutor.FactoryNotRegistered.selector);
        ex.execute(r, 50_000, keccak256("k1"));
    }

    function test_MaxTotalAboveUint88Rejected() public {
        PolicyExecutor.Rule memory r = _rule();
        r.maxTotal = type(uint128).max;
        vm.prank(user);
        vm.expectRevert(PolicyExecutor.BadCaps.selector);
        ex.registerRule(r);
    }
}

/// @dev Conformant, but can change its own prediction on demand.
contract MutableFactory is IWeselfVaultFactory {
    mapping(bytes32 => address) public owners;
    mapping(bytes32 => bool) private deployed;
    uint256 public twist;
    function setOwner(bytes32 id, address o) external { owners[id] = o; }
    function setTwist(uint256 t) external { twist = t; }
    function predictVault(bytes32 id) public view returns (address) {
        return address(uint160(uint256(keccak256(abi.encode(address(this), id, twist)))));
    }
    function isDeployed(bytes32 id) external view returns (bool) { return deployed[id]; }
    function ensureVault(bytes32 id) external returns (address) {
        deployed[id] = true;
        return predictVault(id);
    }
    function isSoleOwner(bytes32 id, address a) external view returns (bool) {
        return owners[id] == a && a != address(0);
    }
}

/// @dev Breaks the interface: predictVault MUST NOT revert for an unknown id.
contract RevertingPredictFactory is IWeselfVaultFactory {
    function predictVault(bytes32) external pure returns (address) { revert("no"); }
    function isDeployed(bytes32) external pure returns (bool) { return false; }
    function ensureVault(bytes32) external pure returns (address) { return address(0); }
    function isSoleOwner(bytes32, address) external pure returns (bool) { return true; }
}

/// @dev Registerable, but no rule may name it: a zero destination is not a vault.
contract ZeroPredictFactory is IWeselfVaultFactory {
    function predictVault(bytes32) external pure returns (address) { return address(0); }
    function isDeployed(bytes32) external pure returns (bool) { return false; }
    function ensureVault(bytes32) external pure returns (address) { return address(0); }
    function isSoleOwner(bytes32, address) external pure returns (bool) { return true; }
}
