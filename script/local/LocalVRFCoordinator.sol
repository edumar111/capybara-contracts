// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {
    EnumerableSet
} from "@chainlink/contracts/src/v0.8/vendor/openzeppelin-solidity/v4.7.3/contracts/utils/structs/EnumerableSet.sol";
import {VRFCoordinatorV2_5Mock} from "@chainlink/contracts/src/v0.8/vrf/mocks/VRFCoordinatorV2_5Mock.sol";

/// @title LocalVRFCoordinator
/// @notice Chainlink's VRFCoordinatorV2_5Mock plus one function: create a subscription with a caller-chosen id.
/// @dev LOCAL DEV ONLY. The stock `createSubscription` derives the id from `blockhash(block.number - 1)`, so the
///      id a `forge script` simulation sees differs from the one the broadcast transaction gets on chain. Breeding
///      takes the id in its constructor, which would leave it pointing at a subscription that does not exist.
///      A fixed id makes the simulation match the chain and keeps the id identical on every fresh Anvil.
contract LocalVRFCoordinator is VRFCoordinatorV2_5Mock {
    using EnumerableSet for EnumerableSet.UintSet;

    error SubscriptionExists(uint256 subId);

    constructor(uint96 baseFee, uint96 gasPrice, int256 weiPerUnitLink)
        VRFCoordinatorV2_5Mock(baseFee, gasPrice, weiPerUnitLink)
    {}

    /// @notice Same effects as `createSubscription`, but with `subId` chosen by the caller (who becomes its owner).
    function createSubscriptionWithId(uint256 subId) external nonReentrant {
        if (subId == 0) revert InvalidSubscription();
        if (s_subscriptionConfigs[subId].owner != address(0)) revert SubscriptionExists(subId);
        s_subscriptions[subId] = Subscription({balance: 0, nativeBalance: 0, reqCount: 0});
        s_subscriptionConfigs[subId] =
            SubscriptionConfig({owner: msg.sender, requestedOwner: address(0), consumers: new address[](0)});
        s_subIds.add(subId);
        emit SubscriptionCreated(subId, msg.sender);
    }
}
