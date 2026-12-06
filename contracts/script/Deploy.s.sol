// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";
import "../src/WillPayPolicy.sol";
import "../src/SponsoringPaymaster.sol";
import "../src/GaslessExecutor.sol";
import "../src/GaslessBoard.sol";

/// @title Deploy
/// @notice Deploys the full gasless stack and wires the policy.
/// @dev Usage (local anvil — free, no keys, no spending):
///   anvil &
///   forge script contracts/script/Deploy.s.sol --rpc-url http://127.0.0.1:8545 --broadcast
/// Usage (Pharos Atlantic Testnet — needs a FUNDED deployer key + testnet PHRS):
///   forge script contracts/script/Deploy.s.sol --rpc-url atlantic --broadcast --verify --verifier blockscout \
///     --verifier-url https://api.socialscan.io/pharos-atlantic-testnet/v1/explorer/command_api/contract
/// Env:
///   SPONSOR   — the sponsor/owner address (default: the deployer).
///               The challenge registration uses 0xcb945e00765f79ef2cfcbce2728d3133002a7d0b.
///   USER_CAP / GLOBAL_CAP — quota caps in wei (defaults below).
contract Deploy is Script {
    // Canonical ERC-4337 EntryPoint v0.7 on Pharos Atlantic Testnet (docs).
    address constant ATLANTIC_ENTRYPOINT = 0x0000000071727De22E5E9d8BAf0edAc6f37da032;

    function run() external {
        address sponsor = vm.envOr("SPONSOR", msg.sender);
        uint256 userCap = vm.envOr("USER_CAP", uint256(0.05 ether));
        uint256 globalCap = vm.envOr("GLOBAL_CAP", uint256(1 ether));

        vm.startBroadcast();

        WillPayPolicy policy = new WillPayPolicy(
            1 days, // periodLength
            userCap,
            globalCap,
            100 gwei, // maxGasPrice
            500_000 // maxGasPerCall
        );
        SponsoringPaymaster paymaster = new SponsoringPaymaster(ATLANTIC_ENTRYPOINT, address(policy));
        GaslessExecutor executor = new GaslessExecutor(address(policy));
        GaslessBoard board = new GaslessBoard(address(executor));

        // Wire the policy: what may be sponsored, and who may book quota.
        policy.setTarget(address(board), true);
        policy.setSelector(GaslessBoard.post.selector, true);
        policy.setSelector(GaslessBoard.increment.selector, true);
        policy.setPayer(address(paymaster), true);
        policy.setPayer(address(executor), true);

        // Hand ownership to the sponsor (deployer keeps it on local runs
        // when SPONSOR is unset).
        if (sponsor != msg.sender) {
            policy.transferOwnership(sponsor);
        }

        vm.stopBroadcast();

        // Persist addresses for the guard CLI and the demo app.
        // Each vm.serialize* call returns the accumulated JSON; the last
        // call's return value is the complete document.
        string memory obj = "deployments";
        vm.serializeAddress(obj, "policy", address(policy));
        vm.serializeAddress(obj, "paymaster", address(paymaster));
        vm.serializeAddress(obj, "executor", address(executor));
        vm.serializeAddress(obj, "board", address(board));
        vm.serializeUint(obj, "chainId", block.chainid);
        string memory json = vm.serializeAddress(obj, "entryPoint", ATLANTIC_ENTRYPOINT);
        vm.writeJson(json, "./deployments.json");

        console.log("WillPayPolicy:        ", address(policy));
        console.log("SponsoringPaymaster: ", address(paymaster));
        console.log("GaslessExecutor:     ", address(executor));
        console.log("GaslessBoard:        ", address(board));
        console.log("Policy owner:        ", policy.owner());
        console.log("EntryPoint (v0.7):   ", ATLANTIC_ENTRYPOINT);
    }
}
