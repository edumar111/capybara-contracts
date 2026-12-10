// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {EntryPoint} from "account-abstraction/core/EntryPoint.sol";
import {SimpleAccount} from "account-abstraction/samples/SimpleAccount.sol";
import {SimpleAccountFactory} from "account-abstraction/samples/SimpleAccountFactory.sol";
import {PackedUserOperation} from "account-abstraction/interfaces/PackedUserOperation.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {GamePaymaster} from "../src/GamePaymaster.sol";
import {UserOpHelper} from "./utils/UserOpHelper.sol";

contract GamePaymasterTest is UserOpHelper {
    EntryPoint internal ep;
    SimpleAccountFactory internal factory;
    GamePaymaster internal pm;

    uint256 internal signerKey = 0x516E;
    address internal game = makeAddr("game");
    address internal game2 = makeAddr("game2");
    address internal sender = makeAddr("account");
    uint48 internal validUntil;
    uint48 internal validAfter;

    function setUp() public {
        vm.warp(1_700_000_000);
        ep = new EntryPoint();
        factory = new SimpleAccountFactory(ep);
        pm = new GamePaymaster(ep, vm.addr(signerKey), 1 ether);
        pm.setAllowedTarget(game, true);
        pm.setAllowedTarget(game2, true);
        pm.setAllowedFactory(address(factory), true);
        validUntil = uint48(block.timestamp + 1 hours);
        validAfter = uint48(block.timestamp - 1);
    }

    function _exec(address target, uint256 value) internal pure returns (bytes memory) {
        return abi.encodeCall(SimpleAccount.execute, (target, value, hex"c0ffee"));
    }

    function _batch(address[] memory targets, uint256[] memory values) internal pure returns (bytes memory) {
        bytes[] memory datas = new bytes[](targets.length);
        return abi.encodeCall(SimpleAccount.executeBatch, (targets, values, datas));
    }

    function _validate(PackedUserOperation memory op) internal returns (uint256 validationData) {
        vm.prank(address(ep));
        (, validationData) = pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);
    }

    function _expectedData(bool sigFailed) internal view returns (uint256) {
        return (sigFailed ? 1 : 0) | (uint256(validUntil) << 160) | (uint256(validAfter) << 208);
    }

    function _signedOp(bytes memory initCode, bytes memory callData)
        internal
        view
        returns (PackedUserOperation memory op)
    {
        op = _baseOp(sender, 0, initCode, callData);
        _sponsor(op, pm, signerKey, validUntil, validAfter);
    }

    // ------------------------------------------------------------------ signature

    function test_validSignature_allowedExecute() public {
        assertEq(_validate(_signedOp("", _exec(game, 0))), _expectedData(false));
    }

    function test_wrongSigner_returnsSigFailed() public {
        PackedUserOperation memory op = _baseOp(sender, 0, "", _exec(game, 0));
        _sponsor(op, pm, 0xBAD, validUntil, validAfter);
        assertEq(_validate(op), _expectedData(true));
    }

    function test_tamperedOp_returnsSigFailed() public {
        PackedUserOperation memory op = _signedOp("", _exec(game, 0));
        op.nonce = 1;
        assertEq(_validate(op), _expectedData(true));
    }

    function test_revert_badSignatureLength() public {
        PackedUserOperation memory op = _signedOp("", _exec(game, 0));
        bytes memory pmd = op.paymasterAndData;
        assembly {
            mstore(pmd, sub(mload(pmd), 2))
        }
        op.paymasterAndData = pmd;
        vm.prank(address(ep));
        vm.expectRevert(GamePaymaster.InvalidSignatureLength.selector);
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);
    }

    /// OpenZeppelin v5 only recovers 65-byte signatures, so 64-byte ones are refused up front.
    function test_revert_64ByteSignature() public {
        PackedUserOperation memory op = _signedOp("", _exec(game, 0));
        bytes memory pmd = op.paymasterAndData;
        assembly {
            mstore(pmd, sub(mload(pmd), 1))
        }
        op.paymasterAndData = pmd;
        vm.prank(address(ep));
        vm.expectRevert(GamePaymaster.InvalidSignatureLength.selector);
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);
    }

    function test_revert_costAboveCap() public {
        PackedUserOperation memory op = _signedOp("", _exec(game, 0));
        vm.prank(address(ep));
        vm.expectRevert(abi.encodeWithSelector(GamePaymaster.CostTooHigh.selector, 1 ether + 1, 1 ether));
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether + 1);
    }

    function test_setMaxCostPerOp() public {
        vm.expectEmit(false, false, false, true, address(pm));
        emit GamePaymaster.MaxCostPerOpUpdated(0.01 ether);
        pm.setMaxCostPerOp(0.01 ether);
        assertEq(pm.maxCostPerOp(), 0.01 ether);

        PackedUserOperation memory op = _signedOp("", _exec(game, 0));
        vm.prank(address(ep));
        vm.expectRevert(abi.encodeWithSelector(GamePaymaster.CostTooHigh.selector, 0.02 ether, 0.01 ether));
        pm.validatePaymasterUserOp(op, bytes32(0), 0.02 ether);

        vm.prank(makeAddr("stranger"));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, makeAddr("stranger")));
        pm.setMaxCostPerOp(1);
    }

    function test_renounceOwnership_disabled() public {
        vm.expectRevert(GamePaymaster.RenounceDisabled.selector);
        pm.renounceOwnership();
        assertEq(pm.owner(), address(this));

        vm.prank(makeAddr("stranger"));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, makeAddr("stranger")));
        pm.renounceOwnership();
    }

    function test_revert_onlyEntryPoint() public {
        PackedUserOperation memory op = _signedOp("", _exec(game, 0));
        vm.expectRevert("Sender not EntryPoint");
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);
    }

    // ------------------------------------------------------------------ call policy

    function test_revert_targetNotAllowed() public {
        address other = makeAddr("other");
        PackedUserOperation memory op = _signedOp("", _exec(other, 0));
        vm.prank(address(ep));
        vm.expectRevert(abi.encodeWithSelector(GamePaymaster.TargetNotAllowed.selector, other));
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);
    }

    function test_revert_nonZeroValue() public {
        PackedUserOperation memory op = _signedOp("", _exec(game, 1));
        vm.prank(address(ep));
        vm.expectRevert(GamePaymaster.ValueNotAllowed.selector);
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);
    }

    function test_batch_allowed() public {
        address[] memory t = new address[](2);
        t[0] = game;
        t[1] = game2;
        assertEq(_validate(_signedOp("", _batch(t, new uint256[](0)))), _expectedData(false));
        assertEq(_validate(_signedOp("", _batch(t, new uint256[](2)))), _expectedData(false));
    }

    function test_revert_batch_oneTargetNotAllowed() public {
        address[] memory t = new address[](2);
        t[0] = game;
        t[1] = address(pm);
        PackedUserOperation memory op = _signedOp("", _batch(t, new uint256[](0)));
        vm.prank(address(ep));
        vm.expectRevert(abi.encodeWithSelector(GamePaymaster.TargetNotAllowed.selector, address(pm)));
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);
    }

    function test_revert_batch_value() public {
        address[] memory t = new address[](2);
        t[0] = game;
        t[1] = game2;
        uint256[] memory v = new uint256[](2);
        v[1] = 1;
        PackedUserOperation memory op = _signedOp("", _batch(t, v));
        vm.prank(address(ep));
        vm.expectRevert(GamePaymaster.ValueNotAllowed.selector);
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);
    }

    function test_revert_unsupportedSelector() public {
        bytes memory cd = abi.encodeCall(SimpleAccount.withdrawDepositTo, (payable(sender), 1));
        PackedUserOperation memory op = _signedOp("", cd);
        vm.prank(address(ep));
        vm.expectRevert(
            abi.encodeWithSelector(GamePaymaster.UnsupportedCall.selector, SimpleAccount.withdrawDepositTo.selector)
        );
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);
    }

    function test_revert_emptyCallDataWithoutInitCode() public {
        PackedUserOperation memory op = _signedOp("", "");
        vm.prank(address(ep));
        vm.expectRevert(abi.encodeWithSelector(GamePaymaster.UnsupportedCall.selector, bytes4(0)));
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);
    }

    function test_initCode_deployOnly_and_withCall() public {
        bytes memory initCode =
            abi.encodePacked(address(factory), abi.encodeCall(SimpleAccountFactory.createAccount, (address(1), 0)));
        assertEq(_validate(_signedOp(initCode, "")), _expectedData(false));
        assertEq(_validate(_signedOp(initCode, _exec(game, 0))), _expectedData(false));

        PackedUserOperation memory op = _signedOp(initCode, _exec(makeAddr("other"), 0));
        vm.prank(address(ep));
        vm.expectRevert(abi.encodeWithSelector(GamePaymaster.TargetNotAllowed.selector, makeAddr("other")));
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);
    }

    function test_revert_factoryNotAllowed() public {
        address rogue = makeAddr("rogueFactory");
        bytes memory initCode = abi.encodePacked(rogue, hex"1234");
        PackedUserOperation memory op = _signedOp(initCode, "");
        vm.prank(address(ep));
        vm.expectRevert(abi.encodeWithSelector(GamePaymaster.FactoryNotAllowed.selector, rogue));
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);
    }

    function test_revert_initCodeShorterThanAnAddress() public {
        PackedUserOperation memory op = _signedOp(hex"1234", "");
        vm.prank(address(ep));
        vm.expectRevert(abi.encodeWithSelector(GamePaymaster.FactoryNotAllowed.selector, address(0)));
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);
    }

    function test_parsePaymasterAndData() public view {
        PackedUserOperation memory op = _signedOp("", _exec(game, 0));
        (uint48 until, uint48 after_, bytes memory signature) = pm.parsePaymasterAndData(op.paymasterAndData);
        assertEq(until, validUntil);
        assertEq(after_, validAfter);
        assertEq(signature.length, 65);
    }

    // ------------------------------------------------------------------ admin

    function test_admin() public {
        address alice = makeAddr("alice");
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        pm.setAllowedTarget(alice, true);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        pm.setAllowedFactory(alice, true);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        pm.setVerifyingSigner(alice);
        vm.stopPrank();

        pm.setAllowedTarget(game, false);
        assertFalse(pm.allowedTargets(game));

        // signer rotation invalidates old signatures
        PackedUserOperation memory op = _signedOp("", _exec(game2, 0));
        pm.setVerifyingSigner(vm.addr(0x7E7));
        assertEq(_validate(op), _expectedData(true));
    }

    // ------------------------------------------------------------------ Ownable2Step

    function test_ownership_isTwoStep() public {
        address newOwner = makeAddr("newOwner");
        pm.transferOwnership(newOwner);
        // Nothing changes until the new owner accepts.
        assertEq(pm.owner(), address(this));
        assertEq(pm.pendingOwner(), newOwner);
        pm.setAllowedTarget(game, false); // the current owner still rules

        address stranger = makeAddr("stranger");
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        pm.acceptOwnership();

        vm.prank(newOwner);
        pm.acceptOwnership();
        assertEq(pm.owner(), newOwner);
        assertEq(pm.pendingOwner(), address(0));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        pm.setAllowedTarget(game, true);
    }

    function test_ownership_pendingTransferCanBeReplaced() public {
        pm.transferOwnership(makeAddr("typo"));
        address right = makeAddr("right");
        pm.transferOwnership(right); // fix a mistaken target before it is accepted
        vm.prank(right);
        pm.acceptOwnership();
        assertEq(pm.owner(), right);
    }

    // ------------------------------------------------------------------ Pausable

    function test_pause_blocksSponsorship() public {
        PackedUserOperation memory op = _signedOp("", _exec(game, 0));
        pm.pause();
        assertTrue(pm.paused());
        vm.prank(address(ep));
        vm.expectRevert(Pausable.EnforcedPause.selector);
        pm.validatePaymasterUserOp(op, bytes32(0), 1 ether);

        pm.unpause();
        assertEq(_validate(op), _expectedData(false));
    }

    function test_pause_onlyOwner() public {
        address alice = makeAddr("alice");
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        pm.pause();
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        pm.unpause();
        vm.stopPrank();
    }
}
