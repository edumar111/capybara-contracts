// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {DeployBase} from "./base/DeployBase.s.sol";
import {LocalVRFCoordinator} from "./local/LocalVRFCoordinator.sol";

/// @title DeployLocal
/// @notice Deploys the whole game on a local Anvil (mock VRF) and writes contracts/deployments/<chainId>.json.
///         Genesis minting is a separate script (MintGenesis). Normally run through `pnpm chain:up`.
///
///   forge script script/DeployLocal.s.sol --rpc-url http://localhost:8545 --broadcast
///
/// Needs EntryPoint v0.7 at its canonical address (infra/anvil/deploy-entrypoint.sh).
/// Env (all optional; defaults are Anvil dev accounts, never #1/#2, which Alto uses):
///   DEPLOYER_PRIVATE_KEY        #0   deploys everything, admin/owner of every contract
///   GENESIS_MINTER_ADDRESS      #3   GENESIS_MINTER_ROLE on CreatureNFT
///   GENESIS_VAULT_ADDRESS       #3   receives the 50 genesis capybaras
///   ANCHOR_ADDRESS              #4   ANCHOR_ROLE on CreatureNFT
///   ATTESTER_ADDRESS            #5   ATTESTER_ROLE on Breeding (signs EIP-712 attestations)
///   PAYMASTER_SIGNER_ADDRESS    #6   GamePaymaster verifying signer
///   METADATA_BASE_URI           http://localhost:3000/metadata/
///   DEPLOYMENTS_FILE            deployments/<chainId>.json (relative to contracts/)
/// On a fresh Anvil every address is deterministic (it only depends on the deployer's nonce, which starts at 0).
contract DeployLocal is DeployBase {
    /// @notice Fixed mock subscription id (see LocalVRFCoordinator for why it is not random).
    uint256 public constant LOCAL_SUBSCRIPTION_ID = uint256(keccak256("capybara.local.vrf.subscription"));
    /// @notice Any value works with the mock; this is the Arbitrum Sepolia 50 gwei lane, for realism.
    bytes32 public constant LOCAL_KEY_HASH = 0x1770bdc7eec7771f7ba4ffd640f34260d7f095b79c92d34a5b2551d6f6cfd2be;
    /// @notice Mock subscription balance, in fake LINK juels (the mock has no token).
    uint256 public constant LOCAL_SUBSCRIPTION_FUNDING = 1_000_000 ether;

    function run() external returns (Deployment memory d) {
        requireEntryPoint();

        uint256 deployerKey = vm.envOr("DEPLOYER_PRIVATE_KEY", anvilKey(0));
        d.chainId = block.chainid;
        d.deployedAt = block.number;
        d.roles = Roles({
            deployer: vm.addr(deployerKey),
            genesisMinter: vm.envOr("GENESIS_MINTER_ADDRESS", vm.addr(anvilKey(3))),
            genesisVault: vm.envOr("GENESIS_VAULT_ADDRESS", vm.addr(anvilKey(3))),
            anchor: vm.envOr("ANCHOR_ADDRESS", vm.addr(anvilKey(4))),
            attester: vm.envOr("ATTESTER_ADDRESS", vm.addr(anvilKey(5))),
            paymasterSigner: vm.envOr("PAYMASTER_SIGNER_ADDRESS", vm.addr(anvilKey(6)))
        });
        string memory baseURI = vm.envOr("METADATA_BASE_URI", string("http://localhost:3000/metadata/"));

        vm.startBroadcast(deployerKey);

        // Same parameters as the unit tests: 0.1 LINK base fee, 1 gwei gas price, 0.004 ETH per LINK.
        LocalVRFCoordinator vrf = new LocalVRFCoordinator(0.1 ether, 1e9, 4e15);
        vrf.createSubscriptionWithId(LOCAL_SUBSCRIPTION_ID);
        vrf.fundSubscription(LOCAL_SUBSCRIPTION_ID, LOCAL_SUBSCRIPTION_FUNDING);
        d.vrf = Vrf({
            coordinator: address(vrf),
            subscriptionId: LOCAL_SUBSCRIPTION_ID,
            keyHash: LOCAL_KEY_HASH,
            requestConfirmations: 1,
            nativePayment: false,
            mock: true
        });

        deployGame(
            d, baseURI, Paymaster({deposit: 100 ether, stake: 10 ether, unstakeDelaySec: 1 days, maxCostPerOp: 1 ether})
        );
        vrf.addConsumer(LOCAL_SUBSCRIPTION_ID, d.breeding);

        vm.stopBroadcast();

        writeDeployment(d, deploymentsPath());
    }
}
