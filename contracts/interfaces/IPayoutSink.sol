// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IPayoutSink
/// @notice On-chain half of a fiat/off-chain payout rail. The off-chain adapter
///         watches these events and reports terminal state back on-chain.
/// @dev quote() deliberately does NOT exist here. Rates are stale before a block
///      confirms; pricing lives in the weself/core TypeScript package, not in Solidity.
interface IPayoutSink {
    enum PayoutState { None, Requested, Settling, Settled, Failed, Refunded }

    event PayoutRequested(
        bytes32 indexed payoutId,
        address indexed requester,
        uint256 amount,
        bytes32 indexed corridor,
        address refundTo,
        bytes32 ref
    );
    event PayoutSettled(bytes32 indexed payoutId, bytes32 receipt);
    event PayoutFailed(bytes32 indexed payoutId, bytes32 reason);
    event PayoutRefundable(bytes32 indexed payoutId, address indexed to, uint256 amount);

    /// @notice Request an off-chain payout. Caller MUST have transferred `amount` first
    ///         or granted an allowance this contract can pull.
    /// @param payoutId Caller-supplied idempotency key. MUST be deterministic and unique.
    /// @param refundTo Where funds return if the rail fails. MUST NOT be address(0).
    /// @param ref Opaque correlation handle for the consuming product's ledger.
    function requestPayout(
        bytes32 payoutId,
        uint256 amount,
        bytes32 corridor,
        address refundTo,
        bytes32 ref
    ) external;

    function stateOf(bytes32 payoutId) external view returns (PayoutState);

    /// @notice Pull-payment refund claim. Push refunds are forbidden here: Arc's blocklist
    ///         reverts transfers at runtime, and a failed push must never trap funds.
    function claimRefund(bytes32 payoutId, address to) external returns (uint256 amount);
}
