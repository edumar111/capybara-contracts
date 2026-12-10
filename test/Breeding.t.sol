// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {VRFConsumerBaseV2Plus} from "@chainlink/contracts/src/v0.8/vrf/dev/VRFConsumerBaseV2Plus.sol";
import {CreatureNFT} from "../src/CreatureNFT.sol";
import {Breeding} from "../src/Breeding.sol";
import {IGeneScience} from "../src/interfaces/IGeneScience.sol";
import {
    MockGeneScience,
    BadVersionGeneScience,
    RevertingGeneScience,
    WrongSpecGeneScience
} from "./mocks/MockGeneScience.sol";
import {BreedingBase} from "./BreedingBase.sol";

contract BreedingTest is BreedingBase {
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    uint256 internal a;
    uint256 internal b;

    function setUp() public {
        _deployGame();
        a = _mintGenesis(alice);
        b = _mintGenesis(alice);
    }

    // ------------------------------------------------------------------ happy path

    function test_requestAndFulfill_mintsEgg() public {
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, a, b);
        vm.expectEmit(false, true, false, true, address(breeding));
        emit Breeding.BreedingRequested(0, alice, a, b);
        vm.prank(alice);
        uint256 requestId = breeding.requestBreeding(a, b, att, sig);

        assertTrue(breeding.isPending(a));
        assertTrue(breeding.isPending(b));
        CreatureNFT.Creature memory m = nft.getCreature(a);
        assertEq(m.breedCount, 1);
        assertEq(m.cooldownEnd, block.timestamp + 1 days);
        assertEq(nft.getCreature(b).breedCount, 1);

        vm.expectEmit(true, true, true, true, address(breeding));
        emit Breeding.EggLaid(requestId, 3, alice);
        uint256 child = _fulfill(requestId);

        assertEq(child, 3);
        assertEq(nft.ownerOf(child), alice);
        CreatureNFT.Creature memory c = nft.getCreature(child);
        assertEq(c.matronId, a);
        assertEq(c.sireId, b);
        assertEq(c.generation, 1);
        assertEq(c.breedCount, 0);
        assertEq(c.birthTime, block.timestamp);
        uint256 seed = uint256(keccak256(abi.encode(requestId, 0))); // mock coordinator's word
        assertEq(c.genome, gene.mixGenes(nft.genomeOf(a), nft.genomeOf(b), seed));
        assertFalse(breeding.isPending(a));
        assertFalse(breeding.isPending(b));
    }

    function test_generationIsMaxPlusOne() public {
        uint256 c1 = _breed(alice, a, b); // gen 1
        uint256 d = _mintGenesis(alice);
        uint256 c2 = _breed(alice, c1, d); // gen 2
        assertEq(nft.getCreature(c2).generation, 2);
        uint256 e = _mintGenesis(alice);
        uint256 f = _mintGenesis(alice);
        uint256 c3 = _breed(alice, e, f); // gen 1
        uint256 c4 = _breed(alice, c3, c2); // max(1,2)+1
        assertEq(nft.getCreature(c4).generation, 3);
    }

    function test_cooldownSchedule_and_maxBreeds() public {
        uint256[8] memory expected = [uint256(1 days), 2 days, 4 days, 7 days, 7 days, 7 days, 7 days, 0];
        for (uint256 i; i < 7; ++i) {
            _breed(alice, a, b);
            CreatureNFT.Creature memory m = nft.getCreature(a);
            assertEq(m.breedCount, i + 1);
            assertEq(m.cooldownEnd, block.timestamp + expected[i]);
            vm.warp(m.cooldownEnd);
        }
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, a, b);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Breeding.MaxBreedsReached.selector, a));
        breeding.requestBreeding(a, b, att, sig);
    }

    function test_cooldownFor() public view {
        assertEq(breeding.cooldownFor(0), 1 days);
        assertEq(breeding.cooldownFor(1), 2 days);
        assertEq(breeding.cooldownFor(2), 4 days);
        assertEq(breeding.cooldownFor(3), 7 days);
        assertEq(breeding.cooldownFor(6), 7 days);
    }

    // ------------------------------------------------------------------ rule violations

    function test_revert_sameCreature() public {
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, a, a);
        vm.prank(alice);
        vm.expectRevert(Breeding.SameCreature.selector);
        breeding.requestBreeding(a, a, att, sig);
    }

    function test_revert_notOwner() public {
        uint256 x = _mintGenesis(bob);
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, a, x);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Breeding.NotCreatureOwner.selector, x));
        breeding.requestBreeding(a, x, att, sig);

        (att, sig) = _attestation(bob, a, b);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(Breeding.NotCreatureOwner.selector, a));
        breeding.requestBreeding(a, b, att, sig);
    }

    function test_revert_nonexistentToken() public {
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, a, 99);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 99));
        breeding.requestBreeding(a, 99, att, sig);
    }

    function test_revert_cooldownActive() public {
        _breed(alice, a, b);
        uint256 c = _mintGenesis(alice);
        uint64 end = nft.getCreature(a).cooldownEnd;
        vm.warp(end - 1);
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, c, a);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Breeding.InCooldown.selector, a, end));
        breeding.requestBreeding(c, a, att, sig);

        vm.warp(end);
        (att, sig) = _attestation(alice, c, a);
        vm.prank(alice);
        breeding.requestBreeding(c, a, att, sig);
    }

    function test_revert_parentChild() public {
        uint256 child = _breed(alice, a, b);
        vm.warp(block.timestamp + 7 days);
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, a, child);
        vm.prank(alice);
        vm.expectRevert(Breeding.ParentChild.selector);
        breeding.requestBreeding(a, child, att, sig);

        (att, sig) = _attestation(alice, child, b);
        vm.prank(alice);
        vm.expectRevert(Breeding.ParentChild.selector);
        breeding.requestBreeding(child, b, att, sig);
    }

    function test_revert_fullSiblings() public {
        uint256 c1 = _breed(alice, a, b);
        vm.warp(block.timestamp + 1 days);
        uint256 c2 = _breed(alice, b, a); // roles swapped: still siblings
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, c1, c2);
        vm.prank(alice);
        vm.expectRevert(Breeding.Siblings.selector);
        breeding.requestBreeding(c1, c2, att, sig);
    }

    function test_revert_halfSiblings() public {
        uint256 x = _mintGenesis(alice);
        uint256 y = _mintGenesis(alice);
        uint256 c1 = _breed(alice, a, b);
        uint256 c2 = _breed(alice, x, y);
        vm.warp(block.timestamp + 2 days);
        uint256 h1 = _breed(alice, a, x); // parents a, x
        uint256 h2 = _breed(alice, y, b); // parents y, b
        // h1 and c1 share matron a
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, h1, c1);
        vm.prank(alice);
        vm.expectRevert(Breeding.Siblings.selector);
        breeding.requestBreeding(h1, c1, att, sig);
        // h2 (sire b) and c1 (sire b)
        (att, sig) = _attestation(alice, c1, h2);
        vm.prank(alice);
        vm.expectRevert(Breeding.Siblings.selector);
        breeding.requestBreeding(c1, h2, att, sig);
        // h1 (sire x) and c2 (matron x)
        (att, sig) = _attestation(alice, h1, c2);
        vm.prank(alice);
        vm.expectRevert(Breeding.Siblings.selector);
        breeding.requestBreeding(h1, c2, att, sig);
        // unrelated gen-1 creatures can breed: c1 (a,b) x c2 (x,y)
        _breed(alice, c1, c2);
    }

    function test_revert_pendingLock() public {
        _request(alice, a, b);
        uint256 c = _mintGenesis(alice);
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, c, a);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Breeding.AlreadyPending.selector, a));
        breeding.requestBreeding(c, a, att, sig);
    }

    function test_revert_pendingLock_matron() public {
        _request(alice, a, b);
        uint256 c = _mintGenesis(alice);
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, b, c);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Breeding.AlreadyPending.selector, b));
        breeding.requestBreeding(b, c, att, sig);
    }

    function test_revert_paused() public {
        vm.prank(alice);
        vm.expectRevert(bytes("Only callable by owner"));
        breeding.pause();

        breeding.pause(); // test contract deployed Breeding, so it is the VRF owner
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, a, b);
        vm.prank(alice);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        breeding.requestBreeding(a, b, att, sig);

        breeding.unpause();
        vm.prank(alice);
        breeding.requestBreeding(a, b, att, sig);
    }

    function test_fulfillStillWorksWhilePaused() public {
        uint256 requestId = _request(alice, a, b);
        breeding.pause();
        assertGt(_fulfill(requestId), 0);
    }

    // ------------------------------------------------------------------ attestation

    function test_revert_attestationExpired() public {
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, a, b);
        vm.warp(att.deadline + 1);
        vm.prank(alice);
        vm.expectRevert(Breeding.AttestationExpired.selector);
        breeding.requestBreeding(a, b, att, sig);
    }

    function test_revert_attestationNonceReused() public {
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, a, b);
        vm.prank(alice);
        breeding.requestBreeding(a, b, att, sig);
        assertTrue(breeding.usedNonces(alice, att.nonce));

        uint256 x = _mintGenesis(alice);
        uint256 y = _mintGenesis(alice);
        att.matronId = x;
        att.sireId = y;
        sig = _sign(attesterKey, att);
        vm.prank(alice);
        vm.expectRevert(Breeding.NonceUsed.selector);
        breeding.requestBreeding(x, y, att, sig);
    }

    function test_nonceIsPerOwner() public {
        uint256 x = _mintGenesis(bob);
        uint256 y = _mintGenesis(bob);
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, a, b);
        vm.prank(alice);
        breeding.requestBreeding(a, b, att, sig);
        Breeding.Attestation memory att2 = Breeding.Attestation(bob, x, y, att.nonce, att.deadline);
        bytes memory sig2 = _sign(attesterKey, att2);
        vm.prank(bob);
        breeding.requestBreeding(x, y, att2, sig2);
    }

    function test_revert_attestationWrongSigner() public {
        (Breeding.Attestation memory att,) = _attestation(alice, a, b);
        bytes memory sig = _sign(0xBAD, att);
        vm.prank(alice);
        vm.expectRevert(Breeding.InvalidAttester.selector);
        breeding.requestBreeding(a, b, att, sig);
    }

    function test_revert_attestationMalformedSignature() public {
        (Breeding.Attestation memory att,) = _attestation(alice, a, b);
        vm.prank(alice);
        vm.expectRevert(Breeding.InvalidAttester.selector);
        breeding.requestBreeding(a, b, att, hex"1234");
    }

    function test_revert_attestationRevokedAttester() public {
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, a, b);
        bytes32 role = breeding.ATTESTER_ROLE();
        vm.prank(admin);
        breeding.revokeRole(role, attester);
        vm.prank(alice);
        vm.expectRevert(Breeding.InvalidAttester.selector);
        breeding.requestBreeding(a, b, att, sig);
    }

    function test_revert_attestationMismatch() public {
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, b, a); // swapped order
        vm.prank(alice);
        vm.expectRevert(Breeding.AttestationMismatch.selector);
        breeding.requestBreeding(a, b, att, sig);

        (att, sig) = _attestation(bob, a, b); // issued for another owner
        vm.prank(alice);
        vm.expectRevert(Breeding.AttestationMismatch.selector);
        breeding.requestBreeding(a, b, att, sig);
    }

    function test_revert_tamperedAttestation() public {
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, a, b);
        att.deadline += 1 days;
        vm.prank(alice);
        vm.expectRevert(Breeding.InvalidAttester.selector);
        breeding.requestBreeding(a, b, att, sig);
    }

    function test_onlyAdminGrantsAttester() public {
        bytes32 role = breeding.ATTESTER_ROLE();
        bytes32 adminRole = breeding.DEFAULT_ADMIN_ROLE();
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, alice, adminRole)
        );
        breeding.grantRole(role, alice);
    }

    // ------------------------------------------------------------------ callback edge cases

    function test_transferredParent_eggGoesToRequester() public {
        uint256 requestId = _request(alice, a, b);
        vm.prank(alice);
        nft.transferFrom(alice, bob, a);
        uint256 child = _fulfill(requestId);
        assertEq(nft.ownerOf(child), alice);
        assertFalse(breeding.isPending(a));
    }

    function test_onlyCoordinatorFulfills() public {
        uint256 requestId = _request(alice, a, b);
        uint256[] memory words = new uint256[](1);
        vm.expectRevert(
            abi.encodeWithSelector(
                VRFConsumerBaseV2Plus.OnlyCoordinatorCanFulfill.selector, address(this), address(vrf)
            )
        );
        breeding.rawFulfillRandomWords(requestId, words);
    }

    function test_geneScienceRevert_unlocksParents() public {
        IGeneScience broken = new RevertingGeneScience();
        uint256 requestId = _request(alice, a, b);
        breeding.setGeneScience(broken);
        vm.expectEmit(true, false, false, false, address(breeding));
        emit Breeding.BreedingFailed(requestId, "");
        assertEq(_fulfill(requestId), 0);
        assertFalse(breeding.isPending(a));
        assertFalse(breeding.isPending(b));
        (address owner,,,) = breeding.requests(requestId);
        assertEq(owner, address(0));
    }

    function test_badChildVersion_unlocksParents() public {
        IGeneScience broken = new BadVersionGeneScience();
        uint256 requestId = _request(alice, a, b);
        breeding.setGeneScience(broken);
        vm.expectEmit(true, false, false, false, address(breeding));
        emit Breeding.BreedingFailed(requestId, "");
        assertEq(_fulfill(requestId), 0);
        assertFalse(breeding.isPending(a));
    }

    function test_mintFailure_unlocksParents() public {
        uint256 requestId = _request(alice, a, b);
        bytes32 role = nft.BREEDER_ROLE();
        vm.prank(admin);
        nft.revokeRole(role, address(breeding));
        vm.expectEmit(true, false, false, false, address(breeding));
        emit Breeding.BreedingFailed(requestId, "");
        assertEq(_fulfill(requestId), 0);
        assertFalse(breeding.isPending(b));
    }

    /// An emergency pause of CreatureNFT while VRF is pending must not make the callback revert (Chainlink never
    /// retries it): the mint fails inside Breeding's try/catch, BreedingFailed is emitted and the parents unlock.
    function test_nftPausedWhilePending_failsGracefully() public {
        uint256 requestId = _request(alice, a, b);
        vm.prank(admin);
        nft.pause();
        vm.expectEmit(true, false, false, false, address(breeding));
        emit Breeding.BreedingFailed(requestId, "");
        assertEq(_fulfill(requestId), 0);
        assertFalse(breeding.isPending(a));
        assertFalse(breeding.isPending(b));
    }

    /// While CreatureNFT is paused no new breeding can start (recordBreeding is paused).
    function test_nftPaused_blocksNewRequests() public {
        vm.prank(admin);
        nft.pause();
        (Breeding.Attestation memory att, bytes memory sig) = _attestation(alice, a, b);
        vm.prank(alice);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        breeding.requestBreeding(a, b, att, sig);
    }

    function test_cancelRequest() public {
        uint256 requestId = _request(alice, a, b);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Breeding.CannotCancel.selector, requestId));
        breeding.cancelRequest(requestId);

        vm.expectEmit(true, false, false, false, address(breeding));
        emit Breeding.BreedingCancelled(requestId);
        breeding.cancelRequest(requestId);
        assertFalse(breeding.isPending(a));
        assertEq(nft.getCreature(a).breedCount, 1); // not refunded

        // a late fulfillment is ignored
        assertEq(_fulfill(requestId), 0);

        vm.expectRevert(abi.encodeWithSelector(Breeding.UnknownRequest.selector, requestId));
        breeding.cancelRequest(requestId);
    }

    function test_cancelRequest_byRequesterAfterTimeout() public {
        uint256 requestId = _request(alice, a, b);
        address stranger = makeAddr("stranger");

        vm.warp(block.timestamp + breeding.REQUEST_TIMEOUT() - 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Breeding.CannotCancel.selector, requestId));
        breeding.cancelRequest(requestId);

        vm.warp(block.timestamp + 1);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Breeding.CannotCancel.selector, requestId));
        breeding.cancelRequest(requestId);

        vm.prank(alice);
        breeding.cancelRequest(requestId);
        assertFalse(breeding.isPending(a));
        assertFalse(breeding.isPending(b));
        assertEq(_fulfill(requestId), 0);
    }

    function test_childGeneration_isCappedAtMax() public {
        uint16 max = type(uint16).max;
        vm.startPrank(admin);
        nft.grantRole(nft.BREEDER_ROLE(), address(this));
        vm.stopPrank();
        uint256 x = nft.mintChild(alice, _genome(1000), 1000, 1001, max);
        uint256 y = nft.mintChild(alice, _genome(1001), 1002, 1003, max);

        uint256 child = _breed(alice, x, y);
        assertEq(nft.getCreature(child).generation, max);
    }

    function test_request_storesTimestamp() public {
        uint256 requestId = _request(alice, a, b);
        (address owner, uint32 matronId, uint32 sireId, uint32 requestedAt) = breeding.requests(requestId);
        assertEq(owner, alice);
        assertEq(matronId, a);
        assertEq(sireId, b);
        assertEq(requestedAt, block.timestamp);
    }

    // ------------------------------------------------------------------ admin

    function test_setGeneScience() public {
        IGeneScience next = new MockGeneScience();
        vm.expectEmit(true, true, false, false, address(breeding));
        emit Breeding.GeneScienceUpdated(address(gene), address(next));
        breeding.setGeneScience(next);
        assertEq(address(breeding.geneScience()), address(next));

        IGeneScience wrongSpec = new WrongSpecGeneScience();
        IGeneScience eoa = IGeneScience(makeAddr("eoa"));
        vm.expectRevert(Breeding.InvalidGeneScience.selector);
        breeding.setGeneScience(wrongSpec);
        vm.expectRevert(Breeding.InvalidGeneScience.selector);
        breeding.setGeneScience(eoa);

        vm.prank(alice);
        vm.expectRevert(bytes("Only callable by owner"));
        breeding.setGeneScience(next);
    }

    function test_setVrfConfig() public {
        Breeding.VrfConfig memory c = Breeding.VrfConfig(subId, bytes32(uint256(7)), 300_000, 5, 2, false);
        breeding.setVrfConfig(c);
        (uint256 s, bytes32 k, uint32 gasLimit, uint16 conf, uint32 n, bool native) = breeding.vrfConfig();
        assertEq(s, subId);
        assertEq(k, bytes32(uint256(7)));
        assertEq(gasLimit, 300_000);
        assertEq(conf, 5);
        assertEq(n, 2);
        assertFalse(native);
        // numWords > 1 still works; only word 0 is used
        assertGt(_breed(alice, a, b), 0);

        c.numWords = 0;
        vm.expectRevert(Breeding.InvalidVrfConfig.selector);
        breeding.setVrfConfig(c);

        vm.prank(alice);
        vm.expectRevert(bytes("Only callable by owner"));
        breeding.setVrfConfig(c);
    }

    function test_onlyOwnerCanSetBreedingDataOnNft() public {
        bytes32 role = nft.BREEDER_ROLE();
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, alice, role));
        nft.recordBreeding(a, b, 0, 0);
    }
}
