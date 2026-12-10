// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {EntryPoint} from "account-abstraction/core/EntryPoint.sol";
import {IEntryPoint} from "account-abstraction/interfaces/IEntryPoint.sol";
import {SimpleAccount} from "account-abstraction/samples/SimpleAccount.sol";
import {SimpleAccountFactory} from "account-abstraction/samples/SimpleAccountFactory.sol";
import {PackedUserOperation} from "account-abstraction/interfaces/PackedUserOperation.sol";
import {Vm} from "forge-std/Vm.sol";
import {CreatureNFT} from "../../src/CreatureNFT.sol";
import {Breeding} from "../../src/Breeding.sol";
import {GamePaymaster} from "../../src/GamePaymaster.sol";
import {BreedingBase} from "../BreedingBase.sol";
import {UserOpHelper} from "../utils/UserOpHelper.sol";

/// @notice End to end: a player with no ETH breeds two genesis capybaras through a sponsored UserOperation
///         that also deploys their SimpleAccount.
contract SponsoredBreedingTest is BreedingBase, UserOpHelper {
    EntryPoint internal ep;
    SimpleAccountFactory internal factory;
    GamePaymaster internal pm;

    uint256 internal playerKey = 0x91A7E5;
    uint256 internal pmSignerKey = 0xB4C6E9D;
    address internal bundler = makeAddr("bundler");
    address payable internal beneficiary = payable(makeAddr("beneficiary"));
    address internal account;
    uint256 internal matron;
    uint256 internal sire;

    function setUp() public {
        vm.warp(1_700_000_000);
        _deployGame();

        ep = new EntryPoint();
        factory = new SimpleAccountFactory(ep);
        pm = new GamePaymaster(ep, vm.addr(pmSignerKey), 1 ether);
        pm.setAllowedFactory(address(factory), true);
        pm.setAllowedTarget(address(breeding), true);
        pm.setAllowedTarget(address(nft), true);
        pm.deposit{value: 10 ether}();
        pm.addStake{value: 1 ether}(1 days);

        account = factory.getAddress(vm.addr(playerKey), 0);
        assertEq(account.code.length, 0, "account must be counterfactual");
        matron = _mintGenesis(account);
        sire = _mintGenesis(account);
    }

    function _initCode() internal view returns (bytes memory) {
        return
            abi.encodePacked(
                address(factory), abi.encodeCall(SimpleAccountFactory.createAccount, (vm.addr(playerKey), 0))
            );
    }

    function _handle(PackedUserOperation memory op) internal {
        PackedUserOperation[] memory ops = new PackedUserOperation[](1);
        ops[0] = op;
        vm.prank(bundler, bundler);
        ep.handleOps(ops, beneficiary);
    }

    function test_sponsoredBreeding_withAccountDeployment() public {
        (Breeding.Attestation memory att, bytes memory attSig) = _attestation(account, matron, sire);
        bytes memory callData = abi.encodeCall(
            SimpleAccount.execute,
            (address(breeding), 0, abi.encodeCall(Breeding.requestBreeding, (matron, sire, att, attSig)))
        );
        PackedUserOperation memory op = _baseOp(account, ep.getNonce(account, 0), _initCode(), callData);
        _sponsor(op, pm, pmSignerKey, uint48(block.timestamp + 10 minutes), 0);
        _signOp(op, ep, playerKey);

        uint256 depositBefore = ep.balanceOf(address(pm));
        assertEq(account.balance, 0);
        assertEq(ep.balanceOf(account), 0);

        vm.recordLogs();
        _handle(op);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        // the op succeeded and the player paid nothing
        assertGt(account.code.length, 0, "account deployed");
        assertEq(account.balance, 0, "account paid no ETH");
        assertEq(ep.balanceOf(account), 0, "account has no EntryPoint deposit");
        uint256 depositAfter = ep.balanceOf(address(pm));
        assertLt(depositAfter, depositBefore, "paymaster paid");
        assertEq(beneficiary.balance, depositBefore - depositAfter, "bundler got the fee");

        uint256 requestId;
        bool success;
        bytes32 requestedSig = Breeding.BreedingRequested.selector;
        bytes32 opEventSig = IEntryPoint.UserOperationEvent.selector;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(breeding) && logs[i].topics[0] == requestedSig) {
                requestId = uint256(logs[i].topics[1]);
            }
            if (logs[i].emitter == address(ep) && logs[i].topics[0] == opEventSig) {
                (, success,,) = abi.decode(logs[i].data, (uint256, bool, uint256, uint256));
            }
        }
        assertTrue(success, "user op succeeded");
        assertGt(requestId, 0, "breeding requested");
        assertTrue(breeding.isPending(matron));

        // VRF answers: the egg belongs to the smart account
        uint256 child = _fulfill(requestId);
        assertGt(child, 0);
        assertEq(nft.ownerOf(child), account);
        CreatureNFT.Creature memory c = nft.getCreature(child);
        assertEq(c.matronId, matron);
        assertEq(c.sireId, sire);
        assertEq(c.generation, 1);
        assertFalse(breeding.isPending(matron));
    }

    function test_notSponsored_disallowedTarget() public {
        address rogue = makeAddr("rogue");
        bytes memory callData = abi.encodeCall(SimpleAccount.execute, (rogue, 0, hex""));
        PackedUserOperation memory op = _baseOp(account, 0, _initCode(), callData);
        _sponsor(op, pm, pmSignerKey, uint48(block.timestamp + 10 minutes), 0);
        _signOp(op, ep, playerKey);

        uint256 depositBefore = ep.balanceOf(address(pm));
        PackedUserOperation[] memory ops = new PackedUserOperation[](1);
        ops[0] = op;
        vm.prank(bundler, bundler);
        vm.expectRevert(
            abi.encodeWithSelector(
                IEntryPoint.FailedOpWithRevert.selector,
                0,
                "AA33 reverted",
                abi.encodeWithSelector(GamePaymaster.TargetNotAllowed.selector, rogue)
            )
        );
        ep.handleOps(ops, beneficiary);
        assertEq(ep.balanceOf(address(pm)), depositBefore);
        assertEq(account.code.length, 0);
    }

    function test_notSponsored_wrongPaymasterSigner() public {
        (Breeding.Attestation memory att, bytes memory attSig) = _attestation(account, matron, sire);
        bytes memory callData = abi.encodeCall(
            SimpleAccount.execute,
            (address(breeding), 0, abi.encodeCall(Breeding.requestBreeding, (matron, sire, att, attSig)))
        );
        PackedUserOperation memory op = _baseOp(account, 0, _initCode(), callData);
        _sponsor(op, pm, 0xBAD, uint48(block.timestamp + 10 minutes), 0);
        _signOp(op, ep, playerKey);

        PackedUserOperation[] memory ops = new PackedUserOperation[](1);
        ops[0] = op;
        vm.prank(bundler, bundler);
        vm.expectRevert(abi.encodeWithSelector(IEntryPoint.FailedOp.selector, 0, "AA34 signature error"));
        ep.handleOps(ops, beneficiary);
    }
}
