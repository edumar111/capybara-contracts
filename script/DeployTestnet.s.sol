// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IVRFSubscriptionV2Plus} from "@chainlink/contracts/src/v0.8/vrf/dev/interfaces/IVRFSubscriptionV2Plus.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {console2} from "forge-std/console2.sol";
import {DeployBase} from "./base/DeployBase.s.sol";

/// @title DeployTestnet
/// @notice Deploys the game on Arbitrum Sepolia (chain id 421614) with the real Chainlink VRF v2.5 coordinator,
///         and writes contracts/deployments/421614.json. Then run MintGenesis with the genesis minter's key.
///
///   # dry run (simulation only):
///   forge script script/DeployTestnet.s.sol --rpc-url $ARBITRUM_SEPOLIA_RPC_URL --sender $DEPLOYER_ADDRESS
///   # real deployment (key via --account / --private-key / --ledger):
///   forge script script/DeployTestnet.s.sol --rpc-url $ARBITRUM_SEPOLIA_RPC_URL --account deployer --broadcast
///
/// Chainlink VRF v2.5 on Arbitrum Sepolia, checked 2026-12-09 against docs.chain.link/vrf/v2-5/supported-networks
/// and on chain (only one key hash / gas lane; confirmations 1..200; callbackGasLimit <= 2,500,000):
///   coordinator      0x5CE8D5A2BC84beb22a398CCA51996F7930313D61
///   keyHash (50 gwei) 0x1770bdc7eec7771f7ba4ffd640f34260d7f095b79c92d34a5b2551d6f6cfd2be
///   LINK token       0xb1D4538B4571d411F07960EF2838Ce337FE1E80E
/// Testnet LINK/ETH: faucets.chain.link/arbitrum-sepolia. EntryPoint v0.7: the canonical one (see DeployBase).
/// The subscription is created and funded beforehand at vrf.chain.link.
///
/// Env, required (no defaults):
///   DEPLOYER_ADDRESS, GENESIS_MINTER_ADDRESS, GENESIS_VAULT_ADDRESS, ANCHOR_ADDRESS, ATTESTER_ADDRESS,
///   PAYMASTER_SIGNER_ADDRESS, METADATA_BASE_URI, VRF_COORDINATOR, VRF_KEY_HASH, VRF_SUBSCRIPTION_ID
/// Env, optional:
///   VRF_REQUEST_CONFIRMATIONS (3), VRF_NATIVE_PAYMENT (false),
///   VRF_ADD_CONSUMER (true: the deployer must own the subscription; otherwise add Breeding at vrf.chain.link),
///   PAYMASTER_DEPOSIT_WEI (0.05 ether), PAYMASTER_STAKE_WEI (0.01 ether), PAYMASTER_UNSTAKE_DELAY_SEC (86400),
///   PAYMASTER_MAX_COST_WEI (0.001 ether: most the paymaster pays for one operation),
///   ALLOW_ANY_CHAIN (false: set to true to dry-run against another chain, e.g. a local Anvil),
///   DEPLOYMENTS_FILE (deployments/<chainId>.json)
contract DeployTestnet is DeployBase {
    uint256 internal constant ARBITRUM_SEPOLIA_CHAIN_ID = 421614;

    function run() external returns (Deployment memory d) {
        require(
            block.chainid == ARBITRUM_SEPOLIA_CHAIN_ID || vm.envOr("ALLOW_ANY_CHAIN", false),
            "DeployTestnet targets Arbitrum Sepolia (421614); set ALLOW_ANY_CHAIN=true to dry-run elsewhere"
        );
        requireEntryPoint();

        d.chainId = block.chainid;
        // On Arbitrum, block.number is the L1 (Ethereum) block number; the indexer needs the chain's own block number,
        // which is what the RPC's eth_blockNumber returns (on any chain).
        d.deployedAt = rpcBlockNumber();
        d.roles = Roles({
            deployer: vm.envAddress("DEPLOYER_ADDRESS"),
            genesisMinter: vm.envAddress("GENESIS_MINTER_ADDRESS"),
            genesisVault: vm.envAddress("GENESIS_VAULT_ADDRESS"),
            anchor: vm.envAddress("ANCHOR_ADDRESS"),
            attester: vm.envAddress("ATTESTER_ADDRESS"),
            paymasterSigner: vm.envAddress("PAYMASTER_SIGNER_ADDRESS")
        });
        d.vrf = Vrf({
            coordinator: vm.envAddress("VRF_COORDINATOR"),
            subscriptionId: vm.envUint("VRF_SUBSCRIPTION_ID"),
            keyHash: vm.envBytes32("VRF_KEY_HASH"),
            requestConfirmations: uint16(vm.envOr("VRF_REQUEST_CONFIRMATIONS", uint256(3))),
            nativePayment: vm.envOr("VRF_NATIVE_PAYMENT", false),
            mock: false
        });
        require(d.vrf.coordinator.code.length > 0, "VRF_COORDINATOR has no code on this chain");
        string memory baseURI = vm.envString("METADATA_BASE_URI");
        Paymaster memory pm = Paymaster({
            deposit: vm.envOr("PAYMASTER_DEPOSIT_WEI", uint256(0.05 ether)),
            stake: vm.envOr("PAYMASTER_STAKE_WEI", uint256(0.01 ether)),
            unstakeDelaySec: uint32(vm.envOr("PAYMASTER_UNSTAKE_DELAY_SEC", uint256(1 days))),
            maxCostPerOp: vm.envOr("PAYMASTER_MAX_COST_WEI", uint256(0.001 ether))
        });

        vm.startBroadcast(d.roles.deployer);
        deployGame(d, baseURI, pm);
        if (vm.envOr("VRF_ADD_CONSUMER", true)) {
            IVRFSubscriptionV2Plus(d.vrf.coordinator).addConsumer(d.vrf.subscriptionId, d.breeding);
        }
        vm.stopBroadcast();

        // Only a real broadcast writes the record; a dry run must not overwrite deployments/<chainId>.json.
        if (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) || vm.envExists("DEPLOYMENTS_FILE")) {
            writeDeployment(d, deploymentsPath());
        } else {
            console2.log("Dry run: deployment record not written. CreatureNFT would be at", d.creatureNFT);
        }
    }

    /// The node's own block number (eth_blockNumber): on Arbitrum it differs from `block.number` (L1).
    function rpcBlockNumber() internal returns (uint256 n) {
        bytes memory raw = vm.rpc("eth_blockNumber", "[]");
        for (uint256 i = 0; i < raw.length; i++) {
            n = (n << 8) | uint8(raw[i]);
        }
    }
}
