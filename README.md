# taggr-ethereum-contracts

Solidity contracts for the TAGGR migration to Ethereum L1. Phase 1 is the
immutable ERC20 plus the one-way IC → L1 bridge; the full design lives in the
taggr repository under `docs/ETHEREUM.md`.

Deployed on Ethereum mainnet at
[`0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2`](https://etherscan.io/address/0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2)
(2026-11-15). The token has no proxy, pause, fees or admin escape hatch — every
change is a token migration.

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

### Deploy TaggrStake

`script/DeployStake.s.sol` deploys the phase-2 stake for the token in
`TAGGR_TOKEN` (mainnet: `0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2`). It needs
`PRIVATE_KEY`, `MAINNET_RPC_URL` and `ETHERSCAN_API_KEY` as above, aborts if
`TAGGR_TOKEN` is not a TaggrToken, and checks the deployed contract's state.

```bash
forge script script/DeployStake.s.sol --rpc-url mainnet               # dry run
forge script script/DeployStake.s.sol --rpc-url mainnet --broadcast --verify
```

The deployer pays gas only (about 1.3M gas, plus 30% headroom in forge's
estimate) and holds no role. Deploying grants the contract nothing. The
handover is three steps:

1. the current controller — the canister EOA, which cannot send transactions —
   signs the EIP-712 nomination `NominateController(<TaggrStake>, nominationNonce)`
   and a relayer submits `nominateControllerWithAuthorization(...)` on the token;
2. anyone calls `TaggrStake.acceptTokenController()`, which makes the stake the
   token controller and bumps `epoch`, voiding every nomination opened before it;
3. later, once a live nomination is at least `HANDOVER_DELAY` old and backed by
   `HANDOVER_APPROVAL_PERCENT` of `totalActive`, anyone calls
   `handOverController(id)` and the nominee accepts on the token.

Step 3 cannot happen while `totalActive` is zero, so staking has to start first.

Re-verify later:

```bash
forge verify-contract <STAKE_ADDRESS> src/TaggrStake.sol:TaggrStake \
  --chain 1 \
  --constructor-args "$(cast abi-encode 'constructor(address)' 0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2)"
```

### Deployment record

| Item         | Value                                                                                             |
| ------------ | ------------------------------------------------------------------------------------------------- |
| Address      | `0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2`                                                       |
| Tx           | `0x55491e1e514d9116371fc2317ecf3c5fadd2a52ec2bf1aa490afc050dbed535b`                               |
| Block        | 26420255 (2026-11-15)                                                                              |
| Deployer     | `0x916960a5cFB352253a22883A8Ba9743cf73E4Bdc` (nonce 0, key retired after deployment)               |
| Constructor  | `(0xd00cDDAE8f15A5C5E802Ec0B278d8C264D465E0d, 0xd00cDDAE8f15A5C5E802Ec0B278d8C264D465E0d)`         |
| Gas          | 1,468,142 @ 0.1953 gwei = 0.000287 ETH                                                             |
| forge        | 1.8.5, solc 0.8.37, optimizer 200 runs, cancun, ipfs bytecode hash                                  |
| Verification | Etherscan `Pass - Verified`, Sourcify submitted                                                    |

Reproducibility was checked against the deployment: the creation transaction
input equals `out/TaggrToken.sol/TaggrToken.json` `bytecode` byte for byte plus
the 64-byte ABI-encoded constructor arguments. The on-chain runtime code
differs from the artifact only in the constructor-set immutables of
OpenZeppelin `EIP712` (`_cachedThis`, `_cachedChainId`,
`_cachedDomainSeparator`, `_hashedName`, `_hashedVersion`, `_name`,
`_version`), which artifacts zero out.

### TaggrStake deployment record

| Item         | Value                                                                                             |
| ------------ | ------------------------------------------------------------------------------------------------- |
| Address      | `0xfA0497D6f79b2c5E0861b65460248e3427862c42`                                                       |
| Tx           | `0x18d5c799f76513dda4858a174f9b1e3d09d56cd58a9efecd45cd93c7fe7a00c2`                               |
| Block        | 26570571                                                                                           |
| Deployer     | `0x916960a5cFB352253a22883A8Ba9743cf73E4Bdc` (nonce 1)                                             |
| Constructor  | `(0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2)`                                                     |
| Gas          | 1,312,230 @ 0.2015 gwei = 0.000264 ETH                                                             |
| Size         | 5,819 B runtime, 5,986 B initcode                                                                  |
| Verification | Etherscan `Pass - Verified`, Sourcify job `aa1c6207-500a-4af8-b289-51526b104060`                   |

On-chain runtime code equals the artifact byte for byte except the `token`
immutable, `wasController()` is false, `epoch()` is 0, `nominationCount()` is
0, `totalLocked()` and `totalActive()` are 0, and `released()` is false: the
deployment grants the contract nothing. Note that the first `--verify` attempt
right after broadcast failed with `Unable to locate ContractCode` because the
RPC had not indexed the address yet; re-running `forge verify-contract` a few
seconds later succeeded.

### Public proof links

Deployment, source and role values, independently checkable:

- Contract: <https://etherscan.io/address/0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2>
- Token page: <https://etherscan.io/token/0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2>
- Contract creator: <https://etherscan.io/address/0x916960a5cFB352253a22883A8Ba9743cf73E4Bdc>
- Deployment tx: <https://etherscan.io/tx/0x55491e1e514d9116371fc2317ecf3c5fadd2a52ec2bf1aa490afc050dbed535b>
  — `Success`, block 26420255, gas 1,468,142, contract creation; the decoded
  input data is the constructor args, i.e. the minter and controller below.
- Verified source: <https://etherscan.io/address/0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2#code>
  — `Pass - Verified`, solc 0.8.37, optimizer 200 runs, cancun. The same tab
  lists the constructor arguments and the contract creator.
- GitHub: <https://github.com/TaggrNetwork/contracts/blob/main/src/TaggrToken.sol>
  and <https://github.com/TaggrNetwork/contracts/blob/main/script/Deploy.s.sol>
- Raw, no JavaScript needed:
  <https://raw.githubusercontent.com/TaggrNetwork/contracts/main/src/TaggrToken.sol>,
  <https://raw.githubusercontent.com/TaggrNetwork/contracts/main/script/Deploy.s.sol>
- Role values: <https://etherscan.io/address/0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2#readContract>
  → `minter()` and `controller()`, both `0xd00cDDAE8f15A5C5E802Ec0B278d8C264D465E0d`;
  `pendingController()` is zero and `nominationNonce()` is 0. Etherscan has no
  per-getter anchor, so scroll to the entry. Without an explorer:

  ```bash
  cast call 0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2 'minter()(address)' --rpc-url mainnet
  cast call 0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2 'controller()(address)' --rpc-url mainnet
  ```

TaggrStake, deployed 2026-12-06:

- Contract: <https://etherscan.io/address/0xfA0497D6f79b2c5E0861b65460248e3427862c42>
- Deployment tx: <https://etherscan.io/tx/0x18d5c799f76513dda4858a174f9b1e3d09d56cd58a9efecd45cd93c7fe7a00c2>
  — `Success`, block 26570571, contract creation.
- Verified source: <https://etherscan.io/address/0xfA0497D6f79b2c5E0861b65460248e3427862c42#code>
- GitHub: <https://github.com/TaggrNetwork/contracts/blob/main/src/TaggrStake.sol>
  and <https://github.com/TaggrNetwork/contracts/blob/main/script/DeployStake.s.sol>
- State: <https://etherscan.io/address/0xfA0497D6f79b2c5E0861b65460248e3427862c42#readContract>
  → `token()` is the token above, `wasController()` false, `epoch()` 0,
  `nominationCount()` 0, `released()` false. Explorer-free:

  ```bash
  cast call 0xfA0497D6f79b2c5E0861b65460248e3427862c42 'token()(address)' --rpc-url mainnet
  cast call 0xfA0497D6f79b2c5E0861b65460248e3427862c42 'wasController()(bool)' --rpc-url mainnet
  ```

### Known compiler warning

Etherscan flags `YulOptimizerKnowledgeBaseStaleBookkeeping` on the deployed
contract. It is the only known bug in solc 0.8.37 (introduced 0.8.19, fixed in
0.8.38), severity low, condition `yulOptimizer: true`. `via_ir` is off, so the
legacy evmasm pipeline is used and only inline assembly that references no
Solidity variables or functions can be affected; the only such block is
OpenZeppelin's `ECDSA.recoverCalldata` assembly. Triggering it additionally
requires a reassigned base pointer whose old and new values compute locations
that coincide at runtime — the token has no such code shape, so the deployment
was kept rather than redeployed on 0.8.38 (supply is 0 and nothing holds the
token yet; a redeploy now would also change the address, since the deployer
nonce is spent). Revisit when bumping the pinned toolchain.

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
