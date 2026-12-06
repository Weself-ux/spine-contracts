// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimelockedAdmin} from "../primitives/TimelockedAdmin.sol";
import {PullPayment} from "../primitives/PullPayment.sol";

interface IPermit2Split {
    function transferFrom(address from, address to, uint160 amount, address token) external;
}

/// @title TipSplitBatcher
/// @notice Async co-host tip-split distributor for Weself (T3). Executes
///         creator-registered co-host split rules via Permit2 AllowanceTransfer
///         in a single keeper transaction, isolating blocklisted co-hosts via
///         PullPayment so one blocked recipient never halts the rest of a split.
///
/// @dev IMMUTABLE BY DESIGN. MUST NEVER sit behind a proxy. Deliberately separate
///      from PolicyExecutor (which enforces strict self-custody: sole-owner vaults
///      only). Only primary creators who explicitly call registerSplitRule AND grant
///      a separate capped Permit2 allowance to this contract are reachable.
///
///      Power boundaries:
///        - Holds ZERO unallocated funds; only holds PullPayment claimable balances
///          when a co-host push fails (e.g. Arc blocklist). No admin withdrawal path.
///        - Rounding dust from integer bps division never leaves the primary
///          creator's wallet (zero dust loss, zero leftover contract balance).
///        - No assertion on this contract's own USDC balance (dust-safe on Arc).
///        - No receive()/fallback() (not payable; 6-decimal ERC-20 USDC only).
contract TipSplitBatcher is TimelockedAdmin, PullPayment {
    address public constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address public constant USDC    = 0x3600000000000000000000000000000000000000;

    uint16 public constant BPS_DENOMINATOR = 10_000;
    uint8  public constant MAX_COHOSTS = 8;
    uint64 public constant MAX_RULE_LIFETIME = 365 days;

    struct SplitShare {
        address recipient; // Co-host wallet address (non-zero, != primary, unique)
        uint16  bps;       // Basis points of net tip (1..9999; 2500 = 25.00%)
    }

    struct SplitRule {
        address      primary;         // Creator authorising splits from their wallet
        SplitShare[] cohosts;         // 1..8 co-hosts; sum(bps) < 10_000 (primary keeps remainder)
        uint128      maxPerExecution; // Max total co-host payout per split tx (6dp USDC)
        uint128      maxTotal;        // Cumulative cap across rule lifetime (6dp USDC)
        uint64       expiry;          // Unix timestamp; <= now + 365 days
        uint64       salt;            // Increment on re-enable (revoked rules cannot re-register)
    }

    struct SplitRuleState {
        address primary;       // Non-zero means registered
        bool    revoked;
        uint88  executedTotal; // Cumulative co-host USDC moved (6dp)
    }

    struct SplitVelocity {
        uint64  day;
        uint192 spent;
    }

    mapping(bytes32 => SplitRuleState) public state;
    mapping(bytes32 => bool)           public consumed; // Event idempotency keys
    mapping(address => SplitVelocity)  public velocity;
    mapping(address => bool)           public keepers;

    /// @notice Per-primary-creator daily ceiling on total co-host split outflows (6dp USDC).
    uint256 public dailyLimit;

    event SplitRuleRegistered(
        bytes32 indexed splitRuleHash,
        address indexed primary,
        uint8 cohostCount,
        uint16 totalCohostBps,
        uint128 maxPerExecution,
        uint128 maxTotal,
        uint64 expiry
    );
    event SplitRuleRevoked(bytes32 indexed splitRuleHash, address indexed primary);
    event SplitExecuted(
        bytes32 indexed splitRuleHash,
        bytes32 indexed idemKey,
        address indexed primary,
        uint256 netTipAmount,
        uint256 totalCohostAmount
    );
    event KeeperSet(address indexed keeper, bool allowed);
    event DailyLimitSet(uint256 previous, uint256 next);

    // Distinct error names: never redeclare PullPayment or TimelockedAdmin errors.
    error NotKeeper();
    error NotSplitOwner();
    error Replay();
    error SplitExpired();
    error SplitExpiryTooFar();
    error BadSplitAmount();
    error BadSplitCaps();
    error BadPeriod();
    error NotRegistered();
    error AlreadyRegistered();
    error AlreadyRevoked();
    error SplitRuleRevokedError();
    error OverTotal();
    error VelocityExceeded();
    error DailyLimitTooLarge();
    error InvalidCohostCount();
    error SelfSplitNotAllowed();
    error DuplicateCohost();
    error ZeroBps();
    error TotalBpsTooHigh();

    constructor(address initialOwner, uint48 initialDelay, uint256 initialDailyLimit)
        TimelockedAdmin(initialOwner, initialDelay)
    {
        if (initialDailyLimit > type(uint192).max) revert DailyLimitTooLarge();
        dailyLimit = initialDailyLimit;
        emit DailyLimitSet(0, initialDailyLimit);
    }

    function payoutToken() public pure override returns (address) {
        return USDC;
    }

    /// @dev Domain-separated by chain ID and contract address.
    function splitRuleHash(SplitRule calldata r) public view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), r));
    }

    /// @notice Single chain clock matching PolicyExecutor.currentPeriod.
    function currentPeriod(uint64 periodSeconds) public view returns (uint64) {
        if (periodSeconds == 0) revert BadPeriod();
        // forge-lint: disable-next-line(block-timestamp)
        return uint64(block.timestamp / periodSeconds);
    }

    // ---------------------------------------------------------------- user surface

    /// @notice Register an async co-host split rule. Only the primary creator may register.
    function registerSplitRule(SplitRule calldata r) external whenNotPaused returns (bytes32 h) {
        if (msg.sender != r.primary) revert NotSplitOwner();
        uint256 len = r.cohosts.length;
        if (len == 0 || len > MAX_COHOSTS) revert InvalidCohostCount();
        // forge-lint: disable-next-line(block-timestamp)
        if (r.expiry <= block.timestamp) revert SplitExpired();
        // forge-lint: disable-next-line(block-timestamp)
        if (r.expiry > block.timestamp + MAX_RULE_LIFETIME) revert SplitExpiryTooFar();
        if (r.maxPerExecution == 0) revert BadSplitCaps();
        if (r.maxTotal < r.maxPerExecution) revert BadSplitCaps();
        if (r.maxTotal > uint128(type(uint88).max)) revert BadSplitCaps();

        uint256 sumBps = 0;
        for (uint256 i = 0; i < len; i++) {
            address recip = r.cohosts[i].recipient;
            uint16 bps = r.cohosts[i].bps;
            if (recip == address(0)) revert ZeroAddress();
            if (recip == r.primary) revert SelfSplitNotAllowed();
            if (bps == 0) revert ZeroBps();
            for (uint256 j = 0; j < i; j++) {
                if (r.cohosts[j].recipient == recip) revert DuplicateCohost();
            }
            sumBps += bps;
        }
        // Primary always retains >= 1 bps + rounding dust (protects Arc gas reserve).
        if (sumBps >= BPS_DENOMINATOR) revert TotalBpsTooHigh();

        h = splitRuleHash(r);
        if (state[h].primary != address(0)) revert AlreadyRegistered();

        state[h] = SplitRuleState({primary: r.primary, revoked: false, executedTotal: 0});
        // forge-lint: disable-next-line(unsafe-typecast)
        emit SplitRuleRegistered(
            h, r.primary, uint8(len), uint16(sumBps), r.maxPerExecution, r.maxTotal, r.expiry
        );
    }

    /// @notice Cancel a split rule immediately. Deliberately NOT pausable.
    function revokeSplitRule(bytes32 h) external {
        SplitRuleState storage st = state[h];
        if (st.primary != msg.sender) revert NotSplitOwner();
        if (st.revoked) revert AlreadyRevoked();
        st.revoked = true;
        emit SplitRuleRevoked(h, msg.sender);
    }

    // -------------------------------------------------------------- keeper surface

    /// @notice Execute one atomic multi-cohost split for a received tip.
    /// @param r            Exact registered SplitRule tuple.
    /// @param netTipAmount Net tip received by primary creator in 6-decimal USDC.
    /// @param idemKey      keccak256(abi.encodePacked(splitRuleHash, triggerTxHash, triggerLogIndex)).
    function executeSplit(SplitRule calldata r, uint256 netTipAmount, bytes32 idemKey)
        external
        nonReentrant
        whenNotPaused
        returns (uint256 totalOut)
    {
        if (!keepers[msg.sender]) revert NotKeeper();
        if (consumed[idemKey]) revert Replay();
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp > r.expiry) revert SplitExpired();
        if (netTipAmount == 0) revert BadSplitAmount();

        bytes32 h = splitRuleHash(r);
        SplitRuleState storage st = state[h];
        if (st.primary == address(0)) revert NotRegistered();
        if (st.revoked) revert SplitRuleRevokedError();

        uint256 len = r.cohosts.length;
        uint256[] memory shares = new uint256[](len);
        for (uint256 i = 0; i < len; i++) {
            uint256 share = (netTipAmount * uint256(r.cohosts[i].bps)) / uint256(BPS_DENOMINATOR);
            shares[i] = share;
            totalOut += share;
        }
        if (totalOut == 0 || totalOut > r.maxPerExecution) revert BadSplitAmount();

        uint256 newTotal = uint256(st.executedTotal) + totalOut;
        if (newTotal > r.maxTotal) revert OverTotal();

        uint64 today = currentPeriod(1 days);
        SplitVelocity storage v = velocity[r.primary];
        uint256 spent = v.day == today ? uint256(v.spent) : 0;
        if (spent + totalOut > dailyLimit) revert VelocityExceeded();

        // --- effects before interactions ---
        consumed[idemKey] = true;
        // forge-lint: disable-next-line(unsafe-typecast)
        st.executedTotal = uint88(newTotal);
        v.day = today;
        // forge-lint: disable-next-line(unsafe-typecast)
        v.spent = uint192(spent + totalOut);

        // --- interactions ---
        // Pull ONLY the co-hosts' exact sum; primary's share + rounding dust stay in primary's wallet.
        // forge-lint: disable-next-line(unsafe-typecast)
        IPermit2Split(PERMIT2).transferFrom(r.primary, address(this), uint160(totalOut), USDC);

        // Per-recipient PullPayment isolation: one blocklisted co-host credits claimable[cohost]
        // without reverting other co-hosts' immediate payouts.
        for (uint256 i = 0; i < len; i++) {
            if (shares[i] > 0) {
                _payOrCredit(r.cohosts[i].recipient, shares[i]);
            }
        }

        emit SplitExecuted(h, idemKey, r.primary, netTipAmount, totalOut);
    }

    // --------------------------------------------------------------- admin surface

    /// @dev NOT timelocked, matching PolicyExecutor (keeper key rotation must be instant).
    function setKeeper(address keeper, bool allowed) external onlyOwner {
        keepers[keeper] = allowed;
        emit KeeperSet(keeper, allowed);
    }

    function setDailyLimit(uint256 next) external onlyOwner timelocked {
        if (next > type(uint192).max) revert DailyLimitTooLarge();
        emit DailyLimitSet(dailyLimit, next);
        dailyLimit = next;
    }
}
