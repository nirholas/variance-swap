// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {HookMiner} from "@uniswap/v4-periphery/test/shared/HookMiner.sol";

import {Chains} from "src/libraries/Chains.sol";
import {IHookMetadata} from "src/interfaces/IHookMetadata.sol";
import {VarianceSwapHook} from "src/hooks/VarianceSwapHook.sol";

/**
 * @title DeployVarianceSwap
 * @notice Deploys VarianceSwap deterministically to any chain with a Uniswap v4 `PoolManager`.
 *
 * @dev A v4 hook only works at an address whose low fourteen bits spell out the callbacks it implements, so the
 * deployment starts by mining a CREATE2 salt. Mining against `Chains.CREATE2_DEPLOYER` makes the result
 * reproducible: anyone can re-run this script and derive the same address without trusting a published one.
 *
 * The address is not the same on every chain, because the hook takes its `PoolManager` as a constructor argument
 * and that changes the init code. What is guaranteed is that the address is a pure function of (source, compiler
 * settings, chain).
 *
 * Usage:
 *
 *   forge script script/Deploy.s.sol --rpc-url $RPC_URL                       # dry run, sends nothing
 *   forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --verify  # for real
 *
 * Salt mining is a view loop that never reaches the chain, but it does consume script gas; some chains need
 * `--gas-limit 30000000000` or it fails with `EvmError: OutOfGas` inside the miner.
 *
 * Requires `PRIVATE_KEY` in the environment (or `--account` / `--ledger`), plus the six terms the hook is built
 * with. They are constructor arguments, they are part of the mined address, and nothing can change them afterwards:
 *
 *   STRIKE_PER_SECOND   variance strike, in squared ticks per second. Must be above zero and below the cap.
 *   CAP_PER_SECOND      variance at which a note pays its full notional, in squared ticks per second.
 *   MIN_TERM            shortest note the vault writes, in seconds. Must be above zero.
 *   MAX_TERM            longest note the vault writes, in seconds. Must be at least MIN_TERM.
 *   SHARE_NAME          name of the vault's ERC-20 share token.
 *   SHARE_SYMBOL        symbol of the vault's ERC-20 share token.
 *
 * Re-running is safe: a hook already deployed at its mined address is reported and skipped rather than redeployed.
 * The hook binds to the first pool initialized with it, whoever initializes it, so initialize the intended pool in
 * the same transaction batch as the deployment.
 */
contract DeployVarianceSwap is Script {
    uint160 internal constant FLAGS = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG);

    /// @notice Reads the hook's six immutable terms from the environment.
    /// @dev Reverts if a variable is missing or a term does not fit the constructor's type. The constructor itself
    /// rejects a zero strike, a strike at or above the cap, a zero minimum term and a maximum below the minimum.
    function termsFromEnv()
        public
        view
        returns (
            uint256 strikePerSecond,
            uint256 capPerSecond,
            uint64 minTerm,
            uint64 maxTerm,
            string memory shareName,
            string memory shareSymbol
        )
    {
        strikePerSecond = vm.envUint("STRIKE_PER_SECOND");
        capPerSecond = vm.envUint("CAP_PER_SECOND");

        uint256 rawMinTerm = vm.envUint("MIN_TERM");
        require(rawMinTerm <= type(uint64).max, "MIN_TERM does not fit in 64 bits");
        minTerm = uint64(rawMinTerm);

        uint256 rawMaxTerm = vm.envUint("MAX_TERM");
        require(rawMaxTerm <= type(uint64).max, "MAX_TERM does not fit in 64 bits");
        maxTerm = uint64(rawMaxTerm);

        shareName = vm.envString("SHARE_NAME");
        shareSymbol = vm.envString("SHARE_SYMBOL");
    }

    function run() external {
        IPoolManager manager = Chains.poolManager(block.chainid);
        require(address(manager) != address(0), "no Uniswap v4 PoolManager known for this chain");

        (
            uint256 strikePerSecond,
            uint256 capPerSecond,
            uint64 minTerm,
            uint64 maxTerm,
            string memory shareName,
            string memory shareSymbol
        ) = termsFromEnv();

        bytes memory creationCode = type(VarianceSwapHook).creationCode;
        bytes memory constructorArgs =
            abi.encode(manager, strikePerSecond, capPerSecond, minTerm, maxTerm, shareName, shareSymbol);

        (address predicted, bytes32 salt) =
            HookMiner.find(Chains.CREATE2_DEPLOYER, FLAGS, creationCode, constructorArgs);

        console2.log("chain          ", block.chainid);
        console2.log("PoolManager    ", address(manager));
        console2.log("VarianceSwap   ", predicted);

        if (predicted.code.length > 0) {
            console2.log("already deployed; nothing to do");
            return;
        }

        vm.startBroadcast();
        VarianceSwapHook hook = new VarianceSwapHook{salt: salt}(
            manager, strikePerSecond, capPerSecond, minTerm, maxTerm, shareName, shareSymbol
        );
        vm.stopBroadcast();

        require(address(hook) == predicted, "mined address did not match the deployment");
        // A hook that cannot say what it is defeats the point of the catalogue, so prove it answers before finishing.
        require(
            keccak256(bytes(IHookMetadata(address(hook)).hookName())) == keccak256(bytes("VarianceSwap")),
            "deployed hook does not identify itself"
        );

        console2.log("deployed and verified self-description");
    }
}
