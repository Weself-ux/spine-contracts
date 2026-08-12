// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

/// @title TimelockedAdmin
/// @notice Ecosystem admin base. Ships with delay = 0 on testnet and is raised to a
///         real delay at mainnet by parameter, never by redeploy or migration.
/// @dev Same bytecode both environments. `delay` is one-way: it can only increase
///      once non-zero, so a stolen owner key cannot zero it out and act in one block.
abstract contract TimelockedAdmin is Ownable2Step, Pausable {
    /// @notice Window after `eta` in which a matured proposal stays executable.
    uint48 public constant GRACE_PERIOD = 14 days;

    /// @notice Ceiling on delay. Prevents a fat-fingered value bricking admin forever.
    uint48 public constant MAX_DELAY = 30 days;

    uint48 public delay;

    /// @dev keccak256(msg.data) => timestamp the proposal was recorded.
    mapping(bytes32 => uint256) public proposedAt;

    event Proposed(bytes32 indexed id, uint256 eta);
    event Executed(bytes32 indexed id);
    event Cancelled(bytes32 indexed id);
    event DelaySet(uint48 previous, uint48 next);

    error DelayCannotDecrease();
    error DelayTooLong();
    error NotProposed();
    error TooEarly(uint256 eta);
    error Stale(uint256 expiredAt);

    constructor(address initialOwner, uint48 initialDelay) Ownable(initialOwner) {
        if (initialDelay > MAX_DELAY) revert DelayTooLong();
        delay = initialDelay;
        emit DelaySet(0, initialDelay);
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

    /// @notice Emergency stop. NEVER timelocked -- a kill switch that waits is not one.
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Resume. Owner-only, deliberately not delegated.
    function unpause() external onlyOwner {
        _unpause();
    }
}
