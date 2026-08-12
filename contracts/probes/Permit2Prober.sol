// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function approve(address, uint256) external returns (bool);
    function balanceOf(address) external view returns (uint256);
}

interface IPermit2 {
    function approve(address token, address spender, uint160 amount, uint48 expiration) external;
}

/// @notice Throwaway probe: can a contract grant a Permit2 allowance on Arc?
contract Permit2Prober {
    address constant USDC    = 0x3600000000000000000000000000000000000000;
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    receive() external payable {}

    function grant(address spender, uint160 amount, uint48 expiration) external {
        IERC20(USDC).approve(PERMIT2, type(uint256).max);
        IPermit2(PERMIT2).approve(USDC, spender, amount, expiration);
    }

    function bal() external view returns (uint256) {
        return IERC20(USDC).balanceOf(address(this));
    }
}
