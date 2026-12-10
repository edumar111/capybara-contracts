// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {DeployBase} from "./base/DeployBase.s.sol";
import {CreatureNFT} from "../src/CreatureNFT.sol";

/// @title MintGenesis
/// @notice Mints the 50 generation-0 capybaras of data/genesis.json (a frozen copy of the game's genesis
///         collection), in token order, to the genesis vault of the deployment record, then checks every on-chain genome against the file.
///         Idempotent: tokens already minted are skipped (re-running after a full mint only verifies).
///
///   forge script script/MintGenesis.s.sol --rpc-url http://localhost:8545 --broadcast
///
///   # testnet, minter key in Google Cloud KMS (forge's --gcp signer; GCP_PROJECT_ID, GCP_LOCATION,
///   # GCP_KEY_RING, GCP_KEY_NAME, GCP_KEY_VERSION in the env; --sender = the record's roles.genesisMinter):
///   forge script script/MintGenesis.s.sol --rpc-url $ARBITRUM_SEPOLIA_RPC_URL --gcp --sender $GENESIS_MINTER_ADDRESS --broadcast
///
/// Env:
///   GENESIS_MINTER_PRIVATE_KEY  key holding GENESIS_MINTER_ROLE (default on Anvil only: dev account #3). When it is
///                               unset off Anvil, the script broadcasts as roles.genesisMinter of the record with
///                               whatever signer forge was given (--gcp, --ledger, --account...).
///   DEPLOYMENTS_FILE            deployments/<chainId>.json (relative to contracts/)
contract MintGenesis is DeployBase {
    string internal constant GENESIS_FILE = "data/genesis.json";

    error GenesisCountMismatch(uint256 expected, uint256 found);
    error GenesisTokenOrder(uint256 index, uint256 token);
    error GenesisNotFirst(uint256 genesisMinted, uint256 nextTokenId);
    error MinterLacksRole(address minter);
    error GenomeMismatch(uint256 tokenId, uint256 expected, uint256 onChain);

    function run() external {
        string memory path = deploymentsPath();
        string memory record = vm.readFile(path);
        CreatureNFT nft = CreatureNFT(vm.parseJsonAddress(record, ".contracts.creatureNFT"));
        address vault = vm.parseJsonAddress(record, ".roles.genesisVault");

        if (block.chainid == ANVIL_CHAIN_ID) {
            mint(nft, vault, vm.envOr("GENESIS_MINTER_PRIVATE_KEY", anvilKey(3)));
        } else if (vm.envExists("GENESIS_MINTER_PRIVATE_KEY")) {
            mint(nft, vault, vm.envUint("GENESIS_MINTER_PRIVATE_KEY"));
        } else {
            mintAs(nft, vault, vm.parseJsonAddress(record, ".roles.genesisMinter"));
        }
        vm.writeJson(genesisJson(nft), path, ".genesis");
    }

    /// @notice Mints whatever is missing and verifies all genomes. Separate from run() so tests can call it.
    function mint(CreatureNFT nft, address vault, uint256 minterKey) public {
        _mint(nft, vault, vm.addr(minterKey), minterKey);
    }

    /// @notice Same as mint(), broadcasting as `minter` with the signer forge was given (e.g. --gcp for Cloud KMS).
    function mintAs(CreatureNFT nft, address vault, address minter) public {
        _mint(nft, vault, minter, 0);
    }

    /// @dev minterKey == 0: broadcast as `minter` through forge's configured signer.
    function _mint(CreatureNFT nft, address vault, address minter, uint256 minterKey) internal {
        uint256[] memory genomes = loadGenesis();
        uint256 cap = nft.GENESIS_CAP();
        if (genomes.length != cap) revert GenesisCountMismatch(cap, genomes.length);

        uint256 already = nft.genesisMinted();
        if (already < cap) {
            // Genesis ids must be 1..50: refuse if anything else was minted first.
            if (nft.nextTokenId() != already + 1) revert GenesisNotFirst(already, nft.nextTokenId());
            if (!nft.hasRole(nft.GENESIS_MINTER_ROLE(), minter)) revert MinterLacksRole(minter);

            if (minterKey != 0) vm.startBroadcast(minterKey);
            else vm.startBroadcast(minter);
            for (uint256 i = already; i < cap; ++i) {
                nft.mintGenesis(vault, genomes[i]);
            }
            vm.stopBroadcast();
        }

        for (uint256 i; i < cap; ++i) {
            uint256 onChain = nft.genomeOf(i + 1);
            if (onChain != genomes[i]) revert GenomeMismatch(i + 1, genomes[i], onChain);
        }
    }

    /// @notice Genomes from genesis.json, index i = token i + 1.
    function loadGenesis() public view returns (uint256[] memory genomes) {
        string memory json = vm.readFile(GENESIS_FILE);
        uint256 n;
        while (vm.keyExistsJson(json, string.concat(".creatures[", vm.toString(n), "]"))) ++n;
        genomes = new uint256[](n);
        for (uint256 i; i < n; ++i) {
            string memory key = string.concat(".creatures[", vm.toString(i), "]");
            uint256 token = vm.parseJsonUint(json, string.concat(key, ".token"));
            if (token != i + 1) revert GenesisTokenOrder(i, token);
            genomes[i] = uint256(vm.parseJsonBytes32(json, string.concat(key, ".hex")));
        }
    }
}
