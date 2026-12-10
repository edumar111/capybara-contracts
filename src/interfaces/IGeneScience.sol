// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice Breeding rules behind an interface, so Breeding can switch to a new version.
interface IGeneScience {
    /// @notice Child genome from two parents and a random seed.
    /// @param genomeA First parent's genome.
    /// @param genomeB Second parent's genome.
    /// @param seed Randomness, from Chainlink VRF.
    /// @return The child's packed genome.
    function mixGenes(uint256 genomeA, uint256 genomeB, uint256 seed) external pure returns (uint256);

    /// @notice Spec version in bits 248-255 of every genome this implementation accepts.
    function specVersion() external pure returns (uint8);
}
