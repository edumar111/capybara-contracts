// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Vm} from "forge-std/Vm.sol";
import {DeployBase} from "./base/DeployBase.s.sol";
import {Breeding} from "../src/Breeding.sol";
import {LocalVRFCoordinator} from "./local/LocalVRFCoordinator.sol";

/// @title FulfillVrf
/// @notice LOCAL DEV ONLY: answers pending breeding requests on the mock VRF coordinator (what Chainlink's
///         nodes do on a real network). M4's chain-service will do this automatically.
///
///   forge script script/FulfillVrf.s.sol --rpc-url http://localhost:8545 --broadcast      # all pending
///   REQUEST_ID=3 forge script script/FulfillVrf.s.sol --rpc-url ... --broadcast           # just one
///   (or: pnpm chain:vrf)
///
/// Without REQUEST_ID it scans Breeding's BreedingRequested logs since `deployedAt` and fulfills the ones still
/// pending in Breeding. Random words are keccak256(requestId, prevrandao, timestamp) so repeated runs on a fresh
/// chain do not always produce the same children; set VRF_RANDOM_WORD to force one.
/// Env: VRF_FULFILLER_PRIVATE_KEY (default Anvil #0; anyone may call the mock), DEPLOYMENTS_FILE.
contract FulfillVrf is DeployBase {
    error NotMockCoordinator();
    error NotPending(uint256 requestId);

    function run() external returns (uint256[] memory fulfilled) {
        string memory record = vm.readFile(deploymentsPath());
        if (!vm.parseJsonBool(record, ".vrf.mock")) revert NotMockCoordinator();
        LocalVRFCoordinator vrf = LocalVRFCoordinator(vm.parseJsonAddress(record, ".contracts.vrfCoordinator"));
        Breeding breeding = Breeding(vm.parseJsonAddress(record, ".contracts.breeding"));

        uint256[] memory ids;
        uint256 requestId = vm.envOr("REQUEST_ID", uint256(0)); // 0 = scan (mock ids start at 1)
        if (requestId != 0) {
            ids = new uint256[](1);
            ids[0] = requestId;
            (address owner,,,) = breeding.requests(ids[0]);
            if (owner == address(0)) revert NotPending(ids[0]);
        } else {
            ids = pendingRequests(breeding, vm.parseJsonUint(record, ".deployedAt"));
        }

        uint256 key = vm.envOr("VRF_FULFILLER_PRIVATE_KEY", anvilKey(0));
        fulfilled = fulfill(vrf, address(breeding), ids, key);
    }

    function fulfill(LocalVRFCoordinator vrf, address consumer, uint256[] memory ids, uint256 key)
        public
        returns (uint256[] memory)
    {
        vm.startBroadcast(key);
        for (uint256 i; i < ids.length; ++i) {
            uint256[] memory words = new uint256[](1);
            words[0] =
                vm.envOr("VRF_RANDOM_WORD", uint256(keccak256(abi.encode(ids[i], block.prevrandao, block.timestamp))));
            vrf.fulfillRandomWordsWithOverride(ids[i], consumer, words);
        }
        vm.stopBroadcast();
        return ids;
    }

    /// @notice Request ids from BreedingRequested logs that Breeding still has as pending (needs an RPC).
    function pendingRequests(Breeding breeding, uint256 fromBlock) public returns (uint256[] memory ids) {
        bytes32[] memory topics = new bytes32[](1);
        topics[0] = Breeding.BreedingRequested.selector;
        Vm.EthGetLogs[] memory logs = vm.eth_getLogs(fromBlock, block.number, address(breeding), topics);
        ids = new uint256[](logs.length);
        uint256 n;
        for (uint256 i; i < logs.length; ++i) {
            uint256 id = uint256(logs[i].topics[1]);
            (address owner,,,) = breeding.requests(id);
            if (owner != address(0)) ids[n++] = id;
        }
        assembly {
            mstore(ids, n)
        }
    }
}
