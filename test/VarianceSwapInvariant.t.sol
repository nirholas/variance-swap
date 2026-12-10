// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {CommonBase} from "forge-std/Base.sol";
import {StdCheats} from "forge-std/StdCheats.sol";
import {StdUtils} from "forge-std/StdUtils.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SwapParams, ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {VarianceSwapHook} from "src/hooks/VarianceSwapHook.sol";
import {ForgeTest} from "./utils/ForgeTest.sol";

/**
 * @notice Drives the vault through random sequences of deposits, withdrawals, note openings, settlements, swaps and
 * time, keeping its own ledger of every unit that went in or out so the invariants can compare the hook's books to it.
 */
contract VarianceSwapHandler is CommonBase, StdCheats, StdUtils {
    VarianceSwapHook internal immutable hook;
    PoolSwapTest internal immutable router;
    IERC20 internal immutable token0;
    IERC20 internal immutable token1;
    PoolKey internal key;

    address[] internal actors;

    uint256 public ghostDeposited;
    uint256 public ghostWithdrawn;
    uint256 public ghostPremiums;
    uint256 public ghostPaid;
    uint256 public ghostLastCumulative;
    bool public ghostVarianceWentBackwards;
    bool public ghostPayoutAboveMax;
    uint256 public opened;
    uint256 public settled;

    constructor(VarianceSwapHook _hook, PoolSwapTest _router, PoolKey memory _key) {
        hook = _hook;
        router = _router;
        key = _key;
        token0 = IERC20(Currency.unwrap(_key.currency0));
        token1 = IERC20(Currency.unwrap(_key.currency1));

        for (uint256 i = 0; i < 3; i++) {
            address a = address(uint160(0xA11CE0 + i));
            actors.push(a);
            deal(address(token1), a, 1e30);
            vm.prank(a);
            token1.approve(address(hook), type(uint256).max);
        }
        deal(address(token0), address(this), 1e30);
        deal(address(token1), address(this), 1e30);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }

    function actorAt(uint256 i) external view returns (address) {
        return actors[i];
    }

    function deposit(uint256 who, uint256 amount) external {
        address a = actors[who % actors.length];
        amount = bound(amount, 1_001, 1_000e18);
        vm.prank(a);
        try hook.deposit(amount) {
            ghostDeposited += amount;
        } catch {}
    }

    function withdraw(uint256 who, uint256 fractionBps) external {
        address a = actors[who % actors.length];
        uint256 shares = (hook.balanceOf(a) * bound(fractionBps, 1, 10_000)) / 10_000;
        if (shares == 0) return;
        vm.prank(a);
        try hook.withdraw(shares) returns (uint256 amount) {
            ghostWithdrawn += amount;
        } catch {}
    }

    function open(uint256 who, uint256 notional, uint64 term) external {
        address a = actors[who % actors.length];
        notional = bound(notional, 1e12, 500e18);
        term = uint64(bound(term, hook.minTerm(), hook.maxTerm()));
        (uint256 premium,) = hook.quote(notional);
        vm.prank(a);
        try hook.open(notional, term) {
            ghostPremiums += premium;
            opened++;
        } catch {}
    }

    function settle(uint256 seed) external {
        uint256 count = hook.noteCount();
        if (count == 0) return;
        uint256 note = seed % count;
        (address holder,, uint128 maxPayout,,, uint64 expiresAt) = hook.noteOf(note);
        if (holder == address(0)) return;
        if (block.timestamp < expiresAt) vm.warp(expiresAt);

        uint256 before = token1.balanceOf(holder);
        hook.settle(note);
        uint256 paid = token1.balanceOf(holder) - before;
        if (paid > maxPayout) ghostPayoutAboveMax = true;
        ghostPaid += paid;
        settled++;
    }

    function swap(bool zeroForOne, uint256 size) external {
        size = bound(size, 1e15, 20e18);
        try router.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(size),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        ) {}
            catch {}
        _recordVariance();
    }

    function warp(uint256 secs) external {
        vm.warp(block.timestamp + bound(secs, 1, 2 days));
    }

    function _recordVariance() internal {
        uint256 c = hook.cumulativeVariance();
        if (c < ghostLastCumulative) ghostVarianceWentBackwards = true;
        ghostLastCumulative = c;
    }
}

/**
 * @title VarianceSwapInvariantTest
 * @notice Stateful invariants for the vault: the books match the tokens, every live note is fully backed, and nothing
 * is ever paid that was not locked first.
 */
contract VarianceSwapInvariantTest is ForgeTest {
    VarianceSwapHook internal hook;
    VarianceSwapHandler internal handler;
    PoolKey internal poolKey;
    IERC20 internal collateral;

    uint160 internal constant FLAGS = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG);

    function setUp() public {
        setUpForge();
        vm.warp(1_000_000);

        hook = VarianceSwapHook(
            deployHookTo(
                "src/hooks/VarianceSwapHook.sol:VarianceSwapHook",
                FLAGS,
                abi.encode(address(manager), uint256(20), uint256(200), uint64(1 hours), uint64(7 days), "V", "V")
            )
        );
        poolKey = PoolKey(currency0, currency1, 3000, 60, IHooks(address(hook)));
        manager.initialize(poolKey, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(
            poolKey, ModifyLiquidityParams(-24000, 24000, 5e19, bytes32(0)), ZERO_BYTES
        );
        collateral = IERC20(Currency.unwrap(currency1));

        handler = new VarianceSwapHandler(hook, swapRouter, poolKey);
        targetContract(address(handler));
    }

    /// @dev The hook's ledger and its actual token balance never disagree.
    function invariant_booksMatchTheTokensHeld() public view {
        assertEq(collateral.balanceOf(address(hook)), hook.totalCollateral(), "totalCollateral != balance");
    }

    /// @dev Every unit is accounted for: what is held is what came in minus what went out.
    function invariant_collateralIsConserved() public view {
        assertEq(
            hook.totalCollateral(),
            handler.ghostDeposited() + handler.ghostPremiums() - handler.ghostWithdrawn() - handler.ghostPaid(),
            "collateral leaked or appeared"
        );
    }

    /// @dev The locked total is exactly the sum of the live notes' maximum payouts.
    function invariant_lockedIsTheSumOfLiveNotes() public view {
        uint256 sum;
        uint256 count = hook.noteCount();
        for (uint256 i = 0; i < count; i++) {
            (address holder,, uint128 maxPayout,,,) = hook.noteOf(i);
            if (holder != address(0)) sum += maxPayout;
        }
        assertEq(hook.totalLocked(), sum, "totalLocked drifted from the live notes");
    }

    /// @dev The solvency claim: the vault can always pay the worst case of everything it has written.
    function invariant_theVaultCoversEveryLiveNote() public view {
        assertLe(hook.totalLocked(), hook.totalCollateral(), "written more than it holds");
    }

    /// @dev No live note can ever be owed more than was locked for it.
    function invariant_noNoteOwesMoreThanItLocked() public view {
        uint256 count = hook.noteCount();
        for (uint256 i = 0; i < count; i++) {
            (address holder,, uint128 maxPayout,,,) = hook.noteOf(i);
            if (holder != address(0)) assertLe(hook.payoutIfSettledNow(i), maxPayout, "payout above its lock");
        }
        assertFalse(handler.ghostPayoutAboveMax(), "a settlement paid above its lock");
    }

    /// @dev Shares are only ever held by depositors and the burned minimum.
    function invariant_sharesAddUp() public view {
        uint256 sum = hook.balanceOf(address(hook));
        for (uint256 i = 0; i < handler.actorCount(); i++) {
            sum += hook.balanceOf(handler.actorAt(i));
        }
        assertEq(sum, hook.totalSupply(), "shares outside the known holders");
    }

    /// @dev Guards against a handler that silently stops exercising the vault: every run must write and settle notes.
    function afterInvariant() public view {
        assertGt(handler.opened(), 0, "no note was ever opened");
        assertGt(handler.settled(), 0, "no note was ever settled");
    }

    /// @dev Realised variance is a running sum of squares and can never decrease.
    function invariant_varianceNeverDecreases() public view {
        assertFalse(handler.ghostVarianceWentBackwards(), "cumulative variance decreased");
        assertGe(hook.cumulativeVariance(), handler.ghostLastCumulative(), "below the last observation");
    }
}
