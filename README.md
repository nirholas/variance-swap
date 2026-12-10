# VarianceSwap

VarianceSwap is a Uniswap v4 hook with a built-in collateral vault that measures a pool's realised variance from its own ticks and settles fully collateralised variance notes on it, with no oracle. It is unaudited.

- **Site:** https://variance-swap.pages.dev
- **Catalogue:** https://hookforge.pages.dev
- **Contract:** [`src/hooks/VarianceSwapHook.sol`](src/hooks/VarianceSwapHook.sol)
- **Licence:** Apache-2.0

## What it does

| | |
| --- | --- |
| Callbacks | `afterInitialize`, `beforeSwap` (2 of 14, address mask `0x1080`) |
| Fee | Untouched. The hook returns no fee override and no balance delta, so swaps cost what the pool's own fee says. Use a static-fee pool |
| Variance measure | `cumulativeVariance` is the running sum of squared tick moves between consecutive swaps. One tick is one basis point of log price, so a squared tick is a squared log return |
| Premium | `notional * strikePerSecond / capPerSecond`, paid by the note buyer in the collateral token when the note is opened |
| Payout | `notional * min(realised, capPerSecond * term) / (capPerSecond * term)`, where `realised` is the squared ticks accumulated since the note was opened. Never more than the notional |
| Collateral | The pool's `currency1`, always an ERC-20. The full notional of every note is locked in the vault from open to settlement |
| Where value goes | Premiums go into the vault and belong to its depositors. Payouts leave the vault to note holders. The hook contract holds the vault's collateral; it takes no fee for itself and nobody can sweep it |
| Vault shares | An ERC-20 minted by the hook itself. The first deposit locks 1,000 share units in the contract for good |
| Pools served | One. The hook binds to the first pool initialized with it and rejects every other |
| Admin | None. No owner, no pause, no upgrade path. Strike, cap and term bounds are immutable |
| Constructor | `VarianceSwapHook(IPoolManager poolManager, uint256 strikePerSecond, uint256 capPerSecond, uint64 minTerm, uint64 maxTerm, string shareName, string shareSymbol)` |

## How it works

Everybody who has provided liquidity to an automated market maker is short volatility. The position loses to whoever rebalances against it, in proportion to how much the price moves, which is the payoff of a short variance position. The literature calls it loss-versus-rebalancing, and the practical consequence is that a provider's real risk has no name in the interface and no way to hedge.

This hook measures the pool's realised variance from its own ticks and lets anybody take either side of it:

- **Short variance.** `deposit(amount)` puts collateral in the vault and mints shares. Depositors collect the premiums and pay the payouts.
- **Long variance.** `open(notional, term)` pays a premium and writes a note. If the pool moves more than the strike priced in, the note pays more than it cost, up to its notional.

A liquidity provider who wants to stop being short volatility can buy the long side against the same pool, in the same contract, in the pool's own units.

The measurement is the pool's own. Before every swap the hook reads the pool's current tick, squares the distance from the tick it saw last time, and adds it to `cumulativeVariance`. Ticks are log prices, so this is a sum of squared log returns sampled at swap frequency. Nobody quotes it or signs it.

A note is priced against two immutable rates, both in squared ticks per second:

```
premium = notional * strikePerSecond / capPerSecond
payout  = notional * min(realised, capPerSecond * term) / (capPerSecond * term)
```

A note breaks even when the pool's average variance rate over the term equals the strike, and pays its whole notional when the rate reaches the cap. With a strike of 20 and a cap of 200, a note of 1,000 costs 100. If the pool averages 50 squared ticks per second over the term, it pays 250.

To read the rates as annualised volatility: `volatility ≈ 0.56 * sqrt(rate)`. A rate of 1 is about 56% a year, 2 is about 79%, 4 is about 112%, 8 is about 159%.

Every note is fully collateralised when it is written. `open` reverts with `InsufficientCollateral` unless the vault's free collateral plus the incoming premium covers the notional, and that amount stays locked until `settle`. Depositors can only withdraw what is not locked. Settlement is permissionless: once a note has expired, anyone can call `settle(note)` and the payout goes to the holder.

`quote(notional)` returns the premium and the maximum payout, `payoutIfSettledNow(note)` returns what a live note would pay at this moment, `freeCollateral()` returns what can still back a new note or be withdrawn, and `noteOf(note)` returns a note's terms.

## Prior art

Variance swaps are standard over-the-counter equity derivatives. On-chain, Squeeth gives quadratic price exposure, and Opyn, Volmex and Panoptic build volatility products on option or index machinery, all needing an external mark. Loss-versus-rebalancing is well described in the literature and almost always left unhedged. Measuring realised variance from a pool's own ticks and settling fully collateralised notes on it in the same contract is the contribution here.

## Where it does not help

Realised variance is sampled per swap, so a pool that trades rarely reports a variance built from few observations, and a pool that is quiet between two distant prints understates the path between them. The measure cannot tell a real move from a manufactured one: on a shallow pool, buying a note and then pushing the price back and forth is a strategy, and the cap on the payout is the only thing bounding it. Notes are not transferable and pay nothing before expiry. The strike is fixed by whoever deploys the hook, not discovered by a market, so a badly struck deployment is a bad trade for one side for as long as it exists.

## Behaviour to know before funding it

Each of these is pinned by a test in [`test/VarianceSwapHook.t.sol`](test/VarianceSwapHook.t.sol), so it describes what the contract does, not what it was meant to do.

- **A depositor who leaves before a note settles leaves the payout to those who stay.** The share price counts premiums the moment they arrive and ignores what live notes are likely to pay. With two depositors of 1,000 each and a note of 500 that ends at the cap, the one who withdraws before settlement takes 1,025 and the one who stays is left with about 525. (`test_aDepositorWhoLeavesBeforeSettlementLeavesThePayoutToTheRest`)
- **A full payout can leave the vault unable to take deposits, permanently.** If notes consume every unit of collateral, `totalCollateral` reaches zero while shares still exist, and every later `deposit` reverts with a division by zero. Nothing resets it. (`test_aFullPayoutLeavesTheVaultUnableToTakeDeposits`)
- **A note keeps accruing until somebody settles it.** Moves after expiry count toward the payout until `settle` is called. Holders gain by waiting and depositors gain by settling on time. Anyone can settle. (`test_aNoteKeepsAccruingUntilSomebodySettlesIt`)
- **The most recent swap's move is not counted until the next swap.** The hook samples before each swap, so a note settled right after a large move does not see it. (`test_theLastSwapsMoveIsNotCountedUntilAnotherSwap`)
- **Whoever initializes a pool with the hook first chooses the pool and the collateral.** The binding is first come, first served, and it cannot be undone. Deploy the hook and initialize the intended pool in one transaction. (`test_whoeverInitializesFirstChoosesThePoolAndTheCollateral`)

Three more follow from the code and are not covered by a test:

- The vault credits the amount requested, not the amount received. A fee-on-transfer or rebasing token as `currency1` breaks its accounting.
- The collateral is whichever token sorts second in the pool key. You cannot choose it independently of the pair.
- The strike and the cap are whole numbers of squared ticks per second, so the lowest possible strike is about 56% annualised volatility. That is far above what a stable pair realises.

## Using it

Deploy the hook with its terms (see [Deploy](#deploy); the address needs the `0x1080` bits, so the deploy script mines a CREATE2 salt). Then initialize the one pool it will serve. There is no `configure` call: every parameter is a constructor argument.

```solidity
// 1. Bind the hook to its pool. currency1 becomes the collateral.
poolManager.initialize(key, startingSqrtPriceX96);

// 2. Short side: deposit collateral, receive vault shares.
IERC20 collateral = IERC20(Currency.unwrap(hook.collateral()));
collateral.approve(address(hook), 10_000e18);
uint256 shares = hook.deposit(10_000e18);

// 3. Long side: pay the premium, receive a note that runs for seven days.
(uint256 premium, uint256 maxPayout) = hook.quote(1_000e18);
collateral.approve(address(hook), premium);
uint256 note = hook.open(1_000e18, 7 days);

// 4. After expiry, anyone settles. The payout goes to the note's holder.
hook.settle(note);

// 5. Depositors leave with whatever is not locked against live notes.
hook.withdraw(shares);
```

The first deposit must be larger than 1,000 units of the collateral's smallest denomination, because that many share units are locked in the contract to keep the share price from being manipulated.

### Parameters

All six are constructor arguments and none can change after deployment.

| Parameter | Type | Units and rules |
| --- | --- | --- |
| `strikePerSecond` | `uint256` | Squared ticks per second. Above zero and below `capPerSecond` |
| `capPerSecond` | `uint256` | Squared ticks per second. The rate at which a note pays its whole notional |
| `minTerm` | `uint64` | Seconds. Above zero |
| `maxTerm` | `uint64` | Seconds. At least `minTerm` |
| `shareName` | `string` | Name of the vault's ERC-20 share token |
| `shareSymbol` | `string` | Symbol of the vault's ERC-20 share token |

## FAQ

### What is VarianceSwap?

A Uniswap v4 hook that turns a pool's own price path into a settlement index for variance notes. One side deposits collateral and sells variance, the other pays a premium and buys it, and the contract settles the difference from the squared tick moves the pool actually made.

### How is the variance measured?

In `beforeSwap`, the hook reads the pool's tick, squares the difference from the tick at the previous swap, and adds it to a running total. A note's realised variance is that total at settlement minus the total when the note was opened. There is no oracle, no time-weighted average and no off-chain input.

### What does a note cost and what can it pay?

It costs `notional * strike / cap` and can pay anywhere from zero to the notional. The term does not change the price: a longer note is judged against proportionally more total variance.

### Who is on the other side, and who receives the premium?

The vault's depositors. Premiums are added to the vault's collateral and raise the value of every share. Payouts are taken from it. The hook keeps nothing for itself and has no address that can collect a fee.

### Can the measurement be manipulated?

Yes, at a cost. Someone holding a note can trade the pool back and forth to add squared ticks, paying swap fees and price impact each time. The cap limits what that can earn to the note's notional. On a deep pool it is expensive, on a shallow one it may be profitable, so the depth of the pool is part of the risk a depositor takes.

### When can a depositor withdraw?

Whenever the amount is not locked. `withdraw` reverts with `CollateralLocked` if it would leave live notes without their full backing. Read [Behaviour to know before funding it](#behaviour-to-know-before-funding-it) first: withdrawing before a note settles moves its payout onto the depositors who remain.

### Can the terms be changed after deployment?

No. The strike, the cap and the term bounds are immutable, the pool binding is permanent, and the contract has no owner. A different strike means a different deployment at a different address.

### Which pools and tokens does it work with?

One pool per deployment, with any tick spacing and a static fee. The collateral is the pool's `currency1` and must be a plain ERC-20: no transfer fee and no rebasing.

### Which chains does it work on?

Any chain with a Uniswap v4 `PoolManager`. [`src/libraries/Chains.sol`](src/libraries/Chains.sol) lists the `PoolManager` for 18 chains, including Ethereum, Base, Arbitrum One, Unichain, Optimism and Robinhood Chain, and the deploy script picks it from `block.chainid`. Nothing here is deployed: [`hook.json`](hook.json) lists no deployments.

### Is it audited?

No third party has reviewed it. It is tested against a real `PoolManager` with unit and fuzz tests, which is not an audit, and the section above lists behaviour that a reviewer would raise.

## What it reverts with

| Error | Meaning |
| --- | --- |
| `AlreadyBound()` | This hook serves one pool, bound the first time one initializes with it. |
| `AmountTooSmall()` | The deposit, withdrawal or note was too small to move any shares or cost any premium. |
| `CollateralLocked(uint256)` | Withdrawing this much would leave live notes uncollateralised. The argument is what is free. |
| `InsufficientCollateral(uint256,uint256)` | The vault does not have enough free collateral to back this note. |
| `InsufficientInitialLiquidity()` | The first deposit must exceed the permanently locked minimum of 1,000 units. |
| `InvalidStrike()` | Constructor: the strike was zero, or at or above the cap. |
| `InvalidTerm()` | Constructor: the minimum term was zero, or the maximum was below the minimum. |
| `NoSuchNote()` | There is no note at that index, or it has already settled. |
| `NotExpired(uint64)` | The note has not reached its expiry. |
| `TermOutOfRange(uint64,uint64)` | The requested term is outside the bounds this deployment writes. |
| `SafeERC20FailedOperation(address)` | A collateral transfer failed. |
| `ERC20InsufficientBalance(address,uint256,uint256)` | A share transfer or withdrawal exceeded the sender's share balance. |
| `ERC20InsufficientAllowance(address,uint256,uint256)` | A share `transferFrom` exceeded the spender's allowance. |
| `SafeCastOverflowedUintDowncast(uint8,uint256)` | A notional did not fit in 128 bits. |

The share token also carries OpenZeppelin's other standard ERC-20 errors (`ERC20InvalidApprover`, `ERC20InvalidReceiver`, `ERC20InvalidSender`, `ERC20InvalidSpender`).

## The callbacks it claims

Uniswap v4 reads a hook's permissions from the low fourteen bits of its own address, which is why deploying one means mining a CREATE2 salt. This hook claims 2 of the fourteen:

- `afterInitialize`
- `beforeSwap`

Mask: `0x1080`, so every deployment of this hook has an address ending in those bits.

## It says what it is, on-chain

Every hook in this family implements `IHookMetadata`: four view functions that let an indexer, a wallet, a router or an agent identify a hook from its address alone, with no registry in the loop.

```bash
cast call $HOOK "hookName()(string)"    # VarianceSwap
cast call $HOOK "hookVersion()(string)" # 1.0.0
cast call $HOOK "specURI()(string)"     # https://hookforge.pages.dev/schema/hooks/variance-swap.json
cast call $HOOK "hookTags()(string[])"  # derivatives, volatility, variance-swap, oracle-free, no-admin
```

The manifest is [`hook.json`](hook.json) in this repository, also served at https://variance-swap.pages.dev/hook.json.

## Build and test

```bash
git clone --recurse-submodules https://github.com/nirholas/variance-swap
cd variance-swap
forge build
forge test
```

Foundry 1.7 or newer, Solidity 0.8.26, EVM version `cancun` (Uniswap v4 requires transient storage).

## Deploy

The six terms are read from the environment. Copy [`.env.example`](.env.example) to `.env` and fill them in, or export them:

```bash
export STRIKE_PER_SECOND=2      # about 79% annualised
export CAP_PER_SECOND=8         # about 159% annualised
export MIN_TERM=3600            # one hour
export MAX_TERM=2592000         # 30 days
export SHARE_NAME="Variance Vault"
export SHARE_SYMBOL=VVAULT

# Dry run: mines the salt and prints the address without sending anything.
forge script script/Deploy.s.sol --rpc-url $RPC_URL

# For real.
forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --verify
```

Needs a funded deployer on the target chain: `PRIVATE_KEY` in the environment, or `--account` / `--ledger`. The script deploys the hook and does not initialize a pool, so initialize the intended pool immediately afterwards. See [`docs/deploying.md`](docs/deploying.md).

To try it with no funds at all, [`script/DeployLocal.s.sol`](script/DeployLocal.s.sol) brings up a `PoolManager`, two demo tokens, the hook, a pool and a funded vault on a local Anvil chain.

## Status

**Unaudited.** Built on OpenZeppelin's hook bases and tested against a real `PoolManager`. No third party has reviewed this code. Read "Where it does not help" and "Behaviour to know before funding it" above before putting money behind it.

Not affiliated with Uniswap Labs.

<!-- three.ws:growth -->
## Built for AI agents too

Coding agents and LLM tooling can read this repo directly: [AGENTS.md](./AGENTS.md), [llms.txt](./llms.txt), [llms-full.txt](./llms-full.txt). Point an agent at `https://github.com/nirholas/variance-swap` and it has the context it needs.

## More from the same author

- [All repositories by nirholas](https://github.com/nirholas/nirholas#readme): the full catalog, grouped by topic
- [three.ws](https://three.ws): the platform for 3D AI agents with Solana wallets, a skill marketplace and x402 payments
- Questions or ideas: [open an issue](https://github.com/nirholas/variance-swap/issues) or [start a discussion](https://github.com/nirholas/variance-swap/discussions)

<!-- /three.ws:growth -->

<!-- nirholas:watermark -->

---

<p align="center">
  Built by <a href="https://github.com/nirholas"><b>nirholas</b></a> · <a href="https://x.com/nichxbt">@nichxbt</a> · <a href="https://github.com/nirholas">github.com/nirholas</a>
</p>

<!-- /nirholas:watermark -->
