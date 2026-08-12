// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IYieldStrategy
/// @notice Spine-owned. Implementations are written by the consuming product.
/// @dev Amounts are USDC in 6-decimal ERC-20 units. Never 18-decimal native units.
interface IYieldStrategy {
    event StrategyDeposited(uint256 amount);
    event StrategyWithdrawn(address indexed to, uint256 amount);
    event StrategyHarvested(uint256 yieldAccrued);

    /// @notice Underlying asset. MUST be Arc USDC.
    function asset() external view returns (address);

    /// @notice Total value owed by this strategy, principal plus accrued yield.
    function totalAssets() external view returns (uint256);

    /// @notice Amount redeemable RIGHT NOW. May be less than totalAssets when the
    ///         venue has lockups, queues, or thin liquidity.
    /// @dev Consumers promising a withdrawal date MUST read this, not totalAssets.
    function availableLiquidity() external view returns (uint256);

    /// @notice Maximum further deposit the venue will accept. type(uint256).max if uncapped.
    function maxDeposit() external view returns (uint256);

    /// @notice Pull `amount` from msg.sender into the venue.
    /// @return deposited Actual amount deposited; MAY be less than requested.
    function deposit(uint256 amount) external returns (uint256 deposited);

    /// @notice Redeem `amount` to `to`.
    /// @dev MUST revert if amount > availableLiquidity(). Partial fills are not permitted:
    ///      a consumer that asked for a number needs that number or a revert, never a surprise.
    function withdraw(uint256 amount, address to) external returns (uint256 withdrawn);

    /// @notice Realise accrued yield. Idempotent; safe to call when nothing accrued.
    function harvest() external returns (uint256 yieldAccrued);
}
