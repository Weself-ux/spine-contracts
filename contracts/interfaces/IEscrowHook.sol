// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

/*
 * SPINE-OWNED INTERFACE - IEscrowHook
 *
 * Consumed by JubileEscrow (and Parte group-checkout escrows in V2).
 *
 * SECURITY INVARIANTS (enforced by caller escrow contract):
 *   1. ZERO RELEASE AUTHORITY: Hooks are observers/signalers only. They cannot
 *      initiate transfers, alter payees, or modify the Offer-stamped fee split.
 *   2. NON-BLOCKING & GAS-BOUNDED: Every call MUST be wrapped in try/catch with
 *      a hard gas stipend (recommended: 150_000 gas). Failure emits a diagnostic
 *      event on the escrow and MUST NEVER revert fund/release/refund.
 *   3. NO PERSONAL DATA ON-CHAIN: All identity keys are layer-1/layer-2 hashes
 *      derived via @weself/core (NAMESPACE.USER / NAMESPACE.ORDER).
 */
interface IEscrowHook is IERC165 {
    enum EscrowOutcome {
        Released,         // Buyer confirmed or post-delivery inspection clock expired
        RefundedExpiry,   // Unfulfilled order expired (expiredAt reached)
        RefundedCancel,   // Pre-fulfilment cancellation (buyer/seller/moderation)
        DisputeBuyerWin,  // Pre-release dispute resolved 100% to buyer
        DisputeSellerWin, // Pre-release dispute resolved 100% to seller
        DisputeSplit      // Pre-release dispute resolved via split ruling
    }

    struct SettlementReport {
        bytes32 orderIdB32;           // keccak256("weself:v1:order:" + orderId)
        bytes32 buyerWeselfIdB32;     // keccak256("weself:v1:user:" + buyerWeselfId)
        bytes32 sellerWeselfIdB32;    // keccak256("weself:v1:user:" + sellerWeselfId)
        bytes32 categoryIdHash;       // keccak256(categorySlug)
        uint8   feeBand;              // 0=A, 1=B, 2=C, 3=D
        uint8   riskBand;             // Separate from feeBand (0=A..3=D)
        uint16  feeScheduleVersion;   // Stamped inside signed Offer
        uint8   paymentRail;          // 0=Wallet, 1=BankCPN, 2=Card
        EscrowOutcome outcome;
        uint256 itemAmount;           // 6dp USDC
        uint256 shippingAmount;       // 6dp USDC
        uint256 sellerCommission;     // 6dp USDC (deducted from seller)
        uint256 buyerBaseFee;         // 6dp USDC (paid by buyer on item only)
        uint256 railSurcharge;        // 6dp USDC (grossed-up processor recovery)
        uint256 taxAmount;            // 6dp USDC (routed to tax pool)
        uint256 netToSeller;          // 6dp USDC (0 on full refund)
        uint256 refundedToBuyer;      // 6dp USDC (0 on full release)
        uint64  settledAt;            // Chain block.timestamp
    }

    struct DisputeReport {
        bytes32 orderIdB32;
        bytes32 openedByWeselfIdB32;
        bytes32 counterpartyWeselfIdB32;
        bytes32 categoryIdHash;
        bytes32 evidenceBundleHash;
        uint8   tier;                 // 0, 1, 2, or 3
        uint8   phase;                // 0=PreRelease, 1=PostReleaseReturn
        uint64  openedAt;             // Chain block.timestamp
    }

    /// @notice Fired after an escrow confirms funded (balanceOf >= buyerTotal).
    /// @dev Must be gas-bounded and non-reverting from the escrow's perspective.
    function onEscrowFunded(
        bytes32 orderIdB32,
        bytes32 buyerWeselfIdB32,
        bytes32 sellerWeselfIdB32,
        uint256 buyerTotal,
        uint64  fundedAt
    ) external;

    /// @notice Fired after fulfilment adapter starts the inspection clock.
    /// @dev Adapters start clocks only; neither adapter nor hook can release.
    function onFulfilmentStarted(
        bytes32 orderIdB32,
        uint8   adapterType,          // 0=Shippable..5=Metered
        bytes32 deliverableHash,
        uint64  inspectionOpensAt,
        uint64  holdUntil
    ) external;

    /// @notice Fired after final settlement (release, refund, or dispute payout).
    /// @dev Emits canonical accounting + reputation facts; triggers optional
    ///      post-settlement vendor split-routing notifications off-chain.
    function onEscrowSettled(SettlementReport calldata report) external;

    /// @notice Fired when an order enters or escalates in the dispute ladder.
    function onDisputeEscalated(DisputeReport calldata report) external;
}
