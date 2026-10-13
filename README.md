# taggr-ethereum-contracts

Solidity contracts for the TAGGR migration to Ethereum L1. Phase 1 is the
immutable ERC20 plus the one-way IC → L1 bridge; the full design lives in the
taggr repository under `docs/ETHEREUM.md`.

Not deployed yet. The token has no proxy, pause, fees or admin escape hatch —
every change is a token migration.

## Pinned toolchain

| Component    | Version                                                 |
| ------------ | ------------------------------------------------------- |
| solc         | 0.8.37                                                   |
| OpenZeppelin | v5.7.0 (`cab19933c33c2ad1d4c7a84864a3601dddfd16f3`)      |
| forge-std    | v1.17.0 (`f3dae6e6ee381f25eb6a246f7da9b85c91a68219`)     |
| forge        | 1.8.5 (built and tested with)                            |
| optimizer    | on, 200 runs                                             |
| EVM version  | cancun                                                   |
| metadata     | ipfs bytecode hash                                       |

All of these are pinned in `foundry.toml`. Changing any of them changes the
deployed bytecode — do not do it after deployment, or the Etherscan source
will no longer match.

## Setup

Install Foundry: `curl -L https://foundry.paradigm.xyz | bash && foundryup`.

Dependencies are git submodules pinned to the versions above (and recorded in
`foundry.lock`):

```bash
git clone --recurse-submodules git@github.com:TaggrNetwork/contracts.git

# or, in an existing clone:
git submodule update --init --recursive
```

Then create the local `.env` (`cp .env.example .env`, `chmod 600 .env`) — see
[Deploy and verify on mainnet](#deploy-and-verify-on-mainnet) for the keys and
their meaning. `forge build` and `forge test` need nothing in it.

## Build and test

```bash
forge build
forge test -vvv
forge lint
forge fmt --check
```

## Deploy and verify on mainnet

All secrets and addresses live in `.env` (gitignored). Forge loads it
automatically; the deploy script reads the key from there instead of
`--private-key`, so it never reaches the shell history or the process list.

```bash
cp .env.example .env
chmod 600 .env
$EDITOR .env
```

| Variable            | Meaning                                                          |
| ------------------- | ---------------------------------------------------------------- |
| `PRIVATE_KEY`       | Funded deployer key. Pays gas only, holds no role.                |
| `MAINNET_RPC_URL`   | Mainnet RPC (`rpc_endpoints.mainnet`).                            |
| `ETHERSCAN_API_KEY` | Etherscan key for `--verify` (`etherscan.mainnet`).               |
| `TAGGR_MINTER`      | Canister EOA: `key_1`, derivation path `b"ethereum"`.             |
| `TAGGR_CONTROLLER`  | Same as the minter in phase 1.                                    |

Dry run — prints chain id, deployer and its balance, deploys only in the local
simulator, costs nothing:

```bash
forge script script/Deploy.s.sol --rpc-url mainnet
```

Broadcast and verify once the logged deployer is the funded one and holds
enough ETH:

```bash
forge script script/Deploy.s.sol --rpc-url mainnet --broadcast --verify
```

The script aborts on a zero role, and re-reads `minter()`/`controller()` from
the deployed token, so a role mismatch cannot be broadcast silently.

Re-verify later (source plus constructor args):

```bash
forge verify-contract <TOKEN_ADDRESS> src/TaggrToken.sol:TaggrToken \
  --chain 1 \
  --constructor-args "$(cast abi-encode 'constructor(address,address)' 0xMINTER 0xCONTROLLER)"
```

Manual standard-JSON fallback for the Etherscan UI:

```bash
ETHERSCAN_API_KEY=dummy \
  forge verify-contract <TOKEN_ADDRESS> src/TaggrToken.sol:TaggrToken --chain 1 \
  --constructor-args "..." --show-standard-json-input > standard-json-input.json
```

Paste the JSON into Etherscan's "Solidity (Standard-Json-Input)" form; it
contains the token and every OpenZeppelin source plus `settings.remappings`,
and has been checked to compile standalone with solc 0.8.37. Any verify
command needs `ETHERSCAN_API_KEY` set (a dummy value is fine when only
producing the JSON), because `foundry.toml` interpolates it.

### Deployment record

| Item     | Value |
| -------- | ----- |
| Address  | TBD   |
| Tx       | TBD   |
| Deployer | TBD   |
| forge    | TBD   |

## EIP-712 spec (must match the canister implementation)

- Domain: `EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)`
  with name `"TAGGR"`, version `"1"`, chainId `1`, verifyingContract = token address.
  The contract uses `block.chainid`, which is `1` on mainnet.
- Mint struct: `Mint(address to,uint256 amount,uint256 index)`.
- Nomination struct: `NominateController(address candidate,uint256 nonce)`.
- Permit (ERC-2612, from OpenZeppelin): `Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)`.
- Digest: `keccak256(0x1901 || domainSeparator || keccak256(abi.encode(typehash, ...fields)))`.
  Read it on-chain via `mintDigest(to, amount, index)` /
  `nominateControllerDigest(candidate, nonce)`.
- Signatures: 65 bytes `r || s || v`, low-s (EIP-2), `v ∈ {27, 28}`. High-s
  and malformed signatures are rejected by OpenZeppelin `ECDSA.recover`.
- Amounts: 1 IC base unit = `1e16` wei (18 decimals); `MAX_SUPPLY = 1e24` wei.
- Mint recipe indices are one monotonically increasing sequence assigned by the
  canister; failed signings consume an index, so gaps are legal and reuse is
  rejected.
- Nominations do not use indices. A nomination is bound to `nominationNonce`,
  the controller generation, which moves on every nomination (`nominateController`
  and `nominateControllerWithAuthorization`) and on every `acceptController`.
  A nomination signature is therefore valid at most once, dies with the
  generation it was signed for, and shares no state with mint recipes.
- Role holders are read at execution time: rotating the minter invalidates all
  pending mint recipes (same for the controller).
- All three signatures share one EIP-712 domain (`TAGGR` / `1` / chainId / token
  address) and are separated by typehash, so a permit can never be replayed as a
  mint recipe, a nomination or vice versa.

## Interface notes

- `controller` is the root role: `setMinter`, `nominateController`. Handover is
  two-step (`acceptController` must come from the nominee; a contract nominee
  calls through its own code, like the phase-2 stake contract will).
- `burn(amount)` is self-only: it reduces `totalSupply` and emits
  `Transfer(caller, address(0), amount)`, so explorers and indexers account for
  it. It is the on-chain signal a future L1 → IC return path can verify.
- `minter` signs mint recipes. In phase 1 the minter and controller are the
  canister EOA, which cannot send transactions, so every action flows through
  relayed, EIP-712-signed recipes.
- `nominateControllerWithAuthorization` is reserved for handing the controller
  role to L1 in phase 2; no other role-change signing exists in phase 1.
- Approvals support ERC-2612: `permit(owner, spender, value, deadline, v, r, s)`
  writes the same allowance as `approve`, so a holder can authorise a spender
  (a staking contract, a router) without paying gas. A signed permit stays valid
  until `deadline` and cannot be revoked, only superseded by spending the nonce;
  this is stock ERC-2612 behaviour.
- Invalid signatures never consume state: a mint recipe index is marked used
  only after signature, role and supply-cap checks pass, and a nomination moves
  `nominationNonce` only after the signature verifies.
- A pending controller nomination is harmless: the current controller can
  always replace it, which also moves `nominationNonce` and kills any other
  nomination signature that is still outstanding.
- `nominationNonce()` is public so signers and relayers can read the current
  generation before signing or submitting.

## License

GPL-3.0-only (see `LICENSE`); the OpenZeppelin sources under `lib/` are MIT.
