// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimelockedAdmin} from "../primitives/TimelockedAdmin.sol";
import {IWeselfVaultFactory} from "../interfaces/IWeselfVaultFactory.sol";

interface IPermit2 {
    function transferFrom(address from, address to, uint160 amount, address token) external;
}

/// @title PolicyExecutor
/// @notice Executes user-authored money-movement rules across the Weself ecosystem.
///
/// @dev IMMUTABLE BY DESIGN. This contract MUST NEVER sit behind a proxy. The entire
///      safety guarantee is that a fully compromised spine cannot change where a
///      user's money goes. An upgradeable implementation would let an attacker with
///      the admin key delete the destination check and drain every outstanding
///      Permit2 allowance. Upgradeability does not weaken that guarantee, it deletes it.
///
///      What a total compromise of the spine's off-chain systems achieves:
///        - trigger a rule the user already registered,
///        - to a vault the user alone owns, PINNED at registration,
///        - within caps the user set,
///        - bounded by a per-user daily velocity limit.
///      It cannot move funds to an attacker, to another user, or to a multi-party pool.
///      Nor can a factory that is later compromised, replaced, or has its salt scheme
///      changed redirect an existing rule: the destination is stored at registration
///      and every execution is checked against the stored value, not the live answer.
///
///      Authority is asymmetric throughout. Granting waits; removing never does.
///      allowFactory is timelocked, revokeFactory is instant and may also be called by
///      the guardian. pause is instant, unpause is owner-only. renounceOwnership is
///      disabled in TimelockedAdmin.
///
///      This contract holds no funds. Permit2 moves value user -> destination directly;
///      the executor is an authoriser, never a custodian. There is deliberately no
///      withdrawal function and deliberately NO assertion on this contract's own
///      balance: native and ERC-20 USDC share one ledger on Arc, so anyone could
///      donate dust and permanently brick an immutable contract.
///
///      All amounts are USDC in 6-decimal ERC-20 units. Never 18-decimal native units.
contract PolicyExecutor is TimelockedAdmin, ReentrancyGuard {
    address public constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address public constant USDC    = 0x3600000000000000000000000000000000000000;

    /// @notice Ceiling on how far ahead a rule may expire. Authority must decay.
    uint64 public constant MAX_RULE_LIFETIME = 365 days;

    struct Rule {
        address user;            // authoriser and source of funds
        bytes32 subjectId;       // weself_id (or group-of-one id) for CREATE2 derivation
        address factory;         // registered IWeselfVaultFactory
        uint8   ruleType;        // 1 tip-autosave, 2 refund-route, 3 recurring, 4 sweep
        uint128 maxPerExecution;
        uint128 maxTotal;
        uint64  expiry;
        uint64  salt;            // lets a user hold two otherwise-identical rules
    }

    /// @dev Two slots. Slot 0 packs user(160) + revoked(8) + executedTotal(88) = 256
    ///      exactly. Slot 1 holds the pinned destination. The second slot costs one
    ///      cold SSTORE at registration and one cold SLOAD per execution, which buys
    ///      immunity to a factory changing its answer after the user consented.
    struct RuleState {
        address user;            // non-zero means registered
        bool    revoked;
        uint88  executedTotal;
        address destination;     // pinned at registration, never recomputed
    }

    struct Velocity {
        uint64  day;
        uint192 spent;
    }

    mapping(bytes32 => RuleState) public state;
    mapping(bytes32 => bool)      public consumed;   // idempotency keys
    mapping(address => Velocity)  public velocity;
    mapping(address => bool)      public factories;
    mapping(address => bool)      public keepers;

    /// @notice Per-user daily ceiling. Deliberately NOT global: a shared ceiling lets
    ///         one funded account halt the system for everyone, every day, cheaply.
    uint256 public dailyLimit;

    event RuleRegistered(
        bytes32 indexed ruleHash, address indexed user, bytes32 indexed subjectId,
        address factory, uint8 ruleType, uint128 maxPerExecution, uint128 maxTotal,
        uint64 expiry, address destination
    );
    event RuleRevoked(bytes32 indexed ruleHash, address indexed user);
    event Executed(
        bytes32 indexed ruleHash, bytes32 indexed idemKey,
        address indexed user, address destination, uint256 amount
    );
    event FactorySet(address indexed factory, bool allowed);
    event KeeperSet(address indexed keeper, bool allowed);
    event DailyLimitSet(uint256 previous, uint256 next);

    error NotKeeper();
    error NotRuleOwner();
    error Replay();
    error Expired();
    error ExpiryTooFar();
    error BadAmount();
    error BadCaps();
    error BadPeriod();
    error BadDestination();
    error NotAContract();
    error NotRegistered();
    error AlreadyRegistered();
    error AlreadyRevoked();
    error RuleRevokedError();
    error OverTotal();
    error VelocityExceeded();
    error DailyLimitTooLarge();
    error FactoryNotRegistered();
    error NotSoleOwner();
    error DestinationMismatch();

    constructor(address initialOwner, uint48 initialDelay, uint256 initialDailyLimit)
        TimelockedAdmin(initialOwner, initialDelay)
    {
        if (initialDailyLimit > type(uint192).max) revert DailyLimitTooLarge();
        dailyLimit = initialDailyLimit;
        emit DailyLimitSet(0, initialDailyLimit);
    }

    /// @dev Domain-separated by chain and address so a rule registered here can never
    ///      be replayed against another deployment of this contract.
    function ruleHash(Rule calldata r) public view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), r));
    }

    /// @notice Index of the current period of `periodSeconds` length, from CHAIN time.
    /// @dev THE single clock for the whole system. Keepers deriving a scheduled
    ///      idempotency key MUST read this rather than computing from server time: a
    ///      disagreement produces a DIFFERENT key, not a collision, so the consumed
    ///      map cannot catch it and the rule double-executes. The velocity window
    ///      below uses the same function, so keeper and contract can never diverge.
    function currentPeriod(uint64 periodSeconds) public view returns (uint64) {
        if (periodSeconds == 0) revert BadPeriod();
        // Boundaries are chain-defined and identical for every reader. Not exploitable.
        // forge-lint: disable-next-line(block-timestamp)
        return uint64(block.timestamp / periodSeconds);
    }

    // ---------------------------------------------------------------- user surface

    /// @notice Register a rule. Only the user may register their own.
    /// @dev On-chain registration rather than an EIP-712 signature: Weself users hold
    ///      Circle SCA wallets, so a signature path would depend on ERC-1271. A plain
    ///      call works for every wallet type and makes the rule a public, auditable fact.
    ///
    ///      A revoked rule can never be re-registered: state[h] stays populated and
    ///      AlreadyRegistered fires. Callers re-enabling a previously revoked rule MUST
    ///      increment r.salt, which is what that field exists for.
    function registerRule(Rule calldata r) external whenNotPaused returns (bytes32 h) {
        if (msg.sender != r.user) revert NotRuleOwner();
        if (!factories[r.factory]) revert FactoryNotRegistered();
        // Validator drift is seconds; rule lifetimes are days to a year. Not exploitable.
        // forge-lint: disable-next-line(block-timestamp)
        if (r.expiry <= block.timestamp) revert Expired();
        // forge-lint: disable-next-line(block-timestamp)
        if (r.expiry > block.timestamp + MAX_RULE_LIFETIME) revert ExpiryTooFar();
        if (r.maxPerExecution == 0) revert BadCaps();
        if (r.maxTotal < r.maxPerExecution) revert BadCaps();
        if (r.maxTotal > uint128(type(uint88).max)) revert BadCaps();
        if (!IWeselfVaultFactory(r.factory).isSoleOwner(r.subjectId, r.user)) revert NotSoleOwner();

        // Pin the destination at the moment of consent. IWeselfVaultFactory requires
        // predictVault to be pure with respect to chain state and to answer before
        // deployment, so this is the same address every later execution must produce.
        address dest = IWeselfVaultFactory(r.factory).predictVault(r.subjectId);
        if (dest == address(0)) revert BadDestination();

        h = ruleHash(r);
        if (state[h].user != address(0)) revert AlreadyRegistered();
        state[h] = RuleState({user: r.user, revoked: false, executedTotal: 0, destination: dest});

        emit RuleRegistered(
            h, r.user, r.subjectId, r.factory, r.ruleType,
            r.maxPerExecution, r.maxTotal, r.expiry, dest
        );
    }

    /// @notice Cancel a rule. Takes effect immediately and cannot be undone.
    /// @dev Deliberately NOT pausable: a user must always be able to withdraw authority,
    ///      including while the system is paused. This is the second of the user's two
    ///      kill switches; the first is revoking the Permit2 allowance directly, which
    ///      needs no cooperation from this contract at all.
    function revokeRule(bytes32 h) external {
        RuleState storage st = state[h];
        if (st.user != msg.sender) revert NotRuleOwner();
        if (st.revoked) revert AlreadyRevoked();
        st.revoked = true;
        emit RuleRevoked(h, msg.sender);
    }

    // ------------------------------------------------------------- keeper surface

    /// @notice Execute one authorised movement.
    /// @param idemKey Deterministic key. Event-triggered:
    ///        keccak256(ruleHash, triggerTxHash, triggerLogIndex). Scheduled:
    ///        keccak256(ruleHash, periodIndex) where periodIndex comes from
    ///        currentPeriod() above, never from server time. Consumed on-chain, so a
    ///        keeper restarting mid-run cannot double-execute.
    function execute(Rule calldata r, uint256 amount, bytes32 idemKey)
        external
        nonReentrant
        whenNotPaused
    {
        if (!keepers[msg.sender]) revert NotKeeper();
        if (consumed[idemKey]) revert Replay();
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp > r.expiry) revert Expired();
        if (amount == 0 || amount > r.maxPerExecution) revert BadAmount();
        if (!factories[r.factory]) revert FactoryNotRegistered();

        bytes32 h = ruleHash(r);
        RuleState storage st = state[h];
        if (st.user == address(0)) revert NotRegistered();
        if (st.revoked) revert RuleRevokedError();

        uint256 newTotal = uint256(st.executedTotal) + amount;
        if (newTotal > r.maxTotal) revert OverTotal();

        uint64 today = currentPeriod(1 days);
        Velocity storage v = velocity[r.user];
        uint256 spent = v.day == today ? uint256(v.spent) : 0;
        // Refuse this execution only. Never auto-pause: that would make tripping the
        // limit a cheap denial of service against the whole system.
        if (spent + amount > dailyLimit) revert VelocityExceeded();

        address pinned = st.destination;

        // --- effects before interactions ---
        consumed[idemKey] = true;
        // safe: registration rejects maxTotal > type(uint88).max, newTotal <= maxTotal
        // above, and maxTotal is inside ruleHash so it cannot differ from registration.
        // forge-lint: disable-next-line(unsafe-typecast)
        st.executedTotal = uint88(newTotal);
        v.day = today;
        // safe: spent + amount <= dailyLimit, and dailyLimit is bounded to uint192 max
        // in both the constructor and setDailyLimit.
        // forge-lint: disable-next-line(unsafe-typecast)
        v.spent = uint192(spent + amount);

        // --- interactions ---
        IWeselfVaultFactory f = IWeselfVaultFactory(r.factory);
        if (!f.isSoleOwner(r.subjectId, r.user)) revert NotSoleOwner();

        // Both checks compare against the PINNED address, never against each other.
        // The first catches a factory that changed its derivation; the second catches
        // one that deploys somewhere other than it predicts.
        if (f.predictVault(r.subjectId) != pinned) revert DestinationMismatch();
        if (f.ensureVault(r.subjectId) != pinned) revert DestinationMismatch();

        // safe: amount <= maxPerExecution (uint128), well below uint160 max.
        // forge-lint: disable-next-line(unsafe-typecast)
        IPermit2(PERMIT2).transferFrom(r.user, pinned, uint160(amount), USDC);

        emit Executed(h, idemKey, r.user, pinned, amount);
    }

    // -------------------------------------------------------------- admin surface

    /// @notice Permit a factory to answer destination queries. GRANTS authority, so it
    ///         is timelocked: a rogue factory would capture every future execution of
    ///         every rule that names it. The delay is the window in which the pending
    ///         Proposed event can be seen and users can revoke their own allowances.
    /// @dev The body runs only on the executing call, never on the proposing one.
    function allowFactory(address factory)
        external
        onlyOwner
        nonZeroAddress(factory)
        timelocked
    {
        if (factory.code.length == 0) revert NotAContract();
        // Conformance probe. IWeselfVaultFactory requires predictVault not to revert
        // for an unknown id; a factory that fails this cannot be registered.
        IWeselfVaultFactory(factory).predictVault(bytes32(0));
        factories[factory] = true;
        emit FactorySet(factory, true);
    }

    /// @notice Withdraw a factory's permission. REMOVES authority, so it is never
    ///         timelocked and the guardian may call it.
    /// @dev Without this split the only instant response to a compromised factory is
    ///      pause(), which halts auto-save for every product at once. Not pausable
    ///      either: revocation must work while the system is halted.
    function revokeFactory(address factory) external onlyOwnerOrGuardian {
        factories[factory] = false;
        emit FactorySet(factory, false);
    }

    /// @dev NOT timelocked, deliberately. A keeper can only trigger rules users already
    ///      registered, within their caps, to their own vaults, so a compromised keeper
    ///      cannot steal. Making rotation wait 48h would turn a lost key into a two-day
    ///      outage, which is strictly worse than the marginal risk.
    function setKeeper(address keeper, bool allowed) external onlyOwner {
        keepers[keeper] = allowed;
        emit KeeperSet(keeper, allowed);
    }

    function setDailyLimit(uint256 next) external onlyOwner timelocked {
        // Bounded so the uint192 velocity cast can never truncate. Without this a
        // careless owner call would silently disable the daily limit it appears to set.
        if (next > type(uint192).max) revert DailyLimitTooLarge();
        emit DailyLimitSet(dailyLimit, next);
        dailyLimit = next;
    }
}
