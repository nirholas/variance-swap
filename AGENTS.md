# AGENTS.md

Operating notes for AI coding agents working in this repository. Everything here is taken from the files in the tree. Update it when the facts change.

## What this repository is

VarianceSwap is a Uniswap v4 hook with a built-in collateral vault. It measures a pool's realised variance from its own ticks (the sum of squared tick moves between swaps) and settles fully collateralised variance notes on it, with no oracle. Depositors sell variance and collect premiums. Note buyers pay a premium and are paid if the pool moves more than the strike priced in. It is unaudited and nothing is deployed.

- Source: https://github.com/nirholas/variance-swap
- Site: https://variance-swap.pages.dev (built from `web/`, deployed by hand to Cloudflare Pages)
- Language: Solidity 0.8.26, built with Foundry, EVM version `cancun`
- License: Apache-2.0

## Layout

| Path | What is there |
| --- | --- |
| `src/hooks/VarianceSwapHook.sol` | The hook and the vault. The only contract that matters |
| `src/base/ForgeHook.sol`, `src/base/ForgeMetadata.sol` | Shared base: OpenZeppelin `BaseHook` plus the `IHookMetadata` self-description |
| `src/interfaces/IHookMetadata.sol` | `hookName`, `hookVersion`, `specURI`, `hookTags` |
| `src/libraries/Chains.sol` | Uniswap v4 `PoolManager` address for 18 chains, keyed by chain id |
| `src/demo/` | `DemoToken` and `DemoRouter`, used only by the local demo |
| `script/Deploy.s.sol` | Mines a CREATE2 salt and deploys. Reads the six terms from the environment through `termsFromEnv()` |
| `script/DeployLocal.s.sol` | Brings the whole demo up on Anvil and writes `web/local.json` |
| `test/VarianceSwapHook.t.sol` | Unit and fuzz tests against a real `PoolManager` |
| `test/DeployScript.t.sol` | Proves the deploy script reads its terms and that the hook accepts them |
| `test/utils/ForgeTest.sol` | Test base: deploys the `PoolManager`, tokens, router and the hook at a flagged address |
| `hook.json` | Machine-readable manifest: summary, permissions, errors, ABI |
| `web/build.mjs`, `web/src/` | Static site. The build has no dependencies and writes `web/dist` |
| `docs/` | `deploying.md` and `integrating.md` |
| `lib/` | Git submodules: forge-std, Uniswap v4 core and periphery, OpenZeppelin |

## Setup

```bash
git clone --recurse-submodules https://github.com/nirholas/variance-swap
cd variance-swap
forge build
```

If the clone was made without submodules, run `git submodule update --init --recursive`. There is no `npm install` step: `package.json` has no dependencies.

## Commands

| Task | Command |
| --- | --- |
| Build the contracts | `forge build` |
| Run the tests | `forge test` |
| Run one test | `forge test --match-test test_aWildPoolPaysTheLongSide -vvv` |
| Build the site into `web/dist` | `node web/build.mjs` |
| Local demo | `anvil`, then `forge script script/DeployLocal.s.sol --rpc-url http://127.0.0.1:8545 --broadcast --private-key <anvil key>` |
| Deploy dry run | `forge script script/Deploy.s.sol --rpc-url $RPC_URL` with the six terms exported |

Run `forge test` before calling a contract change finished.

## Facts that are easy to get wrong

- The hook holds funds. It is a vault: depositors' collateral and note premiums sit in the hook contract. It takes no fee for itself and has no owner.
- Every parameter is a constructor argument: `strikePerSecond`, `capPerSecond`, `minTerm`, `maxTerm`, `shareName`, `shareSymbol`. There is no `configure` function and nothing can be changed after deployment.
- One deployment serves one pool. `afterInitialize` binds to the first pool and reverts with `AlreadyBound` for any other. The collateral is that pool's `currency1`.
- Variance is sampled in `beforeSwap`, so the latest swap's move is counted on the next swap.
- Rates are in squared ticks per second. Annualised volatility is about `0.56 * sqrt(rate)`.
- The hook's address must end in the bits `0x1080` (`afterInitialize` and `beforeSwap`). Tests deploy it with `deployHookTo` or `deployHookToNamespace` from `ForgeTest`; the deploy script mines a salt with `HookMiner`.
- `vm.setEnv` is shared by every test Foundry runs in parallel. `test/DeployScript.t.sol` keeps all environment access in one test for that reason. Do not add a second.
- Tests named in the README section "Behaviour to know before funding it" pin current behaviour, including behaviour that is a weakness. If you change the contract so one of them fails, update the README in the same commit.

## Conventions

- Never commit `.env`, a private key or an RPC URL with a token in it. `.env.example` lists every variable.
- Keep `README.md`, `llms.txt`, `llms-full.txt` and `hook.json` in step with the contract. `llms-full.txt` is the README with a short header.
- The `SECURITY.md` section between the `pq-crypto` markers is maintained elsewhere. Leave it as it is.
- Do not describe the hook as audited, production-ready or deployed.
- No TODO comments, stubs or commented-out code. Small commits whose subject describes the change.

## Where to raise things

- Bugs and feature requests: https://github.com/nirholas/variance-swap/issues
- Questions and ideas: https://github.com/nirholas/variance-swap/discussions
- Security issues: report privately at https://github.com/nirholas/variance-swap/security/advisories/new, never in a public issue.
