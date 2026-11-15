# Etherscan token info

Fields for `Update Token Info` on the token page:
<https://etherscan.io/token/0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2>

The form is filled in a browser under an Etherscan login; it cannot be
submitted from the repo. Review takes days.

## Fields

| Field           | Value                                                                              |
| --------------- | ---------------------------------------------------------------------------------- |
| Project name    | TAGGR                                                                              |
| Contract        | `0xDEc2121f501d7CB6f318cC7eA7c4f5fda67Db7D2`                                        |
| Official website| https://6qfxa-ryaaa-aaaai-qbhsq-cai.icp.net                                        |
| Official email  | x@taggr.link                                                                       |
| Logo            | https://6qfxa-ryaaa-aaaai-qbhsq-cai.icp.net/_/raw/apple-touch-icon.png             |
| GitHub          | https://github.com/TaggrNetwork                                                    |

Description:

> TAGGR is a decentralised social network running on the Internet Computer.
> TAGGR is its ERC-20 token on Ethereum L1: 1,000,000 fixed supply, 18 decimals,
> immutable — no proxy, no pause, no admin escape hatch. Verified source:
> github.com/TaggrNetwork/contracts

Deliberately left out: X/Twitter and OpenChat. Discord and Telegram do not
exist. The app's own `twitter:creator` meta in the taggr repo is unaffected by
this sheet.

## Evidence

- website: the taggr repo defines no custom domain; the IC gateway
  `6qfxa-ryaaa-aaaai-qbhsq-cai.icp.net` serving the PWA is the canonical one.
  Checked live: app, `manifest.json` and the logo all return 200.
- logo: `taggr/src/frontend/assets/apple-touch-icon.png`, 512x512 PNG
  (grayscale, brand colour `#cbcbbc`). The manifest labels it 180x180 and
  200x200, which is stale but harmless.
- do not submit `/_/raw/logo.png` or `/_/raw/logo.min.svg`: both respond with
  HTML rather than an image.
- description facts: `name`/`symbol` = TAGGR, `decimals` = 18,
  `MAX_SUPPLY` = 1e24 read from the deployed contract; source verified on
  Etherscan and Sourcify.

## Other registries

Not part of the Etherscan page and not done here: token lists (`logoURI`
entries, what MetaMask/Rabby/Uniswap consume), Trust Wallet
`blockchains/ethereum/assets/<address>/info.json`, CoinGecko/CMC listing
forms, and EIP-747 `wallet_watchAsset` in the app. Each is keyed by the
contract address; none of them feeds Etherscan.
