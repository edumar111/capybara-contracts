# Capybara contracts

[![tests](https://github.com/edumar111/capybara-contracts/actions/workflows/test.yml/badge.svg)](https://github.com/edumar111/capybara-contracts/actions/workflows/test.yml)
![coverage](https://img.shields.io/badge/coverage-100%25-brightgreen)
![solidity](https://img.shields.io/badge/solidity-0.8.28-363636)
![foundry](https://img.shields.io/badge/built%20with-Foundry-orange)
![network](https://img.shields.io/badge/Arbitrum%20Sepolia-verified-28A0F0)

Gasless NFT breeding game on Arbitrum: ERC-721 + ERC-4337 paymaster + Chainlink VRF.
Foundry, 100% coverage, security-reviewed.

**Play it:** [capybara.linkventas.com](https://capybara.linkventas.com): sign in with Google, get a capybara,
send it on missions, raise it and breed two of them. You never see a wallet, a seed phrase or a gas fee, but every
capybara is a real NFT you own on chain.

These are the smart contracts of that game. The backend (NestJS) and the web (Next.js) live in a private monorepo;
this repository holds the on-chain half: contracts, tests, deployment scripts and the live deployment record.

## What it shows

- **Account abstraction (ERC-4337 v0.7).** Each player gets a `SimpleAccount`, deployed lazily by their first
  operation. `GamePaymaster` pays the gas, but only for operations the backend signed, only into allowlisted game
  contracts, with zero ETH value and under a per-operation cost cap.
- **NFT design.** ERC-721 with ERC-2981 royalties and ERC-4906 metadata refresh events. The genome, parents and
  breeding cooldown live on chain; XP, stage and the diary live off chain, with the diary's hash anchored on chain so
  anyone can check it was not rewritten.
- **Verifiable randomness.** Children's genes come from Chainlink VRF v2.5. A pure `GeneScience` contract mixes
  14 genes × 4 alleles with mutations, bit-for-bit identical to the game's TypeScript reference (shared test
  vectors).
- **Hybrid on/off-chain rules.** The creature's stage lives off chain, so the backend vouches for it with an EIP-712
  attestation (single-use nonce, deadline, bound to the owner and the pair) that `Breeding` checks.
- **Admin safety.** Two-step ownership everywhere, a 2-day delay before a new NFT admin takes over, emergency pause
  switches that can never freeze players' tokens, and a paymaster that cannot be renounced.

## Architecture

```mermaid
flowchart LR
  P([Player]) --> W[Web app]
  W --> B[Game backend]
  B -- "signs UserOp sponsorship<br/>+ EIP-712 attestation" --> BU[Bundler<br/>Pimlico]
  BU --> EP[EntryPoint v0.7]
  EP -- validatePaymasterUserOp --> PM[GamePaymaster]
  EP -- execute --> SA[Player's SimpleAccount]
  SA -- requestBreeding --> BR[Breeding]
  BR -- breedingPair / recordBreeding / mintChild --> NFT[CreatureNFT]
  BR -- requestRandomWords --> VRF[Chainlink VRF v2.5]
  VRF -- fulfillRandomWords --> BR
  BR -- mixGenes --> GS[GeneScience]
```

### A breeding, step by step

```mermaid
sequenceDiagram
  participant Player
  participant Backend
  participant EntryPoint
  participant Paymaster as GamePaymaster
  participant Account as SimpleAccount
  participant Breeding
  participant NFT as CreatureNFT
  participant VRF as Chainlink VRF

  Player->>Backend: breed #12 with #31
  Backend->>Backend: check ownership, stage, kinship, cooldown
  Backend->>EntryPoint: UserOp (via bundler), signed sponsorship + attestation
  EntryPoint->>Paymaster: validate: signature, allowlist, value 0, cost cap
  EntryPoint->>Account: execute(Breeding, 0, requestBreeding(...))
  Account->>Breeding: requestBreeding(12, 31, attestation, signature)
  Breeding->>NFT: breedingPair → owners + on-chain data
  Breeding->>NFT: recordBreeding → cooldowns start, MetadataUpdate
  Breeding->>VRF: requestRandomWords
  VRF-->>Breeding: fulfillRandomWords (a few seconds later)
  Breeding->>NFT: mintChild(egg) → to the requester
```

On Arbitrum Sepolia the whole flow, from tap to egg, takes about 6 seconds, and the sponsored operation costs
around 0.00001 ETH.

## Contracts

| Contract | What it does | Arbitrum Sepolia (verified) |
|---|---|---|
| [`CreatureNFT`](src/CreatureNFT.sol) | ERC-721 + ERC-2981 + ERC-4906; genome, parents, cooldown; diary anchors; 50-token genesis cap | [`0x2CAc…5bde`](https://sepolia.arbiscan.io/address/0x2CAcd88293Ee28E3C0632Aef2B85A5cf585a5bde#code) |
| [`Breeding`](src/Breeding.sol) | Kinship and cooldown rules, EIP-712 attestation, VRF request and callback | [`0x8f37…8A8D`](https://sepolia.arbiscan.io/address/0x8f37d38e39D2190ae08cfC0E8C79cE1059718A8D#code) |
| [`GeneScience`](src/GeneScience.sol) | Pure inheritance and mutation rules | [`0xd68A…967F`](https://sepolia.arbiscan.io/address/0xd68A1d5ccF800D3EaEef407e8a52A8925789967F#code) |
| [`GamePaymaster`](src/GamePaymaster.sol) | ERC-4337 verifying paymaster + call allowlist + cost cap | [`0x55Ec…5B0b`](https://sepolia.arbiscan.io/address/0x55Ec1e4fA2257E5C61418Ae560da5757B14E5B0b#code) |
| `SimpleAccountFactory` (eth-infinitism) | Players' accounts, deployed on first use | [`0xf702…EfC`](https://sepolia.arbiscan.io/address/0xf702c6D9F87bd76C5ddeCCdaC5f6968F51a9cEfC#code) |
| `EntryPoint` v0.7 (canonical) | ERC-4337 entry point | [`0x0000…a032`](https://sepolia.arbiscan.io/address/0x0000000071727De22E5E9d8BAf0edAc6f37da032) |

Full record, with roles and the VRF subscription: [`deployments/421614.json`](deployments/421614.json).
This repository compiles to exactly the bytecode on chain, metadata hash included, so what you read here is what
runs there.

### Game rules enforced on chain

- At most **50 genesis** capybaras, ever.
- A capybara breeds at most **7 times**; cooldown after each breed: **1, 2, 4, then 7 days**.
- No breeding with a parent, a child or a sibling.
- Both parents must belong to the caller, and neither can already be in a pending breeding.
- The egg goes to whoever requested the breeding, even if a parent changed hands while VRF was answering.

## Security

The full review is in [SECURITY.md](SECURITY.md): scope, trust model per role, findings and their status, Slither
triage and gas figures. In short:

| Concern | How it is handled |
|---|---|
| Admin key mistakes | `Ownable2Step` / Chainlink `ConfirmedOwner` (two-step), `AccessControlDefaultAdminRules` (single admin, 2-day delay) |
| Emergencies | `Pausable` on the NFT, Breeding and the paymaster; pausing **never** blocks transfers |
| Paymaster abuse | Backend signature + allowlisted targets + zero value + `maxCostPerOp` cap; ERC-7562 compliant (staked) |
| Signature replay | EIP-712 domain (chain + contract), single-use per-owner nonces, deadline, `tryRecover` (no malleability) |
| VRF callback | Never reverts: every failure ends in `BreedingFailed` and unlocks the parents; measured at 239k of a 500k gas limit on cold storage |
| Stuck requests | The owner can cancel any time; the player who asked can cancel after 24 h |
| Reentrancy | No ETH flows, `_mint` (no receiver hooks), external calls only to the game's own contracts and Chainlink |

Not upgradeable on purpose: `Breeding`, `GeneScience` and `GamePaymaster` can be replaced through roles and
setters, while `CreatureNFT`, which holds the players' assets, stays immutable.

## Tests

101 Foundry tests, **100% line, branch and function coverage** on the four contracts:

- Unit tests per contract, including every revert path and role check.
- A 10,000-cross fuzz of `GeneScience` and test vectors generated by the TypeScript reference.
- A full ERC-4337 flow through a real `EntryPoint`: sponsored account deployment, then a sponsored breeding.
- Breeding with the real `GeneScience` and the real genesis genomes.
- Gas of the VRF callback measured on cold storage.
- The deploy scripts themselves (addresses reproduce on a fresh chain).

```bash
git clone --recursive https://github.com/edumar111/capybara-contracts
cd capybara-contracts
forge test                        # 101 tests
FOUNDRY_PROFILE=ci forge test     # fuzz at 10,000 runs
forge coverage --report summary --no-match-test "test_gas_|test_stats_|coldStorage"   # gas tests need the optimizer
forge test --gas-report
```

| Operation | Gas |
|---|---|
| `requestBreeding` (includes the VRF request) | ~295k |
| VRF callback, cold storage | ~239k |
| `validatePaymasterUserOp` | ~36k |
| `GeneScience.mixGenes` | ~78k |

## Repository layout

```
src/
  CreatureNFT.sol        the collection
  Breeding.sol           breeding rules + Chainlink VRF
  GeneScience.sol        inheritance and mutations (pure)
  GamePaymaster.sol      ERC-4337 paymaster with allowlist and cost cap
  generated/GenomeSpec.sol   genome layout, generated from the game's genome spec
test/                    unit, integration (ERC-4337, real genetics) and script tests; vectors/ from TypeScript
script/
  DeployTestnet.s.sol    Arbitrum Sepolia deployment (Foundry keystore or KMS signer)
  DeployLocal.s.sol      Anvil deployment with a mock VRF coordinator
  MintGenesis.s.sol      mints and verifies the 50 genesis capybaras
deployments/             deployment records read by the game's backend
data/genesis.json        the frozen genesis collection
```

Some comments mention `packages/genome` or `infra/`: those are paths in the private game monorepo these contracts
come from. `packages/genome` is the TypeScript source of truth for the genome; `GenomeSpec.sol` and
`test/vectors/` are generated from it, which is how the Solidity and TypeScript genetics are kept identical.

## Deploying

```bash
# Arbitrum Sepolia: a funded deployer in a Foundry keystore and a funded Chainlink VRF v2.5 subscription.
export DEPLOYER_ADDRESS=... GENESIS_MINTER_ADDRESS=... GENESIS_VAULT_ADDRESS=... ANCHOR_ADDRESS=... \
       ATTESTER_ADDRESS=... PAYMASTER_SIGNER_ADDRESS=... METADATA_BASE_URI=... \
       VRF_COORDINATOR=... VRF_KEY_HASH=... VRF_SUBSCRIPTION_ID=...
forge script script/DeployTestnet.s.sol --rpc-url $ARBITRUM_SEPOLIA_RPC_URL --account deployer \
  --broadcast --slow --verify --etherscan-api-key $ETHERSCAN_API_KEY

# The genesis minter signs the 50 mints (here a Google Cloud KMS key: --gcp; a keystore works too).
forge script script/MintGenesis.s.sol --rpc-url $ARBITRUM_SEPOLIA_RPC_URL \
  --gcp --sender $GENESIS_MINTER_ADDRESS --broadcast --slow
```

The header of each script lists every variable and its default. In the live deployment the backend keys
(genesis minter, diary anchor, attester, paymaster signer) are Google Cloud KMS HSM keys; the deployer only ever
signs from a local keystore.

## Stack

Solidity 0.8.28 · Foundry · OpenZeppelin Contracts v5 · eth-infinitism account-abstraction v0.7 ·
Chainlink VRF v2.5 · Arbitrum Sepolia · Pimlico bundler.

## More

Part of my blockchain portfolio: [github.com/edumar111/blockchain-portfolio](https://github.com/edumar111/blockchain-portfolio).

## License

MIT, except `src/GamePaymaster.sol`, which is GPL-3.0 because it is based on eth-infinitism's `VerifyingPaymaster`.
