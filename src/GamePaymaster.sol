// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.28;

// Based on eth-infinitism account-abstraction v0.7.0 samples/VerifyingPaymaster.sol (GPL-3.0).
// Its validation is not virtual, so it is copied here unchanged and extended with a call allowlist.

import {BasePaymaster} from "account-abstraction/core/BasePaymaster.sol";
import {IEntryPoint} from "account-abstraction/interfaces/IEntryPoint.sol";
import {PackedUserOperation} from "account-abstraction/interfaces/PackedUserOperation.sol";
import {UserOperationLib} from "account-abstraction/core/UserOperationLib.sol";
import {_packValidationData} from "account-abstraction/core/Helpers.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

/// @dev Only used for the selectors of SimpleAccount.execute / executeBatch.
interface ISimpleAccountCalls {
    function execute(address dest, uint256 value, bytes calldata func) external;
    function executeBatch(address[] calldata dest, uint256[] calldata value, bytes[] calldata func) external;
}

/// @title GamePaymaster
/// @notice Pays the gas of player operations signed by the game backend, as long as they only
///         call allowlisted game contracts with no ETH value.
/// @dev Policy violations revert; a bad signature returns SIG_VALIDATION_FAILED like the sample.
///      Ownership is two-step (it controls the EntryPoint deposit and stake), and pausing stops all
///      sponsorship without touching the deposit.
contract GamePaymaster is BasePaymaster, Ownable2Step, Pausable {
    using UserOperationLib for PackedUserOperation;

    uint256 private constant VALID_TIMESTAMP_OFFSET = PAYMASTER_DATA_OFFSET;
    uint256 private constant SIGNATURE_OFFSET = VALID_TIMESTAMP_OFFSET + 64;

    address public verifyingSigner;
    uint256 public maxCostPerOp;

    mapping(address target => bool) public allowedTargets;
    mapping(address factory => bool) public allowedFactories;

    event VerifyingSignerUpdated(address indexed previous, address indexed current);
    event TargetAllowed(address indexed target, bool allowed);
    event FactoryAllowed(address indexed factory, bool allowed);
    event MaxCostPerOpUpdated(uint256 maxCost);

    error InvalidSignatureLength();
    error TargetNotAllowed(address target);
    error FactoryNotAllowed(address factory);
    error ValueNotAllowed();
    error UnsupportedCall(bytes4 selector);
    error CostTooHigh(uint256 maxCost, uint256 limit);
    error RenounceDisabled();

    /// @param entryPoint_ ERC-4337 EntryPoint v0.7.
    /// @param verifyingSigner_ Backend key that approves which operations get sponsored.
    /// @param maxCostPerOp_ Most the paymaster will pay for one operation, in wei.
    constructor(IEntryPoint entryPoint_, address verifyingSigner_, uint256 maxCostPerOp_) BasePaymaster(entryPoint_) {
        _setVerifyingSigner(verifyingSigner_);
        _setMaxCostPerOp(maxCostPerOp_);
    }

    /// @notice Stops sponsoring every operation, e.g. if the backend key leaks. The deposit is untouched.
    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice Rotates the backend key that signs sponsorships.
    /// @param signer New signer address.
    function setVerifyingSigner(address signer) external onlyOwner {
        _setVerifyingSigner(signer);
    }

    /// @notice Caps what a single operation can cost the paymaster, so a leaked backend key
    ///         cannot drain the deposit with a few very expensive operations.
    /// @param maxCost Limit in wei, compared with the EntryPoint's maxCost for the operation.
    function setMaxCostPerOp(uint256 maxCost) external onlyOwner {
        _setMaxCostPerOp(maxCost);
    }

    /// @notice Adds or removes a contract players can call with sponsored gas.
    /// @param target Game contract.
    /// @param allowed True to allow it, false to remove it.
    function setAllowedTarget(address target, bool allowed) external onlyOwner {
        allowedTargets[target] = allowed;
        emit TargetAllowed(target, allowed);
    }

    /// @notice Adds or removes an account factory whose deployments get sponsored.
    /// @param factory Account factory (e.g. SimpleAccountFactory).
    /// @param allowed True to allow it, false to remove it.
    function setAllowedFactory(address factory, bool allowed) external onlyOwner {
        allowedFactories[factory] = allowed;
        emit FactoryAllowed(factory, allowed);
    }

    /// @dev BasePaymaster is single-step Ownable; route it through Ownable2Step.
    function transferOwnership(address newOwner) public override(Ownable, Ownable2Step) onlyOwner {
        Ownable2Step.transferOwnership(newOwner);
    }

    /// @notice Disabled: without an owner the deposit and stake could never be withdrawn.
    function renounceOwnership() public view override onlyOwner {
        revert RenounceDisabled();
    }

    /// @notice Hash the backend signs (as an EIP-191 message) to sponsor an operation. Same as the sample.
    /// @param userOp The operation, without the paymaster signature.
    /// @param validUntil Last timestamp the sponsorship is valid (0 = no limit).
    /// @param validAfter First timestamp the sponsorship is valid.
    /// @return Hash covering the operation, the chain, this paymaster and the time window.
    function getHash(PackedUserOperation calldata userOp, uint48 validUntil, uint48 validAfter)
        public
        view
        returns (bytes32)
    {
        return keccak256(
            abi.encode(
                userOp.getSender(),
                userOp.nonce,
                keccak256(userOp.initCode),
                keccak256(userOp.callData),
                userOp.accountGasLimits,
                uint256(bytes32(userOp.paymasterAndData[PAYMASTER_VALIDATION_GAS_OFFSET:PAYMASTER_DATA_OFFSET])),
                userOp.preVerificationGas,
                userOp.gasFees,
                block.chainid,
                address(this),
                validUntil,
                validAfter
            )
        );
    }

    /// @notice Splits the paymaster data into its time window and signature.
    /// @dev Layout: paymaster | verificationGas | postOpGas | abi.encode(validUntil, validAfter) | signature.
    /// @param paymasterAndData The `paymasterAndData` field of a UserOperation.
    /// @return validUntil Last valid timestamp.
    /// @return validAfter First valid timestamp.
    /// @return signature Backend signature (65 bytes).
    function parsePaymasterAndData(bytes calldata paymasterAndData)
        public
        pure
        returns (uint48 validUntil, uint48 validAfter, bytes calldata signature)
    {
        (validUntil, validAfter) = abi.decode(paymasterAndData[VALID_TIMESTAMP_OFFSET:], (uint48, uint48));
        signature = paymasterAndData[SIGNATURE_OFFSET:];
    }

    function _transferOwnership(address newOwner) internal override(Ownable, Ownable2Step) {
        Ownable2Step._transferOwnership(newOwner);
    }

    /// @dev Called by the EntryPoint: checks the pause flag, the cost cap, the call policy and the backend signature.
    /// @param userOp Operation to sponsor.
    /// @param maxCost Most the operation can cost, from its gas limits and max fee.
    /// @return context Empty: there is no postOp.
    /// @return validationData Signature result packed with the time window.
    function _validatePaymasterUserOp(PackedUserOperation calldata userOp, bytes32, uint256 maxCost)
        internal
        view
        override
        returns (bytes memory context, uint256 validationData)
    {
        _requireNotPaused();
        if (maxCost > maxCostPerOp) revert CostTooHigh(maxCost, maxCostPerOp);
        _checkCallPolicy(userOp);

        (uint48 validUntil, uint48 validAfter, bytes calldata signature) =
            parsePaymasterAndData(userOp.paymasterAndData);
        if (signature.length != 65) revert InvalidSignatureLength();

        bytes32 hash = MessageHashUtils.toEthSignedMessageHash(getHash(userOp, validUntil, validAfter));
        (address recovered, ECDSA.RecoverError err,) = ECDSA.tryRecover(hash, signature);
        bool sigFailed = err != ECDSA.RecoverError.NoError || recovered != verifyingSigner;

        return ("", _packValidationData(sigFailed, validUntil, validAfter));
    }

    /// @dev Allows deploying an account through an allowlisted factory and/or calling allowlisted
    ///      targets through execute / executeBatch with zero value.
    function _checkCallPolicy(PackedUserOperation calldata userOp) internal view {
        bytes calldata initCode = userOp.initCode;
        bytes calldata callData = userOp.callData;

        if (initCode.length != 0) {
            address factory = initCode.length >= 20 ? address(bytes20(initCode[:20])) : address(0);
            if (!allowedFactories[factory]) revert FactoryNotAllowed(factory);
            if (callData.length == 0) return;
        }

        if (callData.length < 4) revert UnsupportedCall(bytes4(0));
        bytes4 selector = bytes4(callData[:4]);

        if (selector == ISimpleAccountCalls.execute.selector) {
            (address target, uint256 value,) = abi.decode(callData[4:], (address, uint256, bytes));
            if (value != 0) revert ValueNotAllowed();
            if (!allowedTargets[target]) revert TargetNotAllowed(target);
        } else if (selector == ISimpleAccountCalls.executeBatch.selector) {
            // Only the first two arguments matter here; skipping the bytes[] avoids copying every payload.
            (address[] memory targets, uint256[] memory values) = abi.decode(callData[4:], (address[], uint256[]));
            for (uint256 i; i < values.length; ++i) {
                if (values[i] != 0) revert ValueNotAllowed();
            }
            for (uint256 i; i < targets.length; ++i) {
                if (!allowedTargets[targets[i]]) revert TargetNotAllowed(targets[i]);
            }
        } else {
            revert UnsupportedCall(selector);
        }
    }

    function _setMaxCostPerOp(uint256 maxCost) private {
        maxCostPerOp = maxCost;
        emit MaxCostPerOpUpdated(maxCost);
    }

    function _setVerifyingSigner(address signer) private {
        emit VerifyingSignerUpdated(verifyingSigner, signer);
        verifyingSigner = signer;
    }
}
