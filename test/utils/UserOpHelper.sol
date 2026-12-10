// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {PackedUserOperation} from "account-abstraction/interfaces/PackedUserOperation.sol";
import {IEntryPoint} from "account-abstraction/interfaces/IEntryPoint.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {GamePaymaster} from "../../src/GamePaymaster.sol";

/// @notice Builds and signs v0.7 PackedUserOperations sponsored by GamePaymaster.
abstract contract UserOpHelper is Test {
    uint128 internal constant PM_VERIFICATION_GAS = 150_000;
    uint128 internal constant PM_POSTOP_GAS = 0;

    function _packHiLo(uint256 hi, uint256 lo) internal pure returns (bytes32) {
        return bytes32((hi << 128) | lo);
    }

    function _baseOp(address sender, uint256 nonce, bytes memory initCode, bytes memory callData)
        internal
        pure
        returns (PackedUserOperation memory op)
    {
        op = PackedUserOperation({
            sender: sender,
            nonce: nonce,
            initCode: initCode,
            callData: callData,
            accountGasLimits: _packHiLo(1_000_000, 1_000_000), // verificationGasLimit | callGasLimit
            preVerificationGas: 50_000,
            gasFees: _packHiLo(1 gwei, 2 gwei), // maxPriorityFeePerGas | maxFeePerGas
            paymasterAndData: "",
            signature: ""
        });
    }

    /// @dev Fills paymasterAndData with the backend signature over GamePaymaster.getHash.
    function _sponsor(
        PackedUserOperation memory op,
        GamePaymaster pm,
        uint256 signerKey,
        uint48 validUntil,
        uint48 validAfter
    ) internal view {
        bytes memory prefix = abi.encodePacked(
            address(pm), PM_VERIFICATION_GAS, PM_POSTOP_GAS, abi.encode(validUntil, validAfter)
        );
        op.paymasterAndData = prefix;
        bytes32 hash = MessageHashUtils.toEthSignedMessageHash(pm.getHash(op, validUntil, validAfter));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerKey, hash);
        op.paymasterAndData = abi.encodePacked(prefix, r, s, v);
    }

    /// @dev SimpleAccount signature: EIP-191 personal-sign of the userOpHash.
    function _signOp(PackedUserOperation memory op, IEntryPoint ep, uint256 ownerKey) internal view {
        bytes32 hash = MessageHashUtils.toEthSignedMessageHash(ep.getUserOpHash(op));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerKey, hash);
        op.signature = abi.encodePacked(r, s, v);
    }
}
