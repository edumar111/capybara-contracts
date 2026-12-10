# Security review

Internal review of the Capybara contracts, done before the v3 deployment on Arbitrum Sepolia
(December 2026). It is not a third-party audit.

## Scope

| Contract | Role |
|---|---|
| `src/CreatureNFT.sol` | ERC-721 + ERC-2981 + ERC-4906 collection; genome, parents and cooldown on chain |
| `src/Breeding.sol` | Breeding rules, backend EIP-712 attestation, Chainlink VRF v2.5 |
| `src/GeneScience.sol` | Pure inheritance and mutation rules (must match the TypeScript reference bit for bit) |
| `src/GamePaymaster.sol` | ERC-4337 v0.7 verifying paymaster with a call allowlist |

Out of scope: OpenZeppelin, eth-infinitism `SimpleAccount` / `SimpleAccountFactory` / `EntryPoint`
and Chainlink contracts, used unmodified.

## How it was reviewed

1. **Tests and coverage.** 101 Foundry tests: unit tests per contract, a 10,000-cross fuzz of
   `GeneScience`, test vectors shared with TypeScript, a full ERC-4337 flow through a real EntryPoint
   (sponsored account deployment + breeding), and a gas test of the VRF callback on cold storage.
   Coverage: 100% of lines, statements, branches and functions on the four contracts.
2. **Static analysis** with Slither 0.11 (triage below).
3. **Manual review**, by a reviewer who had not seen the earlier conclusions, focused on access
   control, signatures, the VRF callback, ERC-4337 validation rules and paymaster abuse.
4. **Gas review** of the paths the paymaster pays for.

## Trust model

| Actor | Can | Cannot |
|---|---|---|
| CreatureNFT admin (single, two-step transfer, 2-day delay) | grant roles, change base URI and royalty | grab the role instantly, block transfers |
| Pauser | stop mints, breeding and diary anchors | stop transfers |
| Breeding owner (two-step) | change VRF config, gene science, pause, cancel requests | mint directly, move tokens |
| Attester (backend key) | approve a breeding for a given owner and pair | breed someone else's creatures |
| Paymaster owner (two-step, cannot renounce) | change signer, allowlists, cost cap; withdraw deposit | — |
| Paymaster signer (backend key) | approve sponsorship of allowlisted calls | call other contracts, send ETH, exceed the cost cap |

Players' tokens are never at the mercy of a pause: transfers always work.

## Findings

| ID | Severity | Finding | Status |
|---|---|---|---|
| M-1 | Medium | If the VRF callback ran out of gas it would revert as a whole, leaving both parents locked until the owner cancelled. | **Fixed.** The callback is measured on cold storage (239k of a 500k limit, test fails above 75%), the child generation can no longer overflow, and the requester can cancel a request after 24 h without waiting for the owner. |
| L-1 | Low | A seller could breed a creature right before a sale settles, spending its breeds. | **Mitigated.** `recordBreeding` now emits ERC-4906 `MetadataUpdate` for both parents, so listings refresh; marketplaces should also check `isPending` and `cooldownEnd`. |
| L-2 | Low | With a leaked signer key, a few very expensive operations could drain the paymaster deposit. | **Fixed.** `maxCostPerOp` caps the cost of each operation (0.001 ETH on testnet, about 100× a real breeding); `pause()` stops everything. |
| L-3 | Low | The Breeding owner could point VRF at a coordinator it controls, or install a biased gene science, and influence outcomes. | **Acknowledged.** Inherent to an upgradeable game. Before mainnet the owner should be a Safe multisig behind a timelock. |
| L-4 | Low | `renounceOwnership` on the paymaster would lock its deposit and stake forever. | **Fixed.** It reverts. |
| I-1 | Info | The paymaster accepted 64-byte signatures that OpenZeppelin v5 can never recover. | **Fixed.** Only 65 bytes. |
| I-2 | Info | Replacing Breeding forgets the old contract's pending locks. | **Acknowledged.** The NFT cooldown (at least 1 day) still prevents a double breed; revoke the old contract's `BREEDER_ROLE` when replacing it. |
| I-3 | Info | Kinship only rules out parent-child and siblings; grandparents and cousins can breed. | **By design.** |
| I-4 | Info | The Arbitrum sequencer can shift `block.timestamp` by up to ~24 h back / 1 h forward. | **Acknowledged.** Cooldowns are measured in days. |

Checked and found sound: EIP-712 domain and typehash, single-use unordered nonces, signature
malleability, front-running of attestations (only the named owner can use one), the paymaster
allowlist against `SimpleAccount.executeBatch` decoding, ERC-7562 rules for a staked paymaster,
every failure path of the VRF callback, the genesis cap, and the `supportsInterface` set.

## Slither triage

| Detector | Location | Verdict |
|---|---|---|
| `reentrancy-benign`, `reentrancy-events` | `Breeding.requestBreeding`, `fulfillRandomWords` | External calls go only to our own CreatureNFT and the Chainlink coordinator; the request id must come back from VRF before it can be stored. |
| `timestamp` | cooldowns, attestation deadline, request timeout | Day-scale windows; a few seconds of drift do not matter. |
| `unused-return` | `ECDSA.tryRecover`, `breedingPair` | Intentional: only the needed values are read. |
| `uninitialized-local` | `fulfillRandomWords.childGenome` | False positive: assigned in the `try` branch, which is the only path that reads it. |
| `incorrect-equality` | `_childGeneration` | False positive: comparing a counter with its maximum. |
| `unused-state` | `GamePaymaster.SIGNATURE_OFFSET` | False positive: used in a calldata slice. |
| `assembly` | `GeneScience._geneRandom` | Memory-safe keccak in scratch space. |

## Gas

Arbitrum execution is cheap, and most of a transaction's cost is its L1 data, so only safe changes
were made:

- Breeding reads both parents from CreatureNFT in one call (`breedingPair`) and records both in one
  call, instead of six calls. The saving (~2k gas) pays for the new `MetadataUpdate` events.
- The paymaster decodes only the targets and values of `executeBatch`, without copying each call's data.
- Not done: a bitmap for attestation nonces. The backend uses random 256-bit nonces, so it would not save anything.

| Operation | Gas |
|---|---|
| `requestBreeding` | ~295k (includes the VRF request) |
| VRF callback (`fulfillRandomWords`, cold) | ~239k of 500k |
| `validatePaymasterUserOp` | ~36k |
| `GeneScience.mixGenes` | ~78k |

## Reproduce

```bash
forge test                       # 101 tests
FOUNDRY_PROFILE=ci forge test    # fuzz at 10,000 runs
forge coverage --report summary --no-match-test "test_gas_|test_stats_|coldStorage"
forge test --gas-report
slither . --filter-paths "lib/|test/|script/"
```
