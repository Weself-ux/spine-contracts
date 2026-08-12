// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title ArcDecimals
/// @notice Conversion between Arc's two USDC precisions.
/// @dev Native USDC (msg.value, plain sends) is 18-decimal. The ERC-20 interface
///      at 0x3600...0000, Permit2, and every token amount are 6-decimal. Both refer
///      to the same balance on one shared ledger.
///
///      Getting this backwards is a 1e12 error: a $1 tip becomes $1,000,000,000,000
///      or $0.000000000001. It has already bitten TipRouter and the spine keeper.
///      Convert here, never by hand.
library ArcDecimals {
    uint256 internal constant SCALE = 1e12;

    error PrecisionLoss(uint256 amount18);

    /// @notice 18dp -> 6dp. Reverts rather than silently truncating.
    /// @dev Any non-zero remainder means value would vanish. Callers that genuinely
    ///      want floor semantics must use to6Floor and say so explicitly.
    function to6(uint256 amount18) internal pure returns (uint256) {
        if (amount18 % SCALE != 0) revert PrecisionLoss(amount18);
        return amount18 / SCALE;
    }

    /// @notice 18dp -> 6dp, discarding sub-cent dust. Use only where loss is intended.
    function to6Floor(uint256 amount18) internal pure returns (uint256) {
        return amount18 / SCALE;
    }

    /// @notice 6dp -> 18dp. Always exact.
    function to18(uint256 amount6) internal pure returns (uint256) {
        return amount6 * SCALE;
    }

    /// @notice True if `amount18` converts to 6dp with no remainder.
    function isExact(uint256 amount18) internal pure returns (bool) {
        return amount18 % SCALE == 0;
    }
}
