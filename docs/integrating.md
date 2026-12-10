# Integrating VarianceSwap

One deployment of the hook serves one pool and is also the vault. Everything below is a call on the hook's own address.

## Binding the pool

```solidity
import {VarianceSwapHook} from "variance-swap/src/hooks/VarianceSwapHook.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";

PoolKey memory key = PoolKey({
    currency0: currencyA,          // must sort below currency1
    currency1: currencyB,          // becomes the vault's collateral
    fee: 3000,                     // a static fee; the hook never sets one
    tickSpacing: 60,
    hooks: IHooks(address(hook))
});

poolManager.initialize(key, startingSqrtPriceX96);
```

The first pool initialized with the hook is the only one it will ever serve. A second `initialize` reverts with `AlreadyBound`.

## Selling variance: the vault

```solidity
IERC20 collateral = IERC20(Currency.unwrap(hook.collateral()));

collateral.approve(address(hook), amount);
uint256 shares = hook.deposit(amount);      // mints ERC-20 shares of the vault

uint256 free = hook.freeCollateral();       // what is not locked against live notes
uint256 returned = hook.withdraw(shares);   // reverts with CollateralLocked if it exceeds `free`
```

Shares are an ordinary ERC-20 on the hook's address. The first deposit must exceed 1,000 units, which stay locked in the contract.

## Buying variance: notes

```solidity
(uint256 premium, uint256 maxPayout) = hook.quote(notional);   // premium = notional * strike / cap

collateral.approve(address(hook), premium);
uint256 note = hook.open(notional, 7 days);                    // term within [minTerm, maxTerm]

uint256 soFar = hook.payoutIfSettledNow(note);                 // what it would pay at this moment

// Once block.timestamp >= expiresAt, anyone may call this. The payout goes to the holder.
hook.settle(note);
```

`noteOf(note)` returns `(holder, notional, maxPayout, cumulativeAtOpen, openedAt, expiresAt)`. Notes are not transferable.

## Reading it from the command line

```bash
cast call $HOOK "strikePerSecond()(uint256)"
cast call $HOOK "capPerSecond()(uint256)"
cast call $HOOK "cumulativeVariance()(uint256)"      # squared ticks since the pool was bound
cast call $HOOK "totalCollateral()(uint256)"
cast call $HOOK "totalLocked()(uint256)"
cast call $HOOK "quote(uint256)(uint256,uint256)" 1000000000000000000000
```

## Events

| Event | When |
| --- | --- |
| `Deposited(address indexed who, uint256 amount, uint256 shares)` | Collateral enters the vault |
| `Withdrawn(address indexed who, uint256 amount, uint256 shares)` | Collateral leaves the vault |
| `Opened(uint256 indexed note, address indexed holder, uint256 notional, uint256 premium, uint256 maxPayout)` | A note is written |
| `Settled(uint256 indexed note, address indexed holder, uint256 realised, uint256 payout)` | A note is paid, with the squared ticks it was judged on |

## Identifying the hook from an address

Any caller holding only a hook address can find out what it is, without a registry:

```solidity
IHookMetadata(hookAddress).hookName();   // "VarianceSwap"
IHookMetadata(hookAddress).hookTags();   // derivatives, volatility, variance-swap, oracle-free, no-admin
```

The permission bits are in the address itself: the low fourteen bits of every deployment are `0x1080`.

## Things that will bite you

- **Bind the pool yourself.** Whoever initializes a pool with the hook first chooses the pool and the collateral, permanently.
- **Settle on time.** A note keeps accruing variance after expiry until somebody calls `settle`. If you are a depositor, settle expired notes promptly.
- **The latest swap is not in the total yet.** Variance is sampled before each swap, so the most recent move is counted on the next one.
- **Leaving early shifts the loss.** A depositor who withdraws before a note settles leaves its payout to the depositors who remain.
- **Plain ERC-20 collateral only.** The vault credits the amount requested, so fee-on-transfer and rebasing tokens break its accounting.
- **Nothing is deployed.** `hook.json` lists no deployments. An address computed before a deploy has no code at it.

More at https://variance-swap.pages.dev.
