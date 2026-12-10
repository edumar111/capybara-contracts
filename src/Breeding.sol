// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {VRFConsumerBaseV2Plus} from "@chainlink/contracts/src/v0.8/vrf/dev/VRFConsumerBaseV2Plus.sol";
import {VRFV2PlusClient} from "@chainlink/contracts/src/v0.8/vrf/dev/libraries/VRFV2PlusClient.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {CreatureNFT} from "./CreatureNFT.sol";
import {IGeneScience} from "./interfaces/IGeneScience.sol";

/// @title Breeding
/// @notice Pairs two capybaras of the same owner and mints the egg with Chainlink VRF randomness.
/// @dev The creature's stage lives off chain, so the backend signs an EIP-712 attestation that both
///      parents are adults. Nonces are unordered and single-use per owner.
///      `owner()` (Chainlink's two-step ConfirmedOwner) runs operations; AccessControl only manages
///      ATTESTER_ROLE. The egg goes to whoever requested it, even if a parent changed hands meanwhile.
contract Breeding is VRFConsumerBaseV2Plus, AccessControl, Pausable, EIP712 {
    struct Attestation {
        address owner;
        uint256 matronId;
        uint256 sireId;
        uint256 nonce;
        uint256 deadline;
    }

    struct VrfConfig {
        uint256 subscriptionId;
        bytes32 keyHash;
        uint32 callbackGasLimit;
        uint16 requestConfirmations;
        uint32 numWords;
        bool nativePayment;
    }

    struct BreedingRequest {
        address owner;
        uint32 matronId;
        uint32 sireId;
        uint32 requestedAt;
    }

    bytes32 public constant ATTESTER_ROLE = keccak256("ATTESTER_ROLE");
    bytes32 public constant ATTESTATION_TYPEHASH =
        keccak256("BreedingAttestation(address owner,uint256 matronId,uint256 sireId,uint256 nonce,uint256 deadline)");

    uint8 public constant MAX_BREEDS = 7;
    uint256 public constant BASE_COOLDOWN = 1 days;
    uint256 public constant MAX_COOLDOWN = 7 days;
    uint256 public constant REQUEST_TIMEOUT = 1 days;
    uint256 private constant GENOME_VERSION = 1;

    CreatureNFT public immutable nft;
    IGeneScience public geneScience;
    VrfConfig public vrfConfig;

    mapping(uint256 requestId => BreedingRequest) public requests;
    mapping(uint256 tokenId => bool) public isPending;
    mapping(address owner => mapping(uint256 nonce => bool)) public usedNonces;

    event BreedingRequested(uint256 indexed requestId, address indexed owner, uint256 matronId, uint256 sireId);
    event EggLaid(uint256 indexed requestId, uint256 indexed childId, address indexed owner);
    /// @notice No egg this time. Parents are unlocked; cooldown and breed count stay spent.
    event BreedingFailed(uint256 indexed requestId, bytes reason);
    event BreedingCancelled(uint256 indexed requestId);
    event GeneScienceUpdated(address indexed previous, address indexed current);
    event VrfConfigUpdated(VrfConfig config);

    error SameCreature();
    error NotCreatureOwner(uint256 tokenId);
    error ParentChild();
    error Siblings();
    error InCooldown(uint256 tokenId, uint64 cooldownEnd);
    error MaxBreedsReached(uint256 tokenId);
    error AlreadyPending(uint256 tokenId);
    error AttestationExpired();
    error AttestationMismatch();
    error NonceUsed();
    error InvalidAttester();
    error UnknownRequest(uint256 requestId);
    error CannotCancel(uint256 requestId);
    error InvalidGeneScience();
    error InvalidVrfConfig();

    /// @param vrfCoordinator Chainlink VRF v2.5 coordinator.
    /// @param nft_ The capybara collection; this contract needs its BREEDER_ROLE.
    /// @param geneScience_ Inheritance rules; must follow GENOME_VERSION.
    /// @param config VRF subscription, key hash and callback settings.
    /// @param admin Admin of ATTESTER_ROLE. Contract ownership goes to the deployer.
    constructor(
        address vrfCoordinator,
        CreatureNFT nft_,
        IGeneScience geneScience_,
        VrfConfig memory config,
        address admin
    ) VRFConsumerBaseV2Plus(vrfCoordinator) EIP712("CapybaraBreeding", "1") {
        nft = nft_;
        _setGeneScience(geneScience_);
        _setVrfConfig(config);
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    /// @notice Starts a breeding: locks both parents, starts their cooldown and asks VRF for randomness.
    ///         The egg is minted when Chainlink answers.
    /// @dev Called by the player's smart account, which must own both capybaras.
    /// @param matronId First parent.
    /// @param sireId Second parent; cannot be a parent, child or sibling of the first.
    /// @param att What the backend vouched for: owner, both parents, a nonce and a deadline.
    /// @param signature EIP-712 signature of `att` by an ATTESTER_ROLE key.
    /// @return requestId VRF request id, used to follow the breeding until EggLaid or BreedingFailed.
    function requestBreeding(uint256 matronId, uint256 sireId, Attestation calldata att, bytes calldata signature)
        external
        whenNotPaused
        returns (uint256 requestId)
    {
        if (matronId == sireId) revert SameCreature();
        (address matronOwner, address sireOwner, CreatureNFT.Creature memory m, CreatureNFT.Creature memory s) =
            nft.breedingPair(matronId, sireId);
        if (matronOwner != msg.sender) revert NotCreatureOwner(matronId);
        if (sireOwner != msg.sender) revert NotCreatureOwner(sireId);
        if (isPending[matronId]) revert AlreadyPending(matronId);
        if (isPending[sireId]) revert AlreadyPending(sireId);

        _checkKinship(matronId, sireId, m, s);
        _checkReady(matronId, m);
        _checkReady(sireId, s);
        _useAttestation(matronId, sireId, att, signature);

        // Lock the parents and start the cooldown now, not when VRF answers.
        isPending[matronId] = true;
        isPending[sireId] = true;
        nft.recordBreeding(matronId, sireId, _cooldownEnd(m.breedCount), _cooldownEnd(s.breedCount));

        VrfConfig memory c = vrfConfig;
        requestId = s_vrfCoordinator.requestRandomWords(
            VRFV2PlusClient.RandomWordsRequest({
                keyHash: c.keyHash,
                subId: c.subscriptionId,
                requestConfirmations: c.requestConfirmations,
                callbackGasLimit: c.callbackGasLimit,
                numWords: c.numWords,
                extraArgs: VRFV2PlusClient._argsToBytes(VRFV2PlusClient.ExtraArgsV1({nativePayment: c.nativePayment}))
            })
        );

        requests[requestId] = BreedingRequest({
            owner: msg.sender,
            matronId: SafeCast.toUint32(matronId),
            sireId: SafeCast.toUint32(sireId),
            requestedAt: SafeCast.toUint32(block.timestamp)
        });
        emit BreedingRequested(requestId, msg.sender, matronId, sireId);
    }

    /// @notice Frees the parents of a request VRF never answered (e.g. an empty subscription).
    ///         The contract owner can do it at any time, the player who asked after REQUEST_TIMEOUT.
    ///         Cooldown and breed count are not refunded, and a late answer is ignored.
    /// @param requestId Pending request to drop.
    function cancelRequest(uint256 requestId) external {
        BreedingRequest memory r = requests[requestId];
        if (r.owner == address(0)) revert UnknownRequest(requestId);
        if (msg.sender != owner() && (msg.sender != r.owner || block.timestamp < r.requestedAt + REQUEST_TIMEOUT)) {
            revert CannotCancel(requestId);
        }

        delete requests[requestId];
        isPending[r.matronId] = false;
        isPending[r.sireId] = false;
        emit BreedingCancelled(requestId);
    }

    /// @notice Switches to another version of the inheritance rules.
    /// @param geneScience_ New implementation; must be a contract with the same spec version.
    function setGeneScience(IGeneScience geneScience_) external onlyOwner {
        _setGeneScience(geneScience_);
    }

    /// @notice Updates the Chainlink subscription and request settings.
    /// @param config New settings; numWords and callbackGasLimit cannot be zero.
    function setVrfConfig(VrfConfig calldata config) external onlyOwner {
        _setVrfConfig(config);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice EIP-712 digest the backend signs for an attestation.
    /// @param att Attestation to hash.
    /// @return The typed-data hash, bound to this contract and chain.
    function attestationDigest(Attestation calldata att) public view returns (bytes32) {
        return _hashTypedDataV4(
            keccak256(abi.encode(ATTESTATION_TYPEHASH, att.owner, att.matronId, att.sireId, att.nonce, att.deadline))
        );
    }

    /// @notice Cooldown after a breeding: 1, 2, 4, then 7 days for every later breed.
    /// @param breedCount Breeds the capybara had before this one.
    /// @return Cooldown in seconds.
    function cooldownFor(uint8 breedCount) public pure returns (uint256) {
        if (breedCount >= 3) return MAX_COOLDOWN;
        return BASE_COOLDOWN << breedCount;
    }

    /// @notice Chainlink callback: mixes the parents' genes and mints the egg to the requester.
    /// @dev A reverted callback is never retried, so every failure ends in BreedingFailed instead.
    /// @param requestId Request being answered; unknown or cancelled ids are ignored.
    /// @param randomWords VRF output; the first word seeds the gene mix.
    function fulfillRandomWords(uint256 requestId, uint256[] calldata randomWords) internal override {
        BreedingRequest memory r = requests[requestId];
        if (r.owner == address(0)) return; // cancelled

        delete requests[requestId];
        isPending[r.matronId] = false;
        isPending[r.sireId] = false;

        (,, CreatureNFT.Creature memory m, CreatureNFT.Creature memory s) = nft.breedingPair(r.matronId, r.sireId);

        uint256 childGenome;
        try geneScience.mixGenes(m.genome, s.genome, randomWords[0]) returns (uint256 g) {
            childGenome = g;
        } catch (bytes memory reason) {
            emit BreedingFailed(requestId, reason);
            return;
        }

        if (childGenome >> 248 != GENOME_VERSION) {
            emit BreedingFailed(
                requestId, abi.encodeWithSelector(CreatureNFT.InvalidGenomeVersion.selector, childGenome)
            );
            return;
        }

        uint16 generation = _childGeneration(m.generation, s.generation);
        try nft.mintChild(r.owner, childGenome, r.matronId, r.sireId, generation) returns (uint256 childId) {
            emit EggLaid(requestId, childId, r.owner);
        } catch (bytes memory reason) {
            emit BreedingFailed(requestId, reason);
        }
    }

    /// @dev Checks the attestation matches this call, is fresh and signed by an attester, then burns its nonce.
    function _useAttestation(uint256 matronId, uint256 sireId, Attestation calldata att, bytes calldata signature)
        private
    {
        if (att.owner != msg.sender || att.matronId != matronId || att.sireId != sireId) revert AttestationMismatch();
        if (block.timestamp > att.deadline) revert AttestationExpired();
        if (usedNonces[msg.sender][att.nonce]) revert NonceUsed();

        (address signer, ECDSA.RecoverError err,) = ECDSA.tryRecover(attestationDigest(att), signature);
        if (err != ECDSA.RecoverError.NoError || !hasRole(ATTESTER_ROLE, signer)) revert InvalidAttester();

        usedNonces[msg.sender][att.nonce] = true;
    }

    function _setGeneScience(IGeneScience geneScience_) private {
        if (address(geneScience_).code.length == 0 || geneScience_.specVersion() != GENOME_VERSION) {
            revert InvalidGeneScience();
        }
        emit GeneScienceUpdated(address(geneScience), address(geneScience_));
        geneScience = geneScience_;
    }

    function _setVrfConfig(VrfConfig memory config) private {
        if (config.numWords == 0 || config.callbackGasLimit == 0) revert InvalidVrfConfig();
        vrfConfig = config;
        emit VrfConfigUpdated(config);
    }

    function _checkReady(uint256 tokenId, CreatureNFT.Creature memory c) private view {
        if (c.breedCount >= MAX_BREEDS) revert MaxBreedsReached(tokenId);
        if (block.timestamp < c.cooldownEnd) revert InCooldown(tokenId, c.cooldownEnd);
    }

    function _cooldownEnd(uint8 breedCount) private view returns (uint64) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint64(block.timestamp + cooldownFor(breedCount));
    }

    /// @dev Rejects parent-child and sibling pairs (sharing at least one parent).
    function _checkKinship(
        uint256 matronId,
        uint256 sireId,
        CreatureNFT.Creature memory m,
        CreatureNFT.Creature memory s
    ) private pure {
        if (m.matronId == sireId || m.sireId == sireId || s.matronId == matronId || s.sireId == matronId) {
            revert ParentChild();
        }
        // Genesis parents are 0, so two genesis are never siblings.
        if (m.matronId != 0 && (m.matronId == s.matronId || m.matronId == s.sireId)) revert Siblings();
        if (m.sireId != 0 && (m.sireId == s.matronId || m.sireId == s.sireId)) revert Siblings();
    }

    /// @dev One more than the older parent, capped so the callback can never revert on overflow.
    function _childGeneration(uint16 a, uint16 b) private pure returns (uint16) {
        uint16 older = a > b ? a : b;
        return older == type(uint16).max ? older : older + 1;
    }
}
