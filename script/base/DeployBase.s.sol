// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script} from "forge-std/Script.sol";
import {IEntryPoint} from "account-abstraction/interfaces/IEntryPoint.sol";
import {SimpleAccountFactory} from "account-abstraction/samples/SimpleAccountFactory.sol";
import {CreatureNFT} from "../../src/CreatureNFT.sol";
import {GeneScience} from "../../src/GeneScience.sol";
import {Breeding} from "../../src/Breeding.sol";
import {GamePaymaster} from "../../src/GamePaymaster.sol";

/// @notice Shared pieces of the deploy scripts: the game deployment itself and the deployment record
///         (`contracts/deployments/<chainId>.json`, read by packages/contracts-abi and the services).
abstract contract DeployBase is Script {
    /// @notice ERC-4337 EntryPoint v0.7, canonical address on every chain.
    /// @dev EntryPoint v0.7 as compiled locally and deployed on Anvil by infra/anvil/deploy-entrypoint.sh
    ///      (its bytes differ from mainnet's, hence a different CREATE2 address).
    address internal constant ENTRY_POINT_V07_LOCAL = 0x0000000071727De22e5e9d8628E2C7224DD6D3Fa;
    /// @dev The canonical eth-infinitism EntryPoint v0.7 on public chains (Arbitrum Sepolia included).
    address internal constant ENTRY_POINT_V07_CANONICAL = 0x0000000071727De22E5E9d8BAf0edAc6f37da032;
    /// @notice Anvil's default mnemonic. Its keys are public: local dev only.
    string internal constant ANVIL_MNEMONIC = "test test test test test test test test test test test junk";
    uint256 internal constant ANVIL_CHAIN_ID = 31337;
    uint32 internal constant CALLBACK_GAS_LIMIT = 500_000;

    struct Roles {
        address deployer;
        address genesisMinter;
        address genesisVault;
        address anchor;
        address attester;
        address paymasterSigner;
    }

    struct Vrf {
        address coordinator;
        uint256 subscriptionId;
        bytes32 keyHash;
        uint16 requestConfirmations;
        bool nativePayment;
        bool mock;
    }

    struct Paymaster {
        uint256 deposit;
        uint256 stake;
        uint32 unstakeDelaySec;
        uint256 maxCostPerOp;
    }

    struct Deployment {
        uint256 chainId;
        uint256 deployedAt;
        address entryPoint;
        address simpleAccountFactory;
        address creatureNFT;
        address geneScience;
        address breeding;
        address gamePaymaster;
        Vrf vrf;
        Roles roles;
    }

    // ---------------------------------------------------------------- paths

    /// @notice Deployment record path, relative to contracts/. Override with DEPLOYMENTS_FILE.
    function deploymentsPath() internal view returns (string memory) {
        return vm.envOr("DEPLOYMENTS_FILE", string.concat("deployments/", vm.toString(block.chainid), ".json"));
    }

    function anvilKey(uint32 index) internal pure returns (uint256) {
        return vm.deriveKey(ANVIL_MNEMONIC, index);
    }

    // ---------------------------------------------------------------- checks

    /// @notice The EntryPoint v0.7 for this chain: the locally compiled one on Anvil (31337), else the canonical one.
    function entryPointV07() internal view returns (address) {
        return block.chainid == 31337 ? ENTRY_POINT_V07_LOCAL : ENTRY_POINT_V07_CANONICAL;
    }

    /// @notice Delay before a new CreatureNFT admin can accept the role (AccessControlDefaultAdminRules): none on
    ///         Anvil, else ADMIN_TRANSFER_DELAY_SEC (default 2 days).
    function adminTransferDelay() internal view returns (uint48) {
        if (block.chainid == ANVIL_CHAIN_ID) return 0;
        return uint48(vm.envOr("ADMIN_TRANSFER_DELAY_SEC", uint256(2 days)));
    }

    function requireEntryPoint() internal view {
        address ep = entryPointV07();
        require(
            ep.code.length > 0,
            string.concat(
                "EntryPoint v0.7 not found at ",
                vm.toString(ep),
                ". On Anvil run infra/anvil/deploy-entrypoint.sh (or `docker compose --profile bundler up -d`) first."
            )
        );
        // A v0.7 EntryPoint answers getNonce(address,uint192); anything else at that address is a setup error.
        try IEntryPoint(ep).getNonce(address(1), 0) returns (uint256) {}
        catch {
            revert("Code at the EntryPoint address does not behave like EntryPoint v0.7");
        }
    }

    // ---------------------------------------------------------------- deploy

    /// @notice Deploys and wires the game. Must run inside a broadcast from `d.roles.deployer`, with
    ///         `d.vrf.coordinator` already deployed and the subscription created and funded.
    ///         Adding Breeding as a VRF consumer is left to the caller (who must own the subscription).
    /// @dev Contract creation order is fixed: on a fresh chain the addresses only depend on the deployer's nonce.
    function deployGame(Deployment memory d, string memory baseURI, Paymaster memory pm) internal {
        IEntryPoint ep = IEntryPoint(entryPointV07());
        d.entryPoint = address(ep);

        SimpleAccountFactory factory = new SimpleAccountFactory(ep);
        GeneScience gene = new GeneScience();
        CreatureNFT nft = new CreatureNFT(d.roles.deployer, adminTransferDelay(), baseURI);
        Breeding breeding = new Breeding(
            d.vrf.coordinator,
            nft,
            gene,
            Breeding.VrfConfig({
                subscriptionId: d.vrf.subscriptionId,
                keyHash: d.vrf.keyHash,
                callbackGasLimit: CALLBACK_GAS_LIMIT,
                requestConfirmations: d.vrf.requestConfirmations,
                numWords: 1,
                nativePayment: d.vrf.nativePayment
            }),
            d.roles.deployer
        );
        GamePaymaster paymaster = new GamePaymaster(ep, d.roles.paymasterSigner, pm.maxCostPerOp);

        nft.grantRole(nft.GENESIS_MINTER_ROLE(), d.roles.genesisMinter);
        nft.grantRole(nft.BREEDER_ROLE(), address(breeding));
        nft.grantRole(nft.ANCHOR_ROLE(), d.roles.anchor);
        breeding.grantRole(breeding.ATTESTER_ROLE(), d.roles.attester);

        paymaster.setAllowedTarget(address(breeding), true);
        paymaster.setAllowedTarget(address(nft), true);
        paymaster.setAllowedFactory(address(factory), true);
        if (pm.deposit > 0) paymaster.deposit{value: pm.deposit}();
        if (pm.stake > 0) paymaster.addStake{value: pm.stake}(pm.unstakeDelaySec);

        d.simpleAccountFactory = address(factory);
        d.geneScience = address(gene);
        d.creatureNFT = address(nft);
        d.breeding = address(breeding);
        d.gamePaymaster = address(paymaster);
    }

    // ---------------------------------------------------------------- record

    /// @notice Writes the deployment record (format consumed by packages/contracts-abi).
    function writeDeployment(Deployment memory d, string memory path) internal {
        string memory c = "contracts";
        vm.serializeAddress(c, "entryPoint", d.entryPoint);
        vm.serializeAddress(c, "simpleAccountFactory", d.simpleAccountFactory);
        vm.serializeAddress(c, "creatureNFT", d.creatureNFT);
        vm.serializeAddress(c, "geneScience", d.geneScience);
        vm.serializeAddress(c, "breeding", d.breeding);
        vm.serializeAddress(c, "gamePaymaster", d.gamePaymaster);
        string memory contractsJson = vm.serializeAddress(c, "vrfCoordinator", d.vrf.coordinator);

        string memory v = "vrf";
        // Decimal string: real subscription ids are 256-bit and do not fit a JSON number.
        vm.serializeString(v, "subscriptionId", vm.toString(d.vrf.subscriptionId));
        vm.serializeBytes32(v, "keyHash", d.vrf.keyHash);
        string memory vrfJson = vm.serializeBool(v, "mock", d.vrf.mock);

        string memory r = "roles";
        vm.serializeAddress(r, "deployer", d.roles.deployer);
        vm.serializeAddress(r, "genesisMinter", d.roles.genesisMinter);
        vm.serializeAddress(r, "genesisVault", d.roles.genesisVault);
        vm.serializeAddress(r, "anchor", d.roles.anchor);
        vm.serializeAddress(r, "attester", d.roles.attester);
        string memory rolesJson = vm.serializeAddress(r, "paymasterSigner", d.roles.paymasterSigner);

        string memory root = "deployment";
        vm.serializeUint(root, "chainId", d.chainId);
        vm.serializeUint(root, "deployedAt", d.deployedAt);
        vm.serializeString(root, "contracts", contractsJson);
        vm.serializeString(root, "vrf", vrfJson);
        vm.serializeString(root, "roles", rolesJson);
        string memory json = vm.serializeString(root, "genesis", genesisJson(CreatureNFT(d.creatureNFT)));
        vm.writeJson(json, path);
    }

    /// @notice `{ minted, firstTokenId, lastTokenId }` from on-chain state. Genesis tokens are 1..minted
    ///         (MintGenesis refuses to mint them after any other token).
    function genesisJson(CreatureNFT nft) internal returns (string memory) {
        uint256 minted = nft.genesisMinted();
        string memory g = "genesis";
        vm.serializeUint(g, "minted", minted);
        vm.serializeUint(g, "firstTokenId", minted > 0 ? 1 : 0);
        return vm.serializeUint(g, "lastTokenId", minted);
    }
}
