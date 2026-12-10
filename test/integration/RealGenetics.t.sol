// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Vm} from "forge-std/Vm.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {CreatureNFT} from "../../src/CreatureNFT.sol";
import {Breeding} from "../../src/Breeding.sol";
import {GeneScience} from "../../src/GeneScience.sol";
import {BreedingBase} from "../BreedingBase.sol";

/// @notice Breeding with the real GeneScience and real genesis genomes (from packages/genome vectors):
///         the VRF callback fits in the configured gas limit and the egg's genome is exactly mixGenes(...).
contract RealGeneticsTest is BreedingBase {
    using stdJson for string;

    GeneScience internal realGene;
    address internal player = makeAddr("player");

    function setUp() public {
        vm.warp(1_700_000_000);
        _deployGame();
        realGene = new GeneScience();
        breeding.setGeneScience(realGene);
    }

    function _genesisGenome(uint256 index) internal view returns (uint256) {
        string memory json = vm.readFile("test/vectors/genome-vectors.json");
        return vm.parseUint(json.readString(string.concat(".genesis[", vm.toString(index), "].genome")));
    }

    function _mint(uint256 genome) internal returns (uint256 id) {
        vm.prank(minter);
        id = nft.mintGenesis(player, genome);
    }

    function test_crossLineageEgg_isExactlyMixGenes() public {
        uint256 gA = _genesisGenome(0); // #1, river
        uint256 gB = _genesisGenome(17); // #18, highlands
        uint256 m = _mint(gA);
        uint256 s = _mint(gB);

        uint256 requestId = _request(player, m, s);
        vm.recordLogs();
        uint256 child = _fulfill(requestId);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].topics[0] != Breeding.BreedingFailed.selector, "callback must not fail");
        }
        assertGt(child, 0, "egg minted");

        uint256 seed = uint256(keccak256(abi.encode(requestId, uint256(0)))); // VRFCoordinatorV2_5Mock word 0
        CreatureNFT.Creature memory c = nft.getCreature(child);
        assertEq(nft.genomeOf(child), realGene.mixGenes(gA, gB, seed), "egg genome == mixGenes");
        assertTrue(realGene.isValidGenome(nft.genomeOf(child)));
        assertEq(c.generation, 1);
        assertEq(nft.ownerOf(child), player);
    }

    /// The callback must fit callbackGasLimit with margin, measured on cold storage like a real VRF answer.
    function test_callbackGas_coldStorage_fitsLimit() public {
        uint256 m = _mint(_genesisGenome(34)); // #35, volcano
        uint256 s = _mint(_genesisGenome(48)); // #49, volcano rare
        uint256 requestId = _request(player, m, s);
        uint256[] memory words = new uint256[](1);
        words[0] = uint256(keccak256("vrf"));

        vm.cool(address(breeding));
        vm.cool(address(nft));
        vm.cool(address(realGene));
        vm.prank(address(vrf));
        uint256 before = gasleft();
        breeding.rawFulfillRandomWords(requestId, words);
        uint256 used = before - gasleft();

        (,, uint32 limit,,,) = breeding.vrfConfig();
        emit log_named_uint("callback gas (cold)", used);
        assertEq(nft.ownerOf(nft.nextTokenId() - 1), player, "egg minted");
        assertLt(used * 100, uint256(limit) * 75, "callback must stay under 75% of callbackGasLimit");
    }
}
