// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IGeneScience} from "./interfaces/IGeneScience.sol";
import {GenomeSpec} from "./generated/GenomeSpec.sol";

/// @title GeneScience
/// @notice Inheritance and mutations of genome spec v1.
/// @dev Must match `mixGenes` in packages/genome bit for bit (test/vectors/genome-vectors.json).
///      Per gene g, with r = keccak256(seed, g) and d_k = the k-th 16-bit word of r:
///      d_0 picks the dominant parent, d_1..d_4 pick one allele for each child slot and
///      d_5 rolls the mutation. Draws become basis points with (d * 10000) >> 16, not modulo.
contract GeneScience is IGeneScience {
    enum Fault {
        None,
        Version,
        Reserved,
        Range
    }

    error InvalidVersion(uint256 genome);
    error ReservedBitsSet(uint256 genome);
    error AlleleOutOfRange(uint256 genome, uint256 gene, uint256 allele);

    /// @inheritdoc IGeneScience
    function mixGenes(uint256 genomeA, uint256 genomeB, uint256 seed) external pure returns (uint256 child) {
        _validate(genomeA);
        _validate(genomeB);

        child = uint256(GenomeSpec.VERSION) << GenomeSpec.VERSION_SHIFT;
        for (uint256 g; g < GenomeSpec.GENE_COUNT; ++g) {
            uint256 off = GenomeSpec.offset(g);
            uint256 bits = GenomeSpec.bits(g);
            uint256 geneMask = (1 << (GenomeSpec.ALLELES_PER_GENE * bits)) - 1;
            uint256 alleles =
                _crossGene(g, (genomeA >> off) & geneMask, (genomeB >> off) & geneMask, bits, _geneRandom(seed, g));
            child |= alleles << off;
        }
    }

    /// @inheritdoc IGeneScience
    function specVersion() external pure returns (uint8) {
        return GenomeSpec.VERSION;
    }

    /// @notice Whether a genome decodes under this spec (version, reserved bits, value ranges).
    /// @param genome Packed genome to check.
    function isValidGenome(uint256 genome) external pure returns (bool) {
        (Fault fault,,) = _check(genome);
        return fault == Fault.None;
    }

    function _validate(uint256 genome) private pure {
        (Fault fault, uint256 g, uint256 a) = _check(genome);
        if (fault == Fault.None) return;
        if (fault == Fault.Version) revert InvalidVersion(genome);
        if (fault == Fault.Reserved) revert ReservedBitsSet(genome);
        revert AlleleOutOfRange(genome, g, a);
    }

    /// @dev Same checks, in the same order, as decodeGenome in packages/genome.
    function _check(uint256 genome) private pure returns (Fault, uint256, uint256) {
        if (genome >> GenomeSpec.VERSION_SHIFT != GenomeSpec.VERSION) return (Fault.Version, 0, 0);
        if (genome & GenomeSpec.RESERVED_MASK != 0) return (Fault.Reserved, 0, 0);

        for (uint256 g; g < GenomeSpec.GENE_COUNT; ++g) {
            (uint256 off, uint256 bits, uint256 mask) = _geometry(g);
            uint256 count = GenomeSpec.valueCount(g);
            for (uint256 a; a < GenomeSpec.ALLELES_PER_GENE; ++a) {
                if ((genome >> (off + a * bits)) & mask >= count) return (Fault.Range, g, a);
            }
        }
        return (Fault.None, 0, 0);
    }

    /// @dev Child slots: [dominant parent, other parent, parent A, parent B].
    function _crossGene(uint256 g, uint256 a, uint256 b, uint256 bits, uint256 r) private pure returns (uint256) {
        (uint256 p, uint256 o) = r & 1 == 0 ? (a, b) : (b, a);
        uint256 slot1 = _pick(o, bits, r >> 32);
        uint256 slot0 = _mutate(g, _pick(p, bits, r >> 16), slot1, r >> 80);
        uint256 slot2 = _pick(a, bits, r >> 48);
        uint256 slot3 = _pick(b, bits, r >> 64);
        return slot0 | (slot1 << bits) | (slot2 << (2 * bits)) | (slot3 << (3 * bits));
    }

    function _mutate(uint256 g, uint256 slot0, uint256 slot1, uint256 draw) private pure returns (uint256) {
        (bool found, uint256 result, uint256 bps) = GenomeSpec.mutation(g, slot0, slot1);
        return found && _toBps(draw) < bps ? result : slot0;
    }

    /// @dev Picks one of a parent's four alleles with the 50/25/15/10 odds.
    function _pick(uint256 alleles, uint256 bits, uint256 draw) private pure returns (uint256) {
        uint256 x = _toBps(draw);
        uint256 i;
        if (x < GenomeSpec.ALLELE_CUM_BPS_0) i = 0;
        else if (x < GenomeSpec.ALLELE_CUM_BPS_1) i = 1;
        else if (x < GenomeSpec.ALLELE_CUM_BPS_2) i = 2;
        else i = 3;
        return (alleles >> (i * bits)) & ((1 << bits) - 1);
    }

    function _toBps(uint256 draw) private pure returns (uint256) {
        return ((draw & 0xffff) * GenomeSpec.BPS) >> 16;
    }

    /// @dev keccak256(abi.encode(seed, g)) in scratch space, without touching free memory.
    function _geneRandom(uint256 seed, uint256 g) private pure returns (uint256 r) {
        assembly ("memory-safe") {
            mstore(0x00, seed)
            mstore(0x20, g)
            r := keccak256(0x00, 0x40)
        }
    }

    function _geometry(uint256 g) private pure returns (uint256 off, uint256 bits, uint256 mask) {
        off = GenomeSpec.offset(g);
        bits = GenomeSpec.bits(g);
        mask = (1 << bits) - 1;
    }
}
