// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {VRFCoordinatorV2_5Mock} from "@chainlink/contracts/src/v0.8/vrf/mocks/VRFCoordinatorV2_5Mock.sol";
import {CreatureNFT} from "../src/CreatureNFT.sol";
import {Breeding} from "../src/Breeding.sol";
import {IGeneScience} from "../src/interfaces/IGeneScience.sol";
import {MockGeneScience} from "./mocks/MockGeneScience.sol";

/// @notice Shared deployment: CreatureNFT + Breeding + mock VRF coordinator + mock gene science.
abstract contract BreedingBase is Test {
    VRFCoordinatorV2_5Mock internal vrf;
    CreatureNFT internal nft;
    Breeding internal breeding;
    IGeneScience internal gene;
    uint256 internal subId;

    address internal admin = makeAddr("admin");
    address internal minter = makeAddr("minter");
    address internal anchor = makeAddr("anchor");
    uint256 internal attesterKey = 0xA77E57;
    address internal attester;

    bytes32 internal constant KEY_HASH = keccak256("keyHash");
    uint256 internal nextNonce = 1;

    function _deployGame() internal {
        attester = vm.addr(attesterKey);
        vrf = new VRFCoordinatorV2_5Mock(0.1 ether, 1e9, 4e15);
        subId = vrf.createSubscription();
        vrf.fundSubscription(subId, 1000 ether);

        nft = new CreatureNFT(admin, 0, "https://api.capybara.test/metadata/");
        gene = new MockGeneScience();
        breeding = new Breeding(
            address(vrf),
            nft,
            gene,
            Breeding.VrfConfig({
                subscriptionId: subId,
                keyHash: KEY_HASH,
                callbackGasLimit: 500_000,
                requestConfirmations: 3,
                numWords: 1,
                nativePayment: false
            }),
            admin
        );
        vrf.addConsumer(subId, address(breeding));

        vm.startPrank(admin);
        nft.grantRole(nft.GENESIS_MINTER_ROLE(), minter);
        nft.grantRole(nft.BREEDER_ROLE(), address(breeding));
        nft.grantRole(nft.ANCHOR_ROLE(), anchor);
        breeding.grantRole(breeding.ATTESTER_ROLE(), attester);
        vm.stopPrank();
    }

    function _genome(uint256 seed) internal pure returns (uint256) {
        return (uint256(keccak256(abi.encode("genome", seed))) >> 8) | (uint256(1) << 248);
    }

    function _mintGenesis(address to) internal returns (uint256 id) {
        uint256 genome = _genome(nft.nextTokenId());
        vm.prank(minter);
        id = nft.mintGenesis(to, genome);
    }

    function _attestation(address owner, uint256 m, uint256 s)
        internal
        returns (Breeding.Attestation memory att, bytes memory sig)
    {
        att = Breeding.Attestation({
            owner: owner, matronId: m, sireId: s, nonce: nextNonce++, deadline: block.timestamp + 1 hours
        });
        sig = _sign(attesterKey, att);
    }

    function _sign(uint256 key, Breeding.Attestation memory att) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, breeding.attestationDigest(att));
        return abi.encodePacked(r, s, v);
    }

    function _request(address owner, uint256 m, uint256 s) internal returns (uint256 requestId) {
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(owner, m, s);
        vm.prank(owner);
        requestId = breeding.requestBreeding(m, s, att, sig);
    }

    function _fulfill(uint256 requestId) internal returns (uint256 childId) {
        uint256 before = nft.nextTokenId();
        vrf.fulfillRandomWords(requestId, address(breeding));
        childId = nft.nextTokenId() > before ? before : 0;
    }

    function _breed(address owner, uint256 m, uint256 s) internal returns (uint256 childId) {
        childId = _fulfill(_request(owner, m, s));
        require(childId != 0, "no egg");
    }
}
