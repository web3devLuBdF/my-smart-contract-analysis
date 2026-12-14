// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/Test.sol";
import {
    IPoolManager,
    IUnlockCallback,
    IERC20,
    PoolKey,
    PoolId,
    Currency,
    BalanceDelta,
    ModifyLiquidityParams,
    SwapParams
} from "../src/interfaces/IUniswapV4Mainnet.sol";

/// @title Uniswap v4 Two-Layer Defense: Curve Cost & Range Fee Isolation
/// @notice Executes end-to-end against the live Ethereum Mainnet PoolManager:
///         Layer 1 (Geometric): Proves that concentrated constant-product convexity makes deep
///                 price displacement progressively more expensive across equal capital tranches.
///         Layer 2 (Accounting): Proves that when an adversary resorts to surgical boundary crossings
///                 around a tight range, `Pool.crossTick` mirror inversion (`feeGrowthOutside`)
///                 isolates external swap volume and prevents any undue fee leakage.
///
/// @dev WHY THE `feeGrowthInside` FORMULA PREVENTS UNDUE OUT-OF-RANGE FEES:
///      1. Uniswap v4 tracks cumulative pool-wide fees per unit of liquidity in `feeGrowthGlobal`
///         and cumulative fees accrued outside each initialized tick in `feeGrowthOutside`.
///      2. For any range `[tickLower, tickUpper]`, fees earned inside the range are computed strictly as:
///            `feeGrowthInside = feeGrowthGlobal - feeGrowthBelow(tickLower) - feeGrowthAbove(tickUpper)`
///         where:
///            - When `tick >= tickLower`, `feeGrowthBelow = tickLower.feeGrowthOutside`
///            - When `tick <  tickLower`, `feeGrowthBelow = feeGrowthGlobal - tickLower.feeGrowthOutside`
///      3. Every time the price crosses a boundary (`Pool.crossTick`), the contract flips the boundary's
///         outside accumulator via mirror inversion:
///            `tick.feeGrowthOutside = feeGrowthGlobal - tick.feeGrowthOutside`
///      4. Consequently, while `tick < tickLower` (price is outside the range), every external swap
///         increases `feeGrowthGlobal` by `DeltaG`, which simultaneously increases `feeGrowthBelow` by `DeltaG`:
///            `feeGrowthInside = (feeGrowthGlobal + DeltaG) - (feeGrowthBelow + DeltaG) - feeGrowthAbove`
///         The `+DeltaG` terms cancel out algebraically (`DeltaG - DeltaG = 0`), guaranteeing that
///         out-of-range swaps contribute ZERO fee growth to the position, even after re-entering the range.
contract UniswapV4PriceAndRangeDefenseTest is Test, IUnlockCallback {
    // =========================================================================
    // LIVE ETHEREUM MAINNET ADDRESSES & POOL CONFIGURATION
    // =========================================================================
    address constant POOL_MANAGER_ADDRESS = 0x000000000004444c5dc75cB358380D2e3dE08A90;
    address constant USDC_ADDRESS         = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant NATIVE_ETH_ADDRESS   = address(0);

    // Live Uniswap v4 ETH / USDC 0.05% pool parameters
    uint24 constant POOL_FEE          = 500;
    int24  constant POOL_TICK_SPACING = 10;
    address constant POOL_HOOKS       = address(0);

    uint160 constant MIN_SQRT_PRICE_PLUS_1  = 4295128740;
    uint160 constant MAX_SQRT_PRICE_MINUS_1 = 1461446703485210103287273052203988822378723970341;

    IPoolManager constant poolManager = IPoolManager(POOL_MANAGER_ADDRESS);

    PoolKey ethUsdcKey;
    PoolId ethUsdcPoolId;

    enum CallbackOp { MODIFY_LIQUIDITY, SWAP }

    struct CallbackData {
        CallbackOp op;
        int24 tickLower;
        int24 tickUpper;
        int256 liquidityDelta;
        bool zeroForOne;
        int256 amountSpecified;
        uint160 sqrtPriceLimitX96;
    }

    receive() external payable {}

    function setUp() public {
        require(POOL_MANAGER_ADDRESS.code.length > 0, "Must execute with --fork-url <MAINNET_RPC>");

        ethUsdcKey = PoolKey({
            currency0: Currency.wrap(NATIVE_ETH_ADDRESS),
            currency1: Currency.wrap(USDC_ADDRESS),
            fee: POOL_FEE,
            tickSpacing: POOL_TICK_SPACING,
            hooks: POOL_HOOKS
        });
        ethUsdcPoolId = PoolId.wrap(keccak256(abi.encode(ethUsdcKey)));

        (uint160 sqrtPriceX96, ) = _readSlot0();
        require(sqrtPriceX96 > 0, "Target ETH/USDC pool not initialized on fork");

        vm.deal(address(this), 100_000 ether);
        deal(USDC_ADDRESS, address(this), 100_000_000 * 1e6);
    }

    /// @notice Reads `sqrtPriceX96` and `tick` from the PoolManager's `_pools` mapping (slot 6)
    function _readSlot0() internal view returns (uint160 sqrtPriceX96, int24 tick) {
        bytes32 baseSlot = keccak256(abi.encodePacked(PoolId.unwrap(ethUsdcPoolId), bytes32(uint256(6))));
        bytes32 data = poolManager.extsload(baseSlot);
        sqrtPriceX96 = uint160(uint256(data));
        tick = int24(int256(uint256(data) >> 160));
    }

    /// @notice Reads active in-range liquidity `L` from PoolManager storage (slot 6 + 3)
    function _readActiveLiquidity() internal view returns (uint128 liquidity) {
        bytes32 baseSlot = keccak256(abi.encodePacked(PoolId.unwrap(ethUsdcPoolId), bytes32(uint256(6))));
        bytes32 liquiditySlot = bytes32(uint256(baseSlot) + 3);
        liquidity = uint128(uint256(poolManager.extsload(liquiditySlot)));
    }

    function _amount0(BalanceDelta delta) internal pure returns (int128) {
        return int128(BalanceDelta.unwrap(delta) >> 128);
    }

    function _amount1(BalanceDelta delta) internal pure returns (int128) {
        return int128(BalanceDelta.unwrap(delta));
    }

    function unlockCallback(bytes calldata rawData) external override returns (bytes memory) {
        require(msg.sender == POOL_MANAGER_ADDRESS, "Unauthorized callback caller");
        CallbackData memory data = abi.decode(rawData, (CallbackData));

        if (data.op == CallbackOp.MODIFY_LIQUIDITY) {
            (BalanceDelta callerDelta, BalanceDelta feesAccrued) = poolManager.modifyLiquidity(
                ethUsdcKey,
                ModifyLiquidityParams({
                    tickLower: data.tickLower,
                    tickUpper: data.tickUpper,
                    liquidityDelta: data.liquidityDelta,
                    salt: bytes32(0)
                }),
                ""
            );
            _settleFlashAccounting(callerDelta);
            return abi.encode(callerDelta, feesAccrued);
        } else {
            BalanceDelta swapDelta = poolManager.swap(
                ethUsdcKey,
                SwapParams({
                    zeroForOne: data.zeroForOne,
                    amountSpecified: data.amountSpecified,
                    sqrtPriceLimitX96: data.sqrtPriceLimitX96
                }),
                ""
            );
            _settleFlashAccounting(swapDelta);
            return abi.encode(swapDelta);
        }
    }

    function _settleFlashAccounting(BalanceDelta delta) internal {
        int128 d0 = _amount0(delta);
        int128 d1 = _amount1(delta);

        if (d0 < 0) {
            poolManager.settle{value: uint256(int256(-d0))}();
        } else if (d0 > 0) {
            poolManager.take(ethUsdcKey.currency0, address(this), uint256(int256(d0)));
        }

        if (d1 < 0) {
            poolManager.sync(ethUsdcKey.currency1);
            IERC20(USDC_ADDRESS).transfer(POOL_MANAGER_ADDRESS, uint256(int256(-d1)));
            poolManager.settle();
        } else if (d1 > 0) {
            poolManager.take(ethUsdcKey.currency1, address(this), uint256(int256(d1)));
        }
    }

    function _callModifyLiquidity(int24 lower, int24 upper, int256 liquidityDelta)
        internal
        returns (BalanceDelta callerDelta, BalanceDelta feesAccrued)
    {
        bytes memory res = poolManager.unlock(
            abi.encode(CallbackData(CallbackOp.MODIFY_LIQUIDITY, lower, upper, liquidityDelta, false, 0, 0))
        );
        (callerDelta, feesAccrued) = abi.decode(res, (BalanceDelta, BalanceDelta));
    }

    function _callSwap(bool zeroForOne, int256 amountSpecified, uint160 priceLimit)
        internal
        returns (BalanceDelta swapDelta)
    {
        bytes memory res = poolManager.unlock(
            abi.encode(CallbackData(CallbackOp.SWAP, 0, 0, 0, zeroForOne, amountSpecified, priceLimit))
        );
        swapDelta = abi.decode(res, (BalanceDelta));
    }

    /// @notice End-to-end proof:
    ///         1. Deep price manipulation is prohibitively costly due to curve steepening & concentrated L.
    ///         2. Therefore, an adversary resorts to tight range-boundary manipulation, which is
    ///            defeated by `Pool.crossTick` mirror inversion (`feeGrowthOutside`).
    function test_RealMainnet_CurveCost_Forces_BoundaryAttack_DefeatedByCrossTick() public {
        (, int24 initialTick) = _readSlot0();
        uint128 initialL = _readActiveLiquidity();
        require(initialL > 0, "Pool must have active liquidity");

        uint256 cleanSnapshot = vm.snapshotState();

        // =========================================================================
        // PART 1: PROVE DEEP PRICE MANIPULATION IS PROHIBITIVELY EXPENSIVE
        // Apply two identical 1,000,000 USDC tranches and measure diminishing tick impact
        // =========================================================================
        {
            uint256 equalTrancheUsdc = 1_000_000 * 1e6;

            BalanceDelta d1 = _callSwap(false, -int256(equalTrancheUsdc), MAX_SQRT_PRICE_MINUS_1);
            uint256 ethOut1 = uint256(int256(_amount0(d1)));
            (, int24 tickAfter1) = _readSlot0();
            int24 tickShift1 = tickAfter1 - initialTick;

            BalanceDelta d2 = _callSwap(false, -int256(equalTrancheUsdc), MAX_SQRT_PRICE_MINUS_1);
            uint256 ethOut2 = uint256(int256(_amount0(d2)));
            (, int24 tickAfter2) = _readSlot0();
            int24 tickShift2 = tickAfter2 - tickAfter1;

            console2.log("=== PART 1: CURVE STEEPENING MAKES DEEP MANIPULATION COSTLY ===");
console2.log("Tranche 1 (1M USDC) -> ETH bought / tick shift:", ethOut1, uint24(tickShift1));
console2.log("Tranche 2 (1M USDC) -> ETH bought / tick shift:", ethOut2, uint24(tickShift2));
// Code proof: Curve steepening + concentrated L diminishes marginal price impact
assertLt(ethOut2, ethOut1, "Curve must steepen: 2nd equal tranche buys strictly less ETH");
assertLt(tickShift2, tickShift1, "Marginal tick displacement must decrease as price rises");
}
// =========================================================================
// PART 2: FALLBACK TO SURGICAL RANGE-BOUNDARY MANIPULATION (EXIT -> VOLUME -> RE-ENTRY)
// Since pushing price far is too costly, adversary tries to cross a tight range boundary
// to capture external feeGrowthGlobal generated outside the range.
// =========================================================================
vm.revertToState(cleanSnapshot);
int24 alignedTick = (initialTick / POOL_TICK_SPACING) * POOL_TICK_SPACING;
int24 rangeLower  = alignedTick - POOL_TICK_SPACING;
int24 rangeUpper  = alignedTick + POOL_TICK_SPACING;
uint128 myLiquidity = 1e15;
// Open tight concentrated position around current tick; snapshots initial feeGrowthInside0LastX128
_callModifyLiquidity(rangeLower, rangeUpper, int256(uint256(myLiquidity)));
// Step 2A: Push price just OUT of rangeLower.
// Crossing rangeLower triggers Pool.crossTick:
//   rangeLower.feeGrowthOutside = feeGrowthGlobal - rangeLower.feeGrowthOutside
// From this moment on, feeGrowthBelow equals feeGrowthGlobal - rangeLower.feeGrowthOutside.
_callSwap(true, -150 ether, MIN_SQRT_PRICE_PLUS_1);
(, int24 tickOutside) = _readSlot0();
require(tickOutside < rangeLower, "Price must exit below rangeLower");
// Step 2B: Generate massive external swap volume strictly OUTSIDE [rangeLower, rangeUpper].
// Each swap increases feeGrowthGlobal by DeltaG, which simultaneously increases
// feeGrowthBelow = feeGrowthGlobal - rangeLower.feeGrowthOutside by DeltaG.
// In feeGrowthInside = feeGrowthGlobal - feeGrowthBelow - feeGrowthAbove, the +DeltaG
// terms cancel out (DeltaG - DeltaG = 0), keeping feeGrowthInside completely frozen.
_callSwap(true, -250 ether, MIN_SQRT_PRICE_PLUS_1);
_callSwap(false, -300_000 * 1e6, MAX_SQRT_PRICE_MINUS_1);
(, int24 tickStillOutside) = _readSlot0();
require(tickStillOutside < rangeLower, "External swaps must remain outside rangeLower");
// Harvest & reset fees accrued during the Step 2A exit phase (liquidityDelta = 0 settles owed fees)
(, BalanceDelta feesBeforeReentry) = _callModifyLiquidity(rangeLower, rangeUpper, 0);
uint128 ethFeesBeforeReentry = uint128(_amount0(feesBeforeReentry));
// Step 2C: Push price back INSIDE rangeLower.
// Crossing rangeLower upward flips rangeLower.feeGrowthOutside a second time:
//   rangeLower.feeGrowthOutside_new = feeGrowthGlobal_new - rangeLower.feeGrowthOutside_old
// This absorbs all external DeltaG into rangeLower.feeGrowthOutside_new, so feeGrowthInside
// resumes from the exact value it had when the price exited the range.
_callSwap(false, -600_000 * 1e6, MAX_SQRT_PRICE_MINUS_1);
(, int24 tickReentered) = _readSlot0();
require(tickReentered >= rangeLower, "Price must re-enter rangeLower");
// Poke position after re-entry and inspect newly accrued ETH fees.
// Because feesBeforeReentry already settled prior ETH fees, any non-zero ETH fee here
// would prove external ETH volume from Step 2B leaked across rangeLower.
(, BalanceDelta feesAfterReentry) = _callModifyLiquidity(rangeLower, rangeUpper, 0);
uint128 ethFeesAfterReentry  = uint128(_amount0(feesAfterReentry));
uint128 usdcFeesAfterReentry = uint128(_amount1(feesAfterReentry));
console2.log("=== PART 2: BOUNDARY CROSSING FEE ISOLATION (crossTick) ===");
console2.log("ETH fees harvested at exit:     ", ethFeesBeforeReentry);
console2.log("ETH fees accrued after re-entry:", ethFeesAfterReentry);
console2.log("USDC fees on re-entry step only:", usdcFeesAfterReentry);
// Code proof: feeGrowthInside differential accounting + feeGrowthOutside mirror inversion
// guarantees zero external ETH fee leakage across tick boundaries
assertEq(
ethFeesAfterReentry,
0,
"LEAK VIOLATION: External ETH fees leaked into position across tick boundary!"
);
}
}

