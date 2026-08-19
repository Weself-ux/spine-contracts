// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

/// @title TimelockedAdmin
/// @notice Ecosystem admin base. Ships with a short delay on testnet and is raised to a
///         real delay at mainnet by parameter, never by redeploy or migration.
/// @dev Same bytecode both environments. `delay` is one-way: it can only increase
///      once non-zero, so a stolen owner key cannot zero it out and act in one block.
///
///      Asymmetry is the organising principle: granting authority waits, removing it
///      never does. setGuardian is timelocked; clearGuardian is not. pause is never
///      timelocked; unpause is owner-only. renounceOwnership is disabled outright,
///      because on an immutable contract it is a one-call permanent loss of the kill
///      switch, factory revocation, and keeper rotation together.
abstract contract TimelockedAdmin is Ownable2Step, Pausable {
    /// @notice Window after `eta` in which a matured proposal stays executable.
    uint48 public constant GRACE_PERIOD = 14 days;

    /// @notice Ceiling on delay. Prevents a fat-fingered value bricking admin forever.
    uint48 public constant MAX_DELAY = 30 days;

    uint48 public delay;

    /// @notice May pause and revoke authority. May never unpause, grant, or set a parameter.
    /// @dev Set to the owner at construction, so it changes nothing until a second key
    ///      exists. It becomes real protection only when that key lives on different
    ///      hardware than the owner key.
    address public guardian;

    /// @dev keccak256(msg.data) => timestamp the proposal was recorded.
    mapping(bytes32 => uint256) public proposedAt;

    event Proposed(bytes32 indexed id, uint256 eta);
    event Executed(bytes32 indexed id);
    event Cancelled(bytes32 indexed id);
    event DelaySet(uint48 previous, uint48 next);
    event GuardianSet(address indexed previous, address indexed next);

    error DelayCannotDecrease();
    error DelayTooLong();
    error NotProposed();
    error TooEarly(uint256 eta);
    error Stale(uint256 expiredAt);
    error NotOwnerOrGuardian();
    error RenounceDisabled();
    error NoGuardian();
    error ZeroAddressNotAllowed();

    constructor(address initialOwner, uint48 initialDelay) Ownable(initialOwner) {
        if (initialDelay > MAX_DELAY) revert DelayTooLong();
        delay = initialDelay;
        guardian = initialOwner;
        emit DelaySet(0, initialDelay);
        emit GuardianSet(address(0), initialOwner);
    }

    /// @notice Owner or guardian. Used ONLY on calls that reduce authority.
    modifier onlyOwnerOrGuardian() {
        if (msg.sender != owner() && msg.sender != guardian) revert NotOwnerOrGuardian();
        _;
    }

    /// @dev Place BEFORE timelocked on any setter, so a zero-address mistake reverts on
    ///      the proposing call rather than after the delay has already been served.
    modifier nonZeroAddress(address a) {
        if (a == address(0)) revert ZeroAddressNotAllowed();
        _;
    }

    /// @notice Gates a privileged call behind the timelock.
    /// @dev Call once to propose, again after `eta` to execute. The proposal id is
    ///      keccak256(msg.data), so the second call must be byte-identical: a proposal
    ///      cannot be executed with different arguments than it was proposed with.
    modifier timelocked() {
        if (delay == 0) {
            _;
        } else {
            bytes32 id = keccak256(msg.data);
            uint256 p = proposedAt[id];
            if (p == 0) {
                proposedAt[id] = block.timestamp;
                emit Proposed(id, block.timestamp + delay);
                return;
            }
            uint256 eta = p + delay;
            // Timestamp drift is seconds; the delay is hours or days. Not exploitable.
            // forge-lint: disable-next-line(block-timestamp)
            if (block.timestamp < eta) revert TooEarly(eta);
            // forge-lint: disable-next-line(block-timestamp)
            if (block.timestamp > eta + GRACE_PERIOD) revert Stale(eta + GRACE_PERIOD);
            delete proposedAt[id];
            emit Executed(id);
            _;
        }
    }

    /// @notice Eta of a pending proposal, or 0 if nothing is pending for `id`.
    /// @dev Uses the CURRENT delay, matching the timelocked modifier exactly. Delay only
    ///      ever increases, so a raise between propose and execute moves both together.
    function etaOf(bytes32 id) external view returns (uint256) {
        uint256 p = proposedAt[id];
        if (p == 0) return 0;
        return p + delay;
    }

    /// @notice Abandon a pending proposal.
    function cancelProposal(bytes32 id) external onlyOwner {
        if (proposedAt[id] == 0) revert NotProposed();
        delete proposedAt[id];
        emit Cancelled(id);
    }

    /// @notice Raise the timelock delay. Never lowers. Itself timelocked once non-zero.
    function setDelay(uint48 next) external onlyOwner timelocked {
        if (next > MAX_DELAY) revert DelayTooLong();
        if (delay != 0 && next < delay) revert DelayCannotDecrease();
        emit DelaySet(delay, next);
        delay = next;
    }

    /// @notice Hand the pause key to a second address. Timelocked: this GRANTS authority.
    function setGuardian(address next) external onlyOwner nonZeroAddress(next) timelocked {
        emit GuardianSet(guardian, next);
        guardian = next;
    }

    /// @notice Drop the guardian. NEVER timelocked -- this REMOVES authority.
    /// @dev The escape hatch for a compromised guardian key. Pause reverts to owner-only
    ///      until a replacement is proposed through the timelock.
    function clearGuardian() external onlyOwner {
        address previous = guardian;
        if (previous == address(0)) revert NoGuardian();
        guardian = address(0);
        emit GuardianSet(previous, address(0));
    }

    /// @notice Emergency stop. NEVER timelocked -- a kill switch that waits is not one.
    /// @dev Guardian may pause. Guardian may NOT unpause: a compromised guardian key can
    ///      cost availability, never continuity.
    function pause() external onlyOwnerOrGuardian {
        _pause();
    }

    /// @notice Resume. Owner-only, deliberately not delegated.
    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice Permanently disabled.
    /// @dev Inherited from Ownable and never wanted here. One call would zero the owner
    ///      on a contract that cannot be replaced, destroying pause, factory revocation
    ///      and keeper rotation with no recovery path.
    function renounceOwnership() public pure override {
        revert RenounceDisabled();
    }
}
