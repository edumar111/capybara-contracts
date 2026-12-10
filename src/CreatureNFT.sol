// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC2981} from "@openzeppelin/contracts/token/common/ERC2981.sol";
import {
    AccessControlDefaultAdminRules
} from "@openzeppelin/contracts/access/extensions/AccessControlDefaultAdminRules.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IERC4906} from "@openzeppelin/contracts/interfaces/IERC4906.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

/// @title CreatureNFT
/// @notice The capybaras. Stores what breeding needs on chain (genome, parents, cooldown);
///         XP, stage and the diary live off chain, with the diary hash anchored here.
/// @dev The admin role moves in two steps with a delay (AccessControlDefaultAdminRules).
///      Pausing stops the game's writes but never transfers: the tokens belong to the players.
///      Mints use `_mint` because children are minted inside the VRF callback, which must not revert.
contract CreatureNFT is IERC4906, ERC721, ERC2981, AccessControlDefaultAdminRules, Pausable {
    struct Creature {
        uint256 genome;
        uint64 birthTime;
        uint64 cooldownEnd;
        uint32 matronId; // 0 for genesis
        uint32 sireId; // 0 for genesis
        uint16 generation;
        uint8 breedCount;
    }

    bytes32 public constant GENESIS_MINTER_ROLE = keccak256("GENESIS_MINTER_ROLE");
    bytes32 public constant BREEDER_ROLE = keccak256("BREEDER_ROLE");
    bytes32 public constant ANCHOR_ROLE = keccak256("ANCHOR_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    uint256 public constant GENESIS_CAP = 50;
    uint256 public constant GENOME_VERSION = 1;

    uint256 public nextTokenId = 1; // 0 means "no parent"
    uint256 public genesisMinted;
    string private _baseTokenURI;

    mapping(uint256 tokenId => Creature) private _creatures;
    mapping(uint256 tokenId => bytes32) public diaryHash;

    event GenesisMinted(uint256 indexed tokenId, address indexed to, uint256 genome);
    event ChildMinted(
        uint256 indexed tokenId, address indexed to, uint256 matronId, uint256 sireId, uint16 generation, uint256 genome
    );
    event BreedingRecorded(uint256 indexed tokenId, uint8 breedCount, uint64 cooldownEnd);
    event DiaryAnchored(uint256 indexed tokenId, bytes32 hash);
    event BaseURIUpdated(string baseURI);

    error GenesisCapReached();
    error InvalidGenomeVersion(uint256 genome);

    /// @param admin Single admin of the collection; also gets PAUSER_ROLE.
    /// @param adminTransferDelay Seconds a new admin must wait before accepting the role.
    /// @param baseURI_ Prefix of every tokenURI, e.g. "https://api.example.com/metadata/".
    constructor(address admin, uint48 adminTransferDelay, string memory baseURI_)
        ERC721("Capybara", "CAPY")
        AccessControlDefaultAdminRules(adminTransferDelay, admin)
    {
        _grantRole(PAUSER_ROLE, admin);
        _baseTokenURI = baseURI_;
    }

    /// @notice Mints one of the 50 generation-0 capybaras.
    /// @param to Receiver, usually the genesis vault.
    /// @param genome Packed genome; its top byte must be GENOME_VERSION.
    /// @return tokenId Id of the new capybara.
    function mintGenesis(address to, uint256 genome)
        external
        onlyRole(GENESIS_MINTER_ROLE)
        whenNotPaused
        returns (uint256 tokenId)
    {
        if (genesisMinted >= GENESIS_CAP) revert GenesisCapReached();
        unchecked {
            ++genesisMinted;
        }
        tokenId = _mintCreature(to, genome, 0, 0, 0);
        emit GenesisMinted(tokenId, to, genome);
    }

    /// @notice Mints the egg of a breeding. Only Breeding calls it, after checking kinship and cooldown.
    /// @param to Owner of the egg (the account that requested the breeding).
    /// @param genome Child genome returned by GeneScience.
    /// @param matronId First parent.
    /// @param sireId Second parent.
    /// @param generation One more than the older parent's generation.
    /// @return tokenId Id of the egg.
    function mintChild(address to, uint256 genome, uint256 matronId, uint256 sireId, uint16 generation)
        external
        onlyRole(BREEDER_ROLE)
        whenNotPaused
        returns (uint256 tokenId)
    {
        tokenId = _mintCreature(to, genome, SafeCast.toUint32(matronId), SafeCast.toUint32(sireId), generation);
        emit ChildMinted(tokenId, to, matronId, sireId, generation, genome);
    }

    /// @notice Counts one more breed for both parents and starts their cooldowns. Called by Breeding.
    /// @dev Also emits MetadataUpdate, so marketplaces see the change before a pending sale settles.
    /// @param matronId First parent.
    /// @param sireId Second parent.
    /// @param matronCooldownEnd Timestamp until which the first parent cannot breed again.
    /// @param sireCooldownEnd Timestamp until which the second parent cannot breed again.
    function recordBreeding(uint256 matronId, uint256 sireId, uint64 matronCooldownEnd, uint64 sireCooldownEnd)
        external
        onlyRole(BREEDER_ROLE)
        whenNotPaused
    {
        _recordBreeding(matronId, matronCooldownEnd);
        _recordBreeding(sireId, sireCooldownEnd);
    }

    /// @notice Anchors the hash of the capybara's off-chain diary, so anyone can check it was not rewritten.
    /// @param tokenId Capybara whose diary changed.
    /// @param hash keccak256 of the canonical diary JSON.
    function anchorDiary(uint256 tokenId, bytes32 hash) external onlyRole(ANCHOR_ROLE) whenNotPaused {
        _requireOwned(tokenId);
        diaryHash[tokenId] = hash;
        emit DiaryAnchored(tokenId, hash);
        emit MetadataUpdate(tokenId);
    }

    /// @notice Tells marketplaces to refresh the metadata (ERC-4906), e.g. after an evolution.
    /// @param tokenId Capybara whose metadata changed.
    function emitMetadataUpdate(uint256 tokenId) external onlyRole(ANCHOR_ROLE) whenNotPaused {
        _requireOwned(tokenId);
        emit MetadataUpdate(tokenId);
    }

    /// @notice Stops mints, breeding and anchors. A VRF callback that lands meanwhile ends in BreedingFailed.
    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(PAUSER_ROLE) {
        _unpause();
    }

    /// @notice Changes the metadata server for every token and asks marketplaces to refresh them all.
    /// @param baseURI_ New tokenURI prefix.
    function setBaseURI(string calldata baseURI_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _baseTokenURI = baseURI_;
        emit BaseURIUpdated(baseURI_);
        emit BatchMetadataUpdate(1, type(uint256).max);
    }

    /// @notice Sets the ERC-2981 royalty for secondary sales.
    /// @param receiver Address that collects the royalty.
    /// @param feeNumerator Royalty in basis points (500 = 5%).
    function setDefaultRoyalty(address receiver, uint96 feeNumerator) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setDefaultRoyalty(receiver, feeNumerator);
    }

    function deleteDefaultRoyalty() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _deleteDefaultRoyalty();
    }

    /// @notice Owners and on-chain data of two capybaras in one call, for Breeding.
    /// @param matronId First parent; reverts if it does not exist.
    /// @param sireId Second parent; reverts if it does not exist.
    function breedingPair(uint256 matronId, uint256 sireId)
        external
        view
        returns (address matronOwner, address sireOwner, Creature memory matron, Creature memory sire)
    {
        matronOwner = _requireOwned(matronId);
        sireOwner = _requireOwned(sireId);
        matron = _creatures[matronId];
        sire = _creatures[sireId];
    }

    /// @notice Everything stored on chain about a capybara.
    /// @param tokenId Capybara to read; reverts if it does not exist.
    function getCreature(uint256 tokenId) external view returns (Creature memory) {
        _requireOwned(tokenId);
        return _creatures[tokenId];
    }

    /// @param tokenId Capybara to read; reverts if it does not exist.
    /// @return The packed genome.
    function genomeOf(uint256 tokenId) external view returns (uint256) {
        _requireOwned(tokenId);
        return _creatures[tokenId].genome;
    }

    /// @dev There is no burn, so every minted id is still alive.
    function totalSupply() external view returns (uint256) {
        return nextTokenId - 1;
    }

    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(IERC165, ERC721, ERC2981, AccessControlDefaultAdminRules)
        returns (bool)
    {
        return interfaceId == bytes4(0x49064906) || super.supportsInterface(interfaceId);
    }

    function _baseURI() internal view override returns (string memory) {
        return _baseTokenURI;
    }

    /// @dev Shared by both mints: checks the genome version, stores the creature and mints the token.
    function _mintCreature(address to, uint256 genome, uint32 matronId, uint32 sireId, uint16 generation)
        private
        returns (uint256 tokenId)
    {
        if (genome >> 248 != GENOME_VERSION) revert InvalidGenomeVersion(genome);

        tokenId = nextTokenId;
        unchecked {
            nextTokenId = tokenId + 1;
        }

        _creatures[tokenId] = Creature({
            genome: genome,
            // forge-lint: disable-next-line(unsafe-typecast)
            birthTime: uint64(block.timestamp),
            cooldownEnd: 0,
            matronId: matronId,
            sireId: sireId,
            generation: generation,
            breedCount: 0
        });

        // forge-lint: disable-next-line(unsafe-oz-erc721-mint)
        _mint(to, tokenId);
    }

    function _recordBreeding(uint256 tokenId, uint64 cooldownEnd) private {
        _requireOwned(tokenId);
        Creature storage c = _creatures[tokenId];
        uint8 breedCount = c.breedCount + 1;
        c.breedCount = breedCount;
        c.cooldownEnd = cooldownEnd;
        emit BreedingRecorded(tokenId, breedCount, cooldownEnd);
        emit MetadataUpdate(tokenId);
    }
}
