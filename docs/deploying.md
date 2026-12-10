# Deploying VarianceSwap

## Why it is not an ordinary deploy

Uniswap v4 reads a hook's permissions from the low fourteen bits of its address, and the `PoolManager` rejects a pool whose hook address does not match the permissions the hook declares. You cannot deploy a hook to whatever address you happen to get: you mine a CREATE2 salt until the address has the right bits, then deploy with that salt through a deterministic factory.

This hook needs `0x1080` in those bits, from claiming:

- `afterInitialize`
- `beforeSwap`

## The terms are part of the deployment

The hook takes six constructor arguments besides the `PoolManager`, and none of them can change afterwards. The deploy script reads them from the environment and stops if one is missing.

| Variable | Meaning |
| --- | --- |
| `STRIKE_PER_SECOND` | Variance strike, in squared ticks per second. Above zero and below the cap |
| `CAP_PER_SECOND` | Variance rate at which a note pays its whole notional |
| `MIN_TERM` | Shortest note the vault writes, in seconds. Above zero |
| `MAX_TERM` | Longest note the vault writes, in seconds. At least `MIN_TERM` |
| `SHARE_NAME` | Name of the vault's ERC-20 share token |
| `SHARE_SYMBOL` | Symbol of the vault's ERC-20 share token |

A rate in squared ticks per second reads as annualised volatility of about `0.56 * sqrt(rate)`: 1 is about 56%, 2 about 79%, 4 about 112%, 8 about 159%. A note costs `notional * strike / cap`, so the ratio of the two is the premium.

The constructor reverts with `InvalidStrike` if the strike is zero or not below the cap, and with `InvalidTerm` if the minimum term is zero or the maximum is below the minimum. Because the terms are constructor arguments they are also part of the mined address: different terms give a different address.

## Running it

```bash
export PRIVATE_KEY=0x...
export RPC_URL=https://mainnet.base.org

export STRIKE_PER_SECOND=2
export CAP_PER_SECOND=8
export MIN_TERM=3600
export MAX_TERM=2592000
export SHARE_NAME="Variance Vault"
export SHARE_SYMBOL=VVAULT

# Dry run. Mines the salt, prints the address, sends nothing.
forge script script/Deploy.s.sol --rpc-url $RPC_URL

# For real.
forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --verify
```

Foundry also reads a `.env` file in the repository root, so copying `.env.example` to `.env` and filling it in works too.

Mining is a view loop that never reaches the chain, but it does consume script gas. On some chains it exhausts the default limit and fails with `EvmError: OutOfGas` inside the miner rather than anywhere informative. `--gas-limit 30000000000` fixes it and costs nothing.

## The address differs per chain, on purpose

The hook takes its `PoolManager` as a constructor argument, so the init code differs per chain and so does the CREATE2 result. What is guaranteed is that the address is a pure function of (source, compiler settings, chain, terms), which is the property that matters: anyone can re-run this script and derive the same address without trusting a published one.

## After deploying

1. Initialize the pool straight away. The hook binds to the first pool initialized with it, whoever sends that transaction, and the binding is permanent. That pool's `currency1` becomes the collateral, so pick a pair whose second token is the one you want the vault to hold, and use a static fee.
2. Verify the source on the chain's explorer. `--verify` above does it if `ETHERSCAN_API_KEY` is set.
3. Submit the hook to [Uniswap's hooklist](https://github.com/Uniswap/hooklist), which takes a chain and an address and derives the rest from verified source. Being listed is not an endorsement and does not make a hook allowlisted for routing; the registry says so itself.
4. `specURI()` returns `https://hookforge.pages.dev/schema/hooks/variance-swap.json` and that string is immutable. The same manifest is `hook.json` in this repository and at https://variance-swap.pages.dev/hook.json.

## Supported chains

Every chain with a Uniswap v4 `PoolManager`. The address book in [`src/libraries/Chains.sol`](../src/libraries/Chains.sol) carries the `PoolManager` for 18 chains, including Ethereum, Base, Arbitrum One, Unichain, Optimism and Robinhood Chain. On any other chain the script stops and says it knows no `PoolManager` there.
