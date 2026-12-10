// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {EntryPoint} from "account-abstraction/core/EntryPoint.sol";
import {IEntryPoint} from "account-abstraction/interfaces/IEntryPoint.sol";
import {CreatureNFT} from "../../src/CreatureNFT.sol";
import {Breeding} from "../../src/Breeding.sol";
import {GamePaymaster} from "../../src/GamePaymaster.sol";
import {DeployBase} from "../../script/base/DeployBase.s.sol";
import {DeployLocal} from "../../script/DeployLocal.s.sol";
import {MintGenesis} from "../../script/MintGenesis.s.sol";
import {FulfillVrf} from "../../script/FulfillVrf.s.sol";
import {LocalVRFCoordinator} from "../../script/local/LocalVRFCoordinator.sol";

/// @notice Runs the local deploy scripts in-process (DeployLocal -> MintGenesis -> breed -> FulfillVrf), as
///         `pnpm chain:up` does against Anvil, and pins the committed deployments/31337.json addresses.
contract DeployScriptsTest is Test {
    address internal constant EP = 0x0000000071727De22e5e9d8628E2C7224DD6D3Fa;
    string internal constant OUT = "deployments/.forge-test.json";
    string internal constant COMMITTED = "deployments/31337.json";
    string internal constant MNEMONIC = "test test test test test test test test test test test junk";

    address internal deployer;
    address internal vault;

    function setUp() public {
        vm.chainId(31337);
        // Put a real v0.7 EntryPoint at the canonical address (its SenderCreator immutable stays valid).
        EntryPoint ep = new EntryPoint();
        vm.etch(EP, address(ep).code);
        deployer = vm.addr(vm.deriveKey(MNEMONIC, 0));
        vault = vm.addr(vm.deriveKey(MNEMONIC, 3));
        vm.deal(deployer, 1_000 ether);
        vm.setEnv("DEPLOYMENTS_FILE", OUT);
    }

    function _cleanup() internal {
        if (vm.exists(OUT)) vm.removeFile(OUT);
    }

    function test_deployLocal_mintGenesis_breed() public {
        DeployBase.Deployment memory d = new DeployLocal().run();

        // --- wiring
        CreatureNFT nft = CreatureNFT(d.creatureNFT);
        Breeding breeding = Breeding(d.breeding);
        GamePaymaster pm = GamePaymaster(payable(d.gamePaymaster));
        LocalVRFCoordinator vrf = LocalVRFCoordinator(d.vrf.coordinator);

        assertEq(d.roles.deployer, deployer);
        assertTrue(nft.hasRole(nft.DEFAULT_ADMIN_ROLE(), deployer));
        assertTrue(nft.hasRole(nft.GENESIS_MINTER_ROLE(), d.roles.genesisMinter));
        assertTrue(nft.hasRole(nft.BREEDER_ROLE(), d.breeding));
        assertTrue(nft.hasRole(nft.ANCHOR_ROLE(), d.roles.anchor));
        assertTrue(breeding.hasRole(breeding.ATTESTER_ROLE(), d.roles.attester));
        assertEq(breeding.owner(), deployer);
        assertEq(pm.owner(), deployer);
        assertEq(pm.verifyingSigner(), d.roles.paymasterSigner);
        assertTrue(pm.allowedTargets(d.breeding));
        assertTrue(pm.allowedTargets(d.creatureNFT));
        assertTrue(pm.allowedFactories(d.simpleAccountFactory));
        assertEq(IEntryPoint(EP).balanceOf(d.gamePaymaster), 100 ether);
        assertTrue(IEntryPoint(EP).getDepositInfo(d.gamePaymaster).staked);
        assertTrue(vrf.consumerIsAdded(d.vrf.subscriptionId, d.breeding));
        (uint256 subId,,,,,) = breeding.vrfConfig();
        assertEq(subId, d.vrf.subscriptionId);

        // Anvil dev accounts, never #1/#2 (Alto)
        assertEq(d.roles.genesisMinter, vault);
        assertEq(d.roles.genesisVault, vault);
        assertEq(d.roles.anchor, vm.addr(vm.deriveKey(MNEMONIC, 4)));
        assertEq(d.roles.attester, vm.addr(vm.deriveKey(MNEMONIC, 5)));
        assertEq(d.roles.paymasterSigner, vm.addr(vm.deriveKey(MNEMONIC, 6)));

        // --- record: same addresses as the committed deployments/31337.json (deterministic on a fresh chain)
        string memory out = vm.readFile(OUT);
        assertEq(vm.parseJsonAddress(out, ".contracts.creatureNFT"), d.creatureNFT);
        assertEq(vm.parseJsonString(out, ".vrf.subscriptionId"), vm.toString(d.vrf.subscriptionId));
        if (vm.exists(COMMITTED)) {
            string memory committed = vm.readFile(COMMITTED);
            string[7] memory keys = [
                "entryPoint",
                "simpleAccountFactory",
                "creatureNFT",
                "geneScience",
                "breeding",
                "gamePaymaster",
                "vrfCoordinator"
            ];
            for (uint256 i; i < keys.length; ++i) {
                string memory k = string.concat(".contracts.", keys[i]);
                assertEq(vm.parseJsonAddress(out, k), vm.parseJsonAddress(committed, k), keys[i]);
            }
            assertEq(
                vm.parseJsonString(out, ".vrf.subscriptionId"), vm.parseJsonString(committed, ".vrf.subscriptionId")
            );
        }

        // --- genesis: minted through the testnet path (no private key: broadcast as the record's minter, as with
        // forge --gcp), then run() is a no-op that only verifies and writes the record, and so is a second run
        MintGenesis mg = new MintGenesis();
        vm.expectRevert(abi.encodeWithSelector(MintGenesis.MinterLacksRole.selector, deployer));
        mg.mintAs(nft, vault, deployer);
        mg.mintAs(nft, vault, d.roles.genesisMinter);
        assertEq(nft.genesisMinted(), 50);
        mg.run();
        assertEq(nft.genesisMinted(), 50);
        assertEq(nft.balanceOf(vault), 50);
        uint256[] memory genomes = mg.loadGenesis();
        for (uint256 i; i < 50; ++i) {
            assertEq(nft.genomeOf(i + 1), genomes[i]);
            assertEq(nft.ownerOf(i + 1), vault);
        }
        assertEq(vm.parseJsonUint(vm.readFile(OUT), ".genesis.minted"), 50);
        assertEq(vm.parseJsonUint(vm.readFile(OUT), ".genesis.lastTokenId"), 50);
        mg.run();
        assertEq(nft.totalSupply(), 50);

        // --- breed two genesis capybaras and answer the VRF request with the helper
        Breeding.Attestation memory att =
            Breeding.Attestation({owner: vault, matronId: 1, sireId: 2, nonce: 1, deadline: block.timestamp + 1 hours});
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(vm.deriveKey(MNEMONIC, 5), breeding.attestationDigest(att));
        vm.prank(vault);
        uint256 requestId = breeding.requestBreeding(1, 2, att, abi.encodePacked(r, s, v));

        vm.setEnv("REQUEST_ID", vm.toString(requestId));
        new FulfillVrf().run();
        vm.setEnv("REQUEST_ID", "0");
        assertEq(nft.totalSupply(), 51);
        assertEq(nft.ownerOf(51), vault);
        assertFalse(breeding.isPending(1));

        _cleanup();
    }

    function test_revert_noEntryPoint() public {
        vm.etch(EP, "");
        DeployLocal s = new DeployLocal();
        vm.expectRevert();
        s.run();
        _cleanup();
    }
}
