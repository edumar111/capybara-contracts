// SPDX-License-Identifier: MIT
// GENERATED FILE - DO NOT EDIT.
// Source: packages/genome/src/genome-spec.json
// Regenerate: pnpm --filter @capybara/genome generate:solidity
pragma solidity ^0.8.28;

/// @notice Genome layout, inheritance odds and mutation table of genome spec v1.
/// @dev Allele a of gene g lives at bits [offset(g) + a * bits(g), offset(g) + (a + 1) * bits(g)).
library GenomeSpec {
    uint8 internal constant VERSION = 1;
    uint256 internal constant VERSION_SHIFT = 248;
    uint256 internal constant GENE_COUNT = 14;
    uint256 internal constant ALLELES_PER_GENE = 4;
    uint256 internal constant GENE_BITS = 236;
    /// @dev Bits 236..247; must be zero.
    uint256 internal constant RESERVED_MASK = 0xfff00000000000000000000000000000000000000000000000000000000000;

    // Inheritance: cumulative basis points over allele positions [dominant, R1, R2, R3].
    uint256 internal constant BPS = 10000;
    uint256 internal constant ALLELE_CUM_BPS_0 = 5000;
    uint256 internal constant ALLELE_CUM_BPS_1 = 7500;
    uint256 internal constant ALLELE_CUM_BPS_2 = 9000;
    uint256 internal constant ALLELE_CUM_BPS_3 = 10000;

    // gene 0: species
    uint256 internal constant SPECIES = 0;
    uint256 internal constant SPECIES_OFFSET = 0;
    uint256 internal constant SPECIES_BITS = 3;
    uint256 internal constant SPECIES_VALUE_COUNT = 1;
    // gene 1: element
    uint256 internal constant ELEMENT = 1;
    uint256 internal constant ELEMENT_OFFSET = 12;
    uint256 internal constant ELEMENT_BITS = 4;
    uint256 internal constant ELEMENT_VALUE_COUNT = 9;
    // gene 2: pattern
    uint256 internal constant PATTERN = 2;
    uint256 internal constant PATTERN_OFFSET = 28;
    uint256 internal constant PATTERN_BITS = 4;
    uint256 internal constant PATTERN_VALUE_COUNT = 6;
    // gene 3: primaryColor
    uint256 internal constant PRIMARY_COLOR = 3;
    uint256 internal constant PRIMARY_COLOR_OFFSET = 44;
    uint256 internal constant PRIMARY_COLOR_BITS = 6;
    uint256 internal constant PRIMARY_COLOR_VALUE_COUNT = 48;
    // gene 4: secondaryColor
    uint256 internal constant SECONDARY_COLOR = 4;
    uint256 internal constant SECONDARY_COLOR_OFFSET = 68;
    uint256 internal constant SECONDARY_COLOR_BITS = 6;
    uint256 internal constant SECONDARY_COLOR_VALUE_COUNT = 40;
    // gene 5: eyeShape
    uint256 internal constant EYE_SHAPE = 5;
    uint256 internal constant EYE_SHAPE_OFFSET = 92;
    uint256 internal constant EYE_SHAPE_BITS = 4;
    uint256 internal constant EYE_SHAPE_VALUE_COUNT = 4;
    // gene 6: eyeColor
    uint256 internal constant EYE_COLOR = 6;
    uint256 internal constant EYE_COLOR_OFFSET = 108;
    uint256 internal constant EYE_COLOR_BITS = 5;
    uint256 internal constant EYE_COLOR_VALUE_COUNT = 16;
    // gene 7: temperament
    uint256 internal constant TEMPERAMENT = 7;
    uint256 internal constant TEMPERAMENT_OFFSET = 128;
    uint256 internal constant TEMPERAMENT_BITS = 4;
    uint256 internal constant TEMPERAMENT_VALUE_COUNT = 6;
    // gene 8: specialTrait
    uint256 internal constant SPECIAL_TRAIT = 8;
    uint256 internal constant SPECIAL_TRAIT_OFFSET = 144;
    uint256 internal constant SPECIAL_TRAIT_BITS = 4;
    uint256 internal constant SPECIAL_TRAIT_VALUE_COUNT = 7;
    // gene 9: speechStyle
    uint256 internal constant SPEECH_STYLE = 9;
    uint256 internal constant SPEECH_STYLE_OFFSET = 160;
    uint256 internal constant SPEECH_STYLE_BITS = 3;
    uint256 internal constant SPEECH_STYLE_VALUE_COUNT = 4;
    // gene 10: interest
    uint256 internal constant INTEREST = 10;
    uint256 internal constant INTEREST_OFFSET = 172;
    uint256 internal constant INTEREST_BITS = 3;
    uint256 internal constant INTEREST_VALUE_COUNT = 5;
    // gene 11: strengthAgility
    uint256 internal constant STRENGTH_AGILITY = 11;
    uint256 internal constant STRENGTH_AGILITY_OFFSET = 184;
    uint256 internal constant STRENGTH_AGILITY_BITS = 5;
    uint256 internal constant STRENGTH_AGILITY_VALUE_COUNT = 25;
    // gene 12: witCharisma
    uint256 internal constant WIT_CHARISMA = 12;
    uint256 internal constant WIT_CHARISMA_OFFSET = 204;
    uint256 internal constant WIT_CHARISMA_BITS = 5;
    uint256 internal constant WIT_CHARISMA_VALUE_COUNT = 25;
    // gene 13: hiddenTalent
    uint256 internal constant HIDDEN_TALENT = 13;
    uint256 internal constant HIDDEN_TALENT_OFFSET = 224;
    uint256 internal constant HIDDEN_TALENT_BITS = 3;
    uint256 internal constant HIDDEN_TALENT_VALUE_COUNT = 4;

    // element value indices
    uint256 internal constant ELEMENT_FIRE = 0;
    uint256 internal constant ELEMENT_WATER = 1;
    uint256 internal constant ELEMENT_EARTH = 2;
    uint256 internal constant ELEMENT_AIR = 3;
    uint256 internal constant ELEMENT_LIGHT = 4;
    uint256 internal constant ELEMENT_SHADOW = 5;
    uint256 internal constant ELEMENT_STORM = 6;
    uint256 internal constant ELEMENT_RAINBOW = 7;
    uint256 internal constant ELEMENT_OBSIDIAN = 8;

    // Per-gene tables, one byte per gene (gene g at bits 8g..8g+7).
    uint256 internal constant OFFSETS = 0xe0ccb8aca090806c5c442c1c0c00;
    uint256 internal constant BITS = 0x305050303040405040606040403;
    uint256 internal constant VALUE_COUNTS = 0x419190504070610042830060901;

    function offset(uint256 gene) internal pure returns (uint256) {
        return (OFFSETS >> (gene << 3)) & 0xff;
    }

    function bits(uint256 gene) internal pure returns (uint256) {
        return (BITS >> (gene << 3)) & 0xff;
    }

    function valueCount(uint256 gene) internal pure returns (uint256) {
        return (VALUE_COUNTS >> (gene << 3)) & 0xff;
    }

    /// @notice Mutation for the unordered pair {x, y} of values of `gene`.
    /// @return found Whether the pair mutates; result The mutated value; probabilityBps Its odds.
    function mutation(uint256 gene, uint256 x, uint256 y)
        internal
        pure
        returns (bool found, uint256 result, uint256 probabilityBps)
    {
        if (x > y) (x, y) = (y, x);
        if (gene == ELEMENT) {
            // fire + air -> storm
            if (x == 0 && y == 3) return (true, 6, 1200);
            // water + light -> rainbow
            if (x == 1 && y == 4) return (true, 7, 1200);
            // light + shadow -> obsidian
            if (x == 4 && y == 5) return (true, 8, 1200);
        }
        return (false, 0, 0);
    }
}
