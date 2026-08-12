// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ArcDecimals} from "../primitives/ArcDecimals.sol";

contract ArcDecimalsTest is Test {
    using ArcDecimals for uint256;

    function test_KnownValues() public pure {
        assertEq(uint256(1 ether).to6(), 1_000_000);          // 1 USDC
        assertEq(uint256(0.94 ether).to6(), 940_000);         // the live tip net
        assertEq(uint256(0.06 ether).to6(), 60_000);          // the live tip fee
        assertEq(uint256(1_000_000).to18(), 1 ether);
    }

    /// @notice The exact failure that broke the keeper: 18dp passed where 6dp expected.
    function test_RevertsOnPrecisionLoss() public {
        vm.expectRevert(abi.encodeWithSelector(ArcDecimals.PrecisionLoss.selector, 1));
        this.convert(1);
    }
    function convert(uint256 x) external pure returns (uint256) { return x.to6(); }

    function test_FloorDiscardsDust() public pure {
        assertEq(uint256(1 ether + 1).to6Floor(), 1_000_000);
        assertEq(uint256(999_999_999_999).to6Floor(), 0);
    }

    function test_IsExact() public pure {
        assertTrue(uint256(1 ether).isExact());
        assertFalse(uint256(1 ether + 1).isExact());
    }

    function testFuzz_RoundTrip(uint128 amount6) public pure {
        assertEq(uint256(amount6).to18().to6(), uint256(amount6));
    }

    function testFuzz_FloorNeverExceeds(uint256 amount18) public pure {
        vm.assume(amount18 < type(uint256).max / 2);
        assertLe(uint256(amount18).to6Floor() * 1e12, amount18);
    }
}
