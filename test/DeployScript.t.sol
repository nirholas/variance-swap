// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

import {VarianceSwapHook} from "src/hooks/VarianceSwapHook.sol";
import {DeployVarianceSwap} from "script/Deploy.s.sol";
import {ForgeTest} from "./utils/ForgeTest.sol";

/// @notice The deploy script must hand the hook constructor the terms it was asked for. The strike, the cap, the term
/// bounds and the share token's name cannot change after deployment, and a script that deployed with zeros reverted
/// with `InvalidStrike` before it could deploy anything.
contract DeployScriptTest is ForgeTest {
    uint160 internal constant FLAGS = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG);

    DeployVarianceSwap internal script;

    function setUp() public {
        setUpForge();
        script = new DeployVarianceSwap();
    }

    /// @dev Process environment variables are shared by every test Foundry runs in parallel, so exactly one test
    /// touches the environment.
    function test_readsTheTermsFromTheEnvironmentAndTheHookAcceptsThem() public {
        vm.setEnv("STRIKE_PER_SECOND", "2");
        vm.setEnv("CAP_PER_SECOND", "8");
        vm.setEnv("MIN_TERM", "86400");
        vm.setEnv("MAX_TERM", "2592000");
        vm.setEnv("SHARE_NAME", "Variance Vault");
        vm.setEnv("SHARE_SYMBOL", "VVAULT");

        (uint256 strike, uint256 cap, uint64 minTerm, uint64 maxTerm, string memory name, string memory symbol) =
            script.termsFromEnv();
        assertEq(strike, 2);
        assertEq(cap, 8);
        assertEq(minTerm, 1 days);
        assertEq(maxTerm, 30 days);
        assertEq(name, "Variance Vault");
        assertEq(symbol, "VVAULT");

        VarianceSwapHook hook = VarianceSwapHook(
            deployHookTo(
                "src/hooks/VarianceSwapHook.sol:VarianceSwapHook",
                FLAGS,
                abi.encode(address(manager), strike, cap, minTerm, maxTerm, name, symbol)
            )
        );
        assertEq(hook.strikePerSecond(), 2);
        assertEq(hook.capPerSecond(), 8);
        assertEq(hook.minTerm(), 1 days);
        assertEq(hook.maxTerm(), 30 days);
        assertEq(hook.name(), "Variance Vault");
        assertEq(hook.symbol(), "VVAULT");

        // A value that does not fit the constructor's type is refused, not silently truncated.
        vm.setEnv("MAX_TERM", "18446744073709551616");
        vm.expectRevert(bytes("MAX_TERM does not fit in 64 bits"));
        script.termsFromEnv();
    }
}
