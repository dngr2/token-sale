# Deploying

`script/Deploy.s.sol` deploys **`TokenSaleFactory`** — the one long-lived contract. Individual sales
are **not** deployed by this script: each seller creates their own sale by calling
`factory.createSale(config)`, which makes the caller the sale's owner and wires it with the factory's
current fee config. Deploy the factory once; sellers create sales through it thereafter.

> **Unaudited.** This code has not been audited. Deploy to a public testnet first, exercise the full
> lifecycle (create a sale, fund it, buy, settle, claim/refund, withdraw), and get an independent
> review before any mainnet or value-bearing use.

## Environment variables

| Variable        | Type      | Required | Meaning                                                                                     |
| --------------- | --------- | -------- | ------------------------------------------------------------------------------------------- |
| `PRIVATE_KEY`   | `uint256` | yes      | Deployer key. The deployer becomes the factory **owner** (can update fee config later).     |
| `FEE_BPS`       | `uint256` | no (0)   | Protocol fee in basis points on successful raises. Must be `<= 500` (5%). Defaults to `0`.  |
| `FEE_RECIPIENT` | `address` | no       | Receives protocol fees and creation fees. Defaults to the deployer address.                 |
| `RPC_URL`       | —         | yes      | RPC endpoint for the target network.                                                        |

Put these in a `.env` file (git-ignored) and `source .env`, or pass them inline. **Never commit a key
or a real `.env`.** Prefer a hardware wallet / keystore for anything beyond a throwaway testnet key.

## Testnet first (recommended)

```bash
source .env   # exports PRIVATE_KEY, FEE_BPS, FEE_RECIPIENT, RPC_URL

forge script script/Deploy.s.sol:Deploy \
  --rpc-url "$RPC_URL" \
  --broadcast \
  -vvvv
```

The run logs the deployed factory address, owner, `feeBps`, and `feeRecipient`. Deployment artifacts
are written under `broadcast/` (git-ignored).

## Verification (optional)

Contract verification is not wired into the script. To verify on a block explorer, add the verify
flags to the same command (example for Etherscan-style explorers):

```bash
forge script script/Deploy.s.sol:Deploy \
  --rpc-url "$RPC_URL" \
  --broadcast \
  --verify \
  --etherscan-api-key "$ETHERSCAN_API_KEY" \
  -vvvv
```

Verification depends on the explorer supporting the exact compiler settings in `foundry.toml`
(solc 0.8.26, `via_ir = true`, `evm_version = cancun`, optimizer runs 200). If a network's explorer
does not support `via_ir` verification, verify manually with the standard-JSON input from `forge`.

## After deploying the factory: creating a sale

A seller creates a sale through the deployed factory (not through this script):

1. Call `factory.createSale(config)` with a `TokenSale.SaleConfig`. If a `creationFee` is set on the
   factory, send exactly that as `msg.value`. The caller becomes the sale owner.
2. **Fund the sale**: transfer enough `saleToken` to the new sale contract to cover the hard cap
   (`sale.saleTokensForHardCap()`). Each `buy` reverts (`Underfunded`) unless the contract already
   holds enough sale tokens to cover it, so fund before the window opens.
3. Buyers call `buy(paymentAmount, proof)` during `[startTime, endTime)`.
4. After `endTime`: on success buyers `claim()` and the seller calls `withdrawProceeds()` +
   `withdrawSaleTokens()`; on failure buyers `refund()` and the seller calls `withdrawSaleTokens()`.
