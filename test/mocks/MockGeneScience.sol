// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IGeneScience} from "../../src/interfaces/IGeneScience.sol";

/// @notice Deterministic stand-in for GeneScience: hash of the inputs with version byte 1 in bits 248-255.
contract MockGeneScience is IGeneScience {
    function mixGenes(uint256 genomeA, uint256 genomeB, uint256 seed) external pure returns (uint256) {
        return (uint256(keccak256(abi.encode(genomeA, genomeB, seed))) >> 8) | (uint256(1) << 248);
    }

    function specVersion() external pure returns (uint8) {
        return 1;
    }
}

/// @notice Returns a genome with the wrong version byte.
contract BadVersionGeneScience is IGeneScience {
    function mixGenes(uint256, uint256, uint256) external pure returns (uint256) {
        return uint256(2) << 248;
    }

    function specVersion() external pure returns (uint8) {
        return 1;
    }
}

/// @notice Always reverts in mixGenes.
contract RevertingGeneScience is IGeneScience {
    function mixGenes(uint256, uint256, uint256) external pure returns (uint256) {
        revert("boom");
    }

    function specVersion() external pure returns (uint8) {
        return 1;
    }
}

/// @notice Declares an unsupported spec version.
contract WrongSpecGeneScience is IGeneScience {
    function mixGenes(uint256, uint256, uint256) external pure returns (uint256) {
        return 0;
    }

    function specVersion() external pure returns (uint8) {
        return 2;
    }
}
