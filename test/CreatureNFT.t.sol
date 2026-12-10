// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {
    IAccessControlDefaultAdminRules
} from "@openzeppelin/contracts/access/extensions/IAccessControlDefaultAdminRules.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC721Metadata} from "@openzeppelin/contracts/token/ERC721/extensions/IERC721Metadata.sol";
import {IERC2981} from "@openzeppelin/contracts/interfaces/IERC2981.sol";
import {IERC4906} from "@openzeppelin/contracts/interfaces/IERC4906.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {CreatureNFT} from "../src/CreatureNFT.sol";

contract CreatureNFTTest is Test {
    CreatureNFT internal nft;
    address internal admin = makeAddr("admin");
    address internal minter = makeAddr("minter");
    address internal breeder = makeAddr("breeder");
    address internal anchor = makeAddr("anchor");
    address internal alice = makeAddr("alice");

    bytes32 internal genesisRole;
    bytes32 internal breederRole;
    bytes32 internal anchorRole;

    uint256 internal constant G = (uint256(1) << 248) | 0xC0FFEE;
    uint48 internal constant ADMIN_DELAY = 2 days;

    function setUp() public {
        nft = new CreatureNFT(admin, ADMIN_DELAY, "https://api.capybara.test/metadata/");
        genesisRole = nft.GENESIS_MINTER_ROLE();
        breederRole = nft.BREEDER_ROLE();
        anchorRole = nft.ANCHOR_ROLE();
        vm.startPrank(admin);
        nft.grantRole(genesisRole, minter);
        nft.grantRole(breederRole, breeder);
        nft.grantRole(anchorRole, anchor);
        vm.stopPrank();
    }

    function _unauthorized(address who, bytes32 role) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, who, role);
    }

    function _mintGenesis() internal returns (uint256) {
        vm.prank(minter);
        return nft.mintGenesis(alice, G);
    }

    function test_metadata() public view {
        assertEq(nft.name(), "Capybara");
        assertEq(nft.symbol(), "CAPY");
        assertEq(nft.totalSupply(), 0);
    }

    function test_mintGenesis() public {
        vm.warp(1_700_000_000);
        vm.expectEmit(true, true, false, true, address(nft));
        emit CreatureNFT.GenesisMinted(1, alice, G);
        uint256 id = _mintGenesis();
        assertEq(id, 1); // ids start at 1
        assertEq(nft.ownerOf(1), alice);
        assertEq(nft.totalSupply(), 1);
        assertEq(nft.genesisMinted(), 1);
        CreatureNFT.Creature memory c = nft.getCreature(1);
        assertEq(c.genome, G);
        assertEq(c.generation, 0);
        assertEq(c.matronId, 0);
        assertEq(c.sireId, 0);
        assertEq(c.birthTime, 1_700_000_000);
        assertEq(c.breedCount, 0);
        assertEq(c.cooldownEnd, 0);
        assertEq(nft.genomeOf(1), G);
    }

    function test_revert_mintGenesis_missingRole() public {
        vm.prank(alice);
        vm.expectRevert(_unauthorized(alice, genesisRole));
        nft.mintGenesis(alice, G);
        // the breeder cannot mint genesis either
        vm.prank(breeder);
        vm.expectRevert(_unauthorized(breeder, genesisRole));
        nft.mintGenesis(alice, G);
    }

    function test_revert_genesisCap() public {
        vm.startPrank(minter);
        for (uint256 i; i < 50; ++i) {
            nft.mintGenesis(alice, G + i);
        }
        vm.expectRevert(CreatureNFT.GenesisCapReached.selector);
        nft.mintGenesis(alice, G);
        vm.stopPrank();
        assertEq(nft.genesisMinted(), 50);
        // children are not capped
        vm.prank(breeder);
        assertEq(nft.mintChild(alice, G, 1, 2, 1), 51);
    }

    function test_revert_wrongVersionByte() public {
        uint256[4] memory bad = [uint256(0xC0FFEE), uint256(2) << 248, type(uint256).max, (uint256(0x81) << 248)];
        for (uint256 i; i < bad.length; ++i) {
            vm.prank(minter);
            vm.expectRevert(abi.encodeWithSelector(CreatureNFT.InvalidGenomeVersion.selector, bad[i]));
            nft.mintGenesis(alice, bad[i]);
            vm.prank(breeder);
            vm.expectRevert(abi.encodeWithSelector(CreatureNFT.InvalidGenomeVersion.selector, bad[i]));
            nft.mintChild(alice, bad[i], 1, 2, 1);
        }
    }

    function test_mintChild() public {
        _mintGenesis();
        _mintGenesis();
        vm.expectEmit(true, true, false, true, address(nft));
        emit CreatureNFT.ChildMinted(3, alice, 1, 2, 1, G + 7);
        vm.prank(breeder);
        uint256 id = nft.mintChild(alice, G + 7, 1, 2, 1);
        CreatureNFT.Creature memory c = nft.getCreature(id);
        assertEq(c.matronId, 1);
        assertEq(c.sireId, 2);
        assertEq(c.generation, 1);
        assertEq(c.genome, G + 7);
        assertEq(nft.genesisMinted(), 2);
    }

    function test_revert_mintChild_missingRole() public {
        vm.prank(minter);
        vm.expectRevert(_unauthorized(minter, breederRole));
        nft.mintChild(alice, G, 1, 2, 1);
    }

    function test_recordBreeding() public {
        uint256 m = _mintGenesis();
        uint256 s = _mintGenesis();
        vm.expectEmit(true, false, false, true, address(nft));
        emit CreatureNFT.BreedingRecorded(m, 1, 12345);
        vm.expectEmit(false, false, false, true, address(nft));
        emit IERC4906.MetadataUpdate(m);
        vm.expectEmit(true, false, false, true, address(nft));
        emit CreatureNFT.BreedingRecorded(s, 1, 67890);
        vm.expectEmit(false, false, false, true, address(nft));
        emit IERC4906.MetadataUpdate(s);
        vm.prank(breeder);
        nft.recordBreeding(m, s, 12345, 67890);

        vm.prank(breeder);
        nft.recordBreeding(m, s, 22222, 33333);
        CreatureNFT.Creature memory c = nft.getCreature(m);
        assertEq(c.breedCount, 2);
        assertEq(c.cooldownEnd, 22222);
        assertEq(c.genome, G); // untouched
        assertEq(nft.getCreature(s).cooldownEnd, 33333);

        vm.prank(alice);
        vm.expectRevert(_unauthorized(alice, breederRole));
        nft.recordBreeding(m, s, 0, 0);

        vm.prank(breeder);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 9));
        nft.recordBreeding(m, 9, 1, 1);
    }

    function test_breedingPair() public {
        uint256 m = _mintGenesis();
        uint256 s = _mintGenesis();
        address bob = makeAddr("bob");
        vm.prank(alice);
        nft.transferFrom(alice, bob, s);

        (address mOwner, address sOwner, CreatureNFT.Creature memory mc, CreatureNFT.Creature memory sc) =
            nft.breedingPair(m, s);
        assertEq(mOwner, alice);
        assertEq(sOwner, bob);
        assertEq(mc.genome, G);
        assertEq(sc.genome, G);

        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 9));
        nft.breedingPair(m, 9);
    }

    function test_anchorDiary() public {
        uint256 id = _mintGenesis();
        bytes32 h = keccak256("diary v1");
        vm.expectEmit(true, false, false, true, address(nft));
        emit CreatureNFT.DiaryAnchored(id, h);
        vm.expectEmit(false, false, false, true, address(nft));
        emit IERC4906.MetadataUpdate(id);
        vm.prank(anchor);
        nft.anchorDiary(id, h);
        assertEq(nft.diaryHash(id), h);

        vm.prank(alice);
        vm.expectRevert(_unauthorized(alice, anchorRole));
        nft.anchorDiary(id, h);

        vm.prank(anchor);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 9));
        nft.anchorDiary(9, h);
    }

    function test_emitMetadataUpdate() public {
        uint256 id = _mintGenesis();
        vm.expectEmit(false, false, false, true, address(nft));
        emit IERC4906.MetadataUpdate(id);
        vm.prank(anchor);
        nft.emitMetadataUpdate(id);

        vm.prank(alice);
        vm.expectRevert(_unauthorized(alice, anchorRole));
        nft.emitMetadataUpdate(id);
    }

    function test_tokenURI_and_setBaseURI() public {
        uint256 id = _mintGenesis();
        assertEq(nft.tokenURI(id), "https://api.capybara.test/metadata/1");

        vm.expectEmit(false, false, false, true, address(nft));
        emit IERC4906.BatchMetadataUpdate(1, type(uint256).max);
        vm.prank(admin);
        nft.setBaseURI("ipfs://x/");
        assertEq(nft.tokenURI(id), "ipfs://x/1");

        vm.prank(alice);
        vm.expectRevert(_unauthorized(alice, bytes32(0)));
        nft.setBaseURI("nope");

        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 9));
        nft.tokenURI(9);
    }

    function test_royalty() public {
        address treasury = makeAddr("treasury");
        vm.prank(admin);
        nft.setDefaultRoyalty(treasury, 500); // 5%
        (address receiver, uint256 amount) = nft.royaltyInfo(1, 1 ether);
        assertEq(receiver, treasury);
        assertEq(amount, 0.05 ether);

        vm.prank(alice);
        vm.expectRevert(_unauthorized(alice, bytes32(0)));
        nft.setDefaultRoyalty(alice, 500);

        vm.prank(admin);
        nft.deleteDefaultRoyalty();
        (receiver, amount) = nft.royaltyInfo(1, 1 ether);
        assertEq(receiver, address(0));
    }

    function test_supportsInterface() public view {
        assertTrue(nft.supportsInterface(0x49064906)); // ERC-4906
        assertTrue(nft.supportsInterface(type(IERC721).interfaceId));
        assertTrue(nft.supportsInterface(type(IERC721Metadata).interfaceId));
        assertTrue(nft.supportsInterface(type(IERC2981).interfaceId));
        assertTrue(nft.supportsInterface(type(IAccessControl).interfaceId));
        assertTrue(nft.supportsInterface(0x01ffc9a7)); // ERC-165
        assertFalse(nft.supportsInterface(0xffffffff));
    }

    function test_getCreature_nonexistent() public {
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 1));
        nft.getCreature(1);
    }

    function testFuzz_versionCheck(uint256 genome) public {
        vm.prank(minter);
        if (genome >> 248 != 1) {
            vm.expectRevert(abi.encodeWithSelector(CreatureNFT.InvalidGenomeVersion.selector, genome));
        }
        nft.mintGenesis(alice, genome);
    }

    // ------------------------------------------------------------------ AccessControlDefaultAdminRules

    function test_admin_isSingleAndDelayed() public {
        assertEq(nft.defaultAdmin(), admin);
        assertEq(nft.defaultAdminDelay(), ADMIN_DELAY);
        assertTrue(nft.hasRole(nft.PAUSER_ROLE(), admin));

        // The admin role cannot be granted directly (only through the two-step transfer).
        bytes32 adminRole = nft.DEFAULT_ADMIN_ROLE();
        vm.prank(admin);
        vm.expectRevert(IAccessControlDefaultAdminRules.AccessControlEnforcedDefaultAdminRules.selector);
        nft.grantRole(adminRole, alice);
    }

    function test_admin_transferWaitsForDelay() public {
        address newAdmin = makeAddr("newAdmin");
        vm.prank(admin);
        nft.beginDefaultAdminTransfer(newAdmin);
        (address pending, uint48 schedule) = nft.pendingDefaultAdmin();
        assertEq(pending, newAdmin);
        assertEq(schedule, block.timestamp + ADMIN_DELAY);

        // Too early: the new admin must wait the delay.
        vm.prank(newAdmin);
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControlDefaultAdminRules.AccessControlEnforcedDefaultAdminDelay.selector, schedule
            )
        );
        nft.acceptDefaultAdminTransfer();

        // Meanwhile the current admin can cancel (e.g. a mistyped address) or keeps ruling.
        vm.warp(schedule + 1);
        vm.prank(newAdmin);
        nft.acceptDefaultAdminTransfer();
        assertEq(nft.defaultAdmin(), newAdmin);
        assertFalse(nft.hasRole(nft.DEFAULT_ADMIN_ROLE(), admin));
    }

    function test_admin_transferCanBeCancelled() public {
        vm.startPrank(admin);
        nft.beginDefaultAdminTransfer(makeAddr("typo"));
        nft.cancelDefaultAdminTransfer();
        vm.stopPrank();
        (address pending,) = nft.pendingDefaultAdmin();
        assertEq(pending, address(0));
        assertEq(nft.defaultAdmin(), admin);
    }

    // ------------------------------------------------------------------ Pausable

    function test_pause_blocksGameWritesButNotTransfers() public {
        vm.prank(minter);
        uint256 id = nft.mintGenesis(alice, G);

        vm.prank(admin);
        nft.pause();

        vm.prank(minter);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        nft.mintGenesis(alice, G);
        vm.prank(breeder);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        nft.mintChild(alice, G, id, id, 1);
        vm.prank(breeder);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        nft.recordBreeding(id, id, 0, 0);
        vm.prank(anchor);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        nft.anchorDiary(id, keccak256("diary"));
        vm.prank(anchor);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        nft.emitMetadataUpdate(id);

        // Players keep full control of their tokens while paused.
        address bob = makeAddr("bob");
        vm.prank(alice);
        nft.transferFrom(alice, bob, id);
        assertEq(nft.ownerOf(id), bob);

        vm.prank(admin);
        nft.unpause();
        vm.prank(minter);
        nft.mintGenesis(alice, G);
    }

    function test_pause_onlyPauser() public {
        bytes32 pauserRole = nft.PAUSER_ROLE();
        vm.prank(alice);
        vm.expectRevert(_unauthorized(alice, pauserRole));
        nft.pause();
    }
}
