// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test, console} from "forge-std/Test.sol";
import {GeneScience} from "../src/GeneScience.sol";
import {GenomeSpec} from "../src/generated/GenomeSpec.sol";

/// @dev Vectors come from packages/genome (`pnpm --filter @capybara/genome generate:vectors`), so these tests
///      compare GeneScience with the TypeScript reference bit for bit.
contract GeneScienceTest is Test {
    struct Cross {
        uint256 a;
        uint256 b;
        uint256 child;
        uint256 seed;
    }

    struct Invalid {
        string error;
        uint256 genome;
    }

    GeneScience internal gs;
    string internal json;

    function setUp() public {
        gs = new GeneScience();
        json = vm.readFile(string.concat(vm.projectRoot(), "/test/vectors/genome-vectors.json"));
    }

    // ---------------------------------------------------------------- vectors from packages/genome

    function test_specVersionMatchesVectors() public view {
        assertEq(gs.specVersion(), vm.parseJsonUint(json, ".specVersion"));
        assertEq(gs.specVersion(), GenomeSpec.VERSION);
    }

    function test_vectors_crossesMatchTypeScript() public view {
        Cross[] memory crosses = abi.decode(
            vm.parseJsonTypeArray(json, ".crosses", "Cross(uint256 a,uint256 b,uint256 child,uint256 seed)"), (Cross[])
        );
        assertGe(crosses.length, 200);
        for (uint256 i; i < crosses.length; ++i) {
            Cross memory c = crosses[i];
            assertEq(gs.mixGenes(c.a, c.b, c.seed), c.child, string.concat("cross #", vm.toString(i)));
        }
    }

    function test_vectors_genesisDecodes() public view {
        assertTrue(vm.keyExistsJson(json, ".genesis[49]"));
        assertFalse(vm.keyExistsJson(json, ".genesis[50]"));
        for (uint256 i; i < 50; ++i) {
            string memory path = string.concat(".genesis[", vm.toString(i), "]");
            assertEq(vm.parseJsonUint(json, string.concat(path, ".token")), i + 1);
            uint256 genome = vm.parseJsonUint(json, string.concat(path, ".genome"));
            assertTrue(gs.isValidGenome(genome));
            for (uint256 g; g < GenomeSpec.GENE_COUNT; ++g) {
                uint256[] memory alleles =
                    vm.parseJsonUintArray(json, string.concat(path, ".alleles[", vm.toString(g), "]"));
                assertEq(alleles.length, 4);
                for (uint256 a; a < 4; ++a) {
                    assertEq(_allele(genome, g, a), alleles[a], string.concat(path, " gene ", vm.toString(g)));
                }
            }
        }
    }

    function test_vectors_invalidGenomesRevert() public {
        Invalid[] memory bad =
            abi.decode(vm.parseJsonTypeArray(json, ".invalid", "Invalid(string error,uint256 genome)"), (Invalid[]));
        assertGt(bad.length, 0);
        uint256 valid = vm.parseJsonUint(json, ".genesis[0].genome");
        for (uint256 i; i < bad.length; ++i) {
            bytes4 selector = _selector(bad[i].error);
            assertFalse(gs.isValidGenome(bad[i].genome));
            vm.expectPartialRevert(selector);
            gs.mixGenes(bad[i].genome, valid, 1);
            vm.expectPartialRevert(selector);
            gs.mixGenes(valid, bad[i].genome, 1);
        }
    }

    function test_revertData() public {
        uint256 valid = vm.parseJsonUint(json, ".genesis[0].genome");
        vm.expectRevert(abi.encodeWithSelector(GeneScience.InvalidVersion.selector, uint256(0)));
        gs.mixGenes(valid, 0, 0);
        uint256 bad = valid | (1 << 236);
        vm.expectRevert(abi.encodeWithSelector(GeneScience.ReservedBitsSet.selector, bad));
        gs.mixGenes(bad, valid, 0);
        bad = valid | (15 << (GenomeSpec.ELEMENT_OFFSET + 2 * GenomeSpec.ELEMENT_BITS)); // element R2 = 15
        vm.expectRevert(abi.encodeWithSelector(GeneScience.AlleleOutOfRange.selector, bad, GenomeSpec.ELEMENT, 2));
        gs.mixGenes(valid, bad, 0);
    }

    // ---------------------------------------------------------------- properties

    /// @dev Any valid parents and seed: the child is valid and every allele is inherited or a mutation.
    function testFuzz_childAllelesComeFromParents(uint256 rawA, uint256 rawB, uint256 seed) public view {
        uint256 a = _sanitize(rawA);
        uint256 b = _sanitize(rawB);
        uint256 child = gs.mixGenes(a, b, seed);
        assertTrue(gs.isValidGenome(child));
        for (uint256 g; g < GenomeSpec.GENE_COUNT; ++g) {
            _checkGene(a, b, child, g);
        }
    }

    function _checkGene(uint256 a, uint256 b, uint256 child, uint256 g) internal pure {
        uint256 s0 = _allele(child, g, 0);
        uint256 s1 = _allele(child, g, 1);
        assertTrue(_has(a, g, _allele(child, g, 2)), "slot2 not from A");
        assertTrue(_has(b, g, _allele(child, g, 3)), "slot3 not from B");
        assertTrue(_has(a, g, s1) || _has(b, g, s1), "slot1 not from a parent");
        if (_has(a, g, s0) || _has(b, g, s0)) return;
        // Not inherited: must be the result of a mutation of {x, s1} with x an allele of a parent.
        assertTrue(_isMutation(a, g, s0, s1) || _isMutation(b, g, s0, s1), "slot0 neither inherited nor a mutation");
    }

    function _isMutation(uint256 parent, uint256 g, uint256 s0, uint256 s1) internal pure returns (bool) {
        for (uint256 i; i < 4; ++i) {
            (bool found, uint256 result,) = GenomeSpec.mutation(g, _allele(parent, g, i), s1);
            if (found && result == s0) return true;
        }
        return false;
    }

    /// @dev Parents that always qualify for a mutation (all-water x all-light): slot0 is water, light or rainbow.
    function testFuzz_mutationPairOnlyYieldsParentsOrResult(uint256 seed) public view {
        uint256 a = _withElement(_base(), GenomeSpec.ELEMENT_WATER);
        uint256 b = _withElement(_base(), GenomeSpec.ELEMENT_LIGHT);
        uint256 child = gs.mixGenes(a, b, seed);
        uint256 s0 = _allele(child, GenomeSpec.ELEMENT, 0);
        uint256 s1 = _allele(child, GenomeSpec.ELEMENT, 1);
        assertTrue(s1 == GenomeSpec.ELEMENT_WATER || s1 == GenomeSpec.ELEMENT_LIGHT);
        assertTrue(s0 == GenomeSpec.ELEMENT_WATER || s0 == GenomeSpec.ELEMENT_LIGHT || s0 == GenomeSpec.ELEMENT_RAINBOW);
        if (s0 != GenomeSpec.ELEMENT_RAINBOW) assertTrue(s0 != s1, "dominant and R1 come from different parents");
    }

    function testFuzz_samePairNeverMutates(uint256 seed) public view {
        uint256 a = _withElement(_base(), GenomeSpec.ELEMENT_LIGHT);
        uint256 child = gs.mixGenes(a, a, seed);
        assertEq(child, a, "self-cross of a homozygous genome is itself");
    }

    // ---------------------------------------------------------------- statistics (10,000 crosses)

    /// @dev 10,000 crosses with seeds keccak256(i). Colour genes carry distinct alleles per parent (A = 0..3,
    ///      B = 10..13), so each child slot tells which parent and which allele index it came from. Element is
    ///      all-water x all-light, so the pair always qualifies for the water + light -> rainbow mutation.
    ///      Checked against the stated 50/25/15/10% and 12% (draws are scaled, (d * 10000) >> 16, so the exact
    ///      odds are within 1/65536 of those). Tolerances are ~4.5-5 standard deviations: 30k dominant-source
    ///      samples (150 bps), 120k allele draws (75 bps), 10k mutation chances (150 bps).
    function test_stats_10000Crosses() public view {
        uint256 n = 10_000;
        (uint256 a, uint256 b) = _statsParents();
        // [0] slot0 from A (dominant source), [1..4] allele index 0..3 over every drawn slot, [5] mutations
        uint256[6] memory c;
        for (uint256 s; s < n; ++s) {
            _tally(gs.mixGenes(a, b, uint256(keccak256(abi.encode(s)))), c);
        }
        uint256 slots = n * 3 * 4;
        uint256 fromA = c[0] * 10_000 / (n * 3);
        uint256 mutation = c[5] * 10_000 / n;
        console.log("dominant from A (bps):", fromA);
        console.log("allele index 0..3 (bps):", c[1] * 10_000 / slots, c[2] * 10_000 / slots);
        console.log("                       ", c[3] * 10_000 / slots, c[4] * 10_000 / slots);
        console.log("mutation rate (bps):", mutation);
        assertApproxEqAbs(fromA, 5000, 150, "dominant source ~50%");
        assertApproxEqAbs(c[1] * 10_000 / slots, 5000, 75, "dominant ~50%");
        assertApproxEqAbs(c[2] * 10_000 / slots, 2500, 75, "R1 ~25%");
        assertApproxEqAbs(c[3] * 10_000 / slots, 1500, 75, "R2 ~15%");
        assertApproxEqAbs(c[4] * 10_000 / slots, 1000, 75, "R3 ~10%");
        assertApproxEqAbs(mutation, 1200, 150, "mutation ~12%");
    }

    function _statsGenes() internal pure returns (uint256[3] memory) {
        return [GenomeSpec.PRIMARY_COLOR, GenomeSpec.SECONDARY_COLOR, GenomeSpec.EYE_COLOR];
    }

    function _statsParents() internal pure returns (uint256 a, uint256 b) {
        uint256[3] memory genes = _statsGenes();
        a = _base();
        b = _base();
        for (uint256 k; k < 3; ++k) {
            for (uint256 i; i < 4; ++i) {
                a = _setAllele(a, genes[k], i, i);
                b = _setAllele(b, genes[k], i, 10 + i);
            }
        }
        a = _withElement(a, GenomeSpec.ELEMENT_WATER);
        b = _withElement(b, GenomeSpec.ELEMENT_LIGHT);
    }

    function _tally(uint256 child, uint256[6] memory c) internal pure {
        uint256[3] memory genes = _statsGenes();
        for (uint256 k; k < 3; ++k) {
            for (uint256 slot; slot < 4; ++slot) {
                uint256 v = _allele(child, genes[k], slot);
                if (slot == 0 && v < 10) ++c[0];
                if (slot == 2) require(v < 10, "slot2 not from A");
                if (slot == 3) require(v >= 10, "slot3 not from B");
                ++c[1 + (v < 10 ? v : v - 10)];
            }
        }
        if (_allele(child, GenomeSpec.ELEMENT, 0) == GenomeSpec.ELEMENT_RAINBOW) ++c[5];
    }

    function test_gas_mixGenes() public view {
        uint256 a = vm.parseJsonUint(json, ".genesis[0].genome");
        uint256 b = vm.parseJsonUint(json, ".genesis[25].genome");
        uint256 before = gasleft();
        gs.mixGenes(a, b, 42);
        uint256 used = before - gasleft();
        console.log("mixGenes gas (external call):", used);
        assertLt(used, 100_000);
    }

    // ---------------------------------------------------------------- helpers

    function _selector(string memory name) internal pure returns (bytes4) {
        bytes32 h = keccak256(bytes(name));
        if (h == keccak256("InvalidVersion")) return GeneScience.InvalidVersion.selector;
        if (h == keccak256("ReservedBitsSet")) return GeneScience.ReservedBitsSet.selector;
        if (h == keccak256("AlleleOutOfRange")) return GeneScience.AlleleOutOfRange.selector;
        revert(string.concat("unknown error in vectors: ", name));
    }

    function _allele(uint256 genome, uint256 g, uint256 a) internal pure returns (uint256) {
        uint256 bits = GenomeSpec.bits(g);
        return (genome >> (GenomeSpec.offset(g) + a * bits)) & ((1 << bits) - 1);
    }

    function _setAllele(uint256 genome, uint256 g, uint256 a, uint256 v) internal pure returns (uint256) {
        uint256 bits = GenomeSpec.bits(g);
        uint256 at = GenomeSpec.offset(g) + a * bits;
        return (genome & ~(((1 << bits) - 1) << at)) | (v << at);
    }

    function _has(uint256 genome, uint256 g, uint256 v) internal pure returns (bool) {
        for (uint256 a; a < 4; ++a) {
            if (_allele(genome, g, a) == v) return true;
        }
        return false;
    }

    function _withElement(uint256 genome, uint256 element) internal pure returns (uint256) {
        for (uint256 a; a < 4; ++a) {
            genome = _setAllele(genome, GenomeSpec.ELEMENT, a, element);
        }
        return genome;
    }

    /// @dev Version byte set, every allele 0 (valid: index 0 exists in every gene).
    function _base() internal pure returns (uint256) {
        return uint256(GenomeSpec.VERSION) << GenomeSpec.VERSION_SHIFT;
    }

    /// @dev Maps arbitrary bits to a valid genome: each allele reduced modulo its gene's value count.
    function _sanitize(uint256 raw) internal pure returns (uint256 genome) {
        genome = _base();
        for (uint256 g; g < GenomeSpec.GENE_COUNT; ++g) {
            for (uint256 a; a < 4; ++a) {
                genome = _setAllele(genome, g, a, _allele(raw, g, a) % GenomeSpec.valueCount(g));
            }
        }
    }
}
