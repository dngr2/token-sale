# Token Sale

A fixed-price **token sale / crowdsale** (presale / IDO) in Solidity, plus a factory that deploys
sales and earns a bounded protocol fee on funds raised. The design goal is a sale a buyer can trust
without trusting the seller: the contract's guarantees, not the operator's goodwill, protect the funds.

## Why this one

Most presale contracts ask buyers to trust that the seller funded the tokens, will honor a failed
raise, and can't quietly drain the pot. This contract turns each of those into a checked property:

- **Claim and refund are mutually exclusive — provably.** After `endTime` the sale settles once and
  for all: `raised` is frozen, so exactly one of `succeeded()` / `failed()` is permanently true. A
  buyer can `claim()` (success) **or** `refund()` (failure), never both, and neither path can flip
  back. A stateful invariant (`invariant_paymentConservation`) checks that everything paid in is
  always either still escrowed, refunded, or released to seller+fee — never double-spent.
- **The sale can't sell tokens it doesn't hold.** Every `buy` reverts (`Underfunded`) unless the
  contract already holds enough `saleToken` to cover `soldTokens` after the purchase. The funded
  balance can only grow during the window, and on success `withdrawSaleTokens` leaves exactly
  `soldTokens` behind — so claims are always fully covered. Enforced by
  `invariant_saleTokenConservation` and `invariant_noOverClaim`.
- **Refund-on-soft-cap-fail.** If the raise ends below `softCap`, every buyer reclaims their full
  payment via `refund()` and **no fee is taken**; the seller recovers all sale tokens. Falling short
  costs a buyer nothing.
- **Fee-on-transfer-safe payment accounting.** The payment pull credits the buyer the delta actually
  received (`balanceOf` before/after), so a fee-on-transfer payment token can never over-credit a
  buyer or break conservation. (The `saleToken` is assumed standard / non-rebasing.)
- **No admin path to buyer funds.** The seller (owner) can only `withdrawProceeds()` (proceeds minus a
  bounded fee, and only after the sale succeeds) and `withdrawSaleTokens()` (only tokens the sale does
  not owe buyers). There is no owner function that touches buyer contributions before settlement or
  that reaches refundable funds on a failed sale.

## Feature summary

- **Fixed price** — buyers pay an ERC20 `paymentToken` for a project's ERC20 `saleToken` at a fixed,
  scaled price (`tokensOut = paymentIn * 1e18 / price`).
- **Soft / hard cap** — succeeds only if `raised >= softCap`; a buy that would push `raised` past
  `hardCap` reverts (no partial fills).
- **Purchase vesting** — on success, purchased tokens vest linearly with an optional cliff
  (`vestCliff` / `vestDuration`); zero params mean instant claim at end.
- **Allowlist** — optional Merkle-root allowlist (`allowlistRoot = 0` for a public sale).
- **Per-wallet limits** — `minPerWallet` / `maxPerWallet` on cumulative contribution.
- **Protocol fee** — on success the seller receives `raised - fee`; a bounded fee (`feeBps <= 500`,
  i.e. 5%) goes to the fee recipient. No fee on failure.
- **`claimFor(address)`** — permissionless claim that delivers a buyer's vested tokens **to the buyer**
  (never the caller), for automated / batched distribution without touching custody.

## Contracts

| Contract                   | Purpose                                                              |
| -------------------------- | ------------------------------------------------------------------- |
| `src/TokenSale.sol`        | A single fixed-price sale with caps, refund-on-fail and vesting.    |
| `src/TokenSaleFactory.sol` | Deploys sales wired with the factory fee config; indexes by creator.|

Sales are created through the factory. Standard patterns throughout: OpenZeppelin `SafeERC20`,
`ReentrancyGuard`, `Ownable`, `Math.mulDiv`, `MerkleProof`; custom errors, events, NatSpec, and
checks-effects-interactions on every value movement. Claim / refund / withdraw are each exactly-once.

## Usage

Deploy the factory once (see [DEPLOY.md](DEPLOY.md)), then each seller creates and funds a sale:

```solidity
// 1. Seller creates a sale via the factory (becomes its owner).
TokenSale.SaleConfig memory config = TokenSale.SaleConfig({
    saleToken: address(saleToken),
    paymentToken: address(usdc),
    price: 0.5e18,          // payment base units per 1e18 sale-token base units
    softCap: 300e18,
    hardCap: 1000e18,
    minPerWallet: 1e18,
    maxPerWallet: 400e18,
    startTime: uint64(block.timestamp + 1 hours),
    endTime: uint64(block.timestamp + 1 days),
    vestCliff: 2 days,
    vestDuration: 10 days,
    allowlistRoot: bytes32(0)   // 0 = public sale
});
address sale = factory.createSale(config);   // payable: send factory.creationFee() if set

// 2. Seller funds the sale to cover the hard cap, before it opens.
saleToken.transfer(sale, TokenSale(sale).saleTokensForHardCap());

// 3. Buyers purchase during the window.
TokenSale(sale).buy(paymentAmount, new bytes32[](0));   // proof array for allowlisted sales

// 4a. On success: buyers claim vested tokens; seller withdraws.
TokenSale(sale).claim();                 // or claimFor(buyer)
TokenSale(sale).withdrawProceeds();      // owner only, proceeds - fee
TokenSale(sale).withdrawSaleTokens();    // owner only, unsold remainder

// 4b. On failure (raised < softCap): buyers refund; seller recovers all tokens.
TokenSale(sale).refund();
TokenSale(sale).withdrawSaleTokens();    // owner only, full balance, no fee taken
```

## Tests

```bash
forge test
```

**57 tests, all passing** — unit coverage of window / per-wallet / hard-cap / allowlist enforcement,
success + vesting, failure + refund, fee-on-transfer accounting, the dust-buy guard, `claimFor`, the
view set, and factory wiring / fees; plus a stateful **invariant suite** that drives full random
lifecycles and asserts:

- `invariant_paymentConservation` — payment conservation: escrowed + refunded + proceeds + fee equals
  everything paid in.
- `invariant_saleTokenConservation` — sale-token conservation: escrowed + claimed + seller-recovered
  equals what was funded.
- `invariant_noOverClaim` — no buyer is ever credited more than they purchased, and total claimed
  never exceeds `soldTokens`.
- `invariant_failedSaleNothingClaimable`, `invariant_saleStateConsistent`, `invariant_feeSplitExact`.

### Gas

From this repo's own `forge test --gas-report` (solc 0.8.26, `via_ir`, optimizer runs 200); numbers
are gas, and vary with call state:

| Function   | Median | Avg   |
| ---------- | ------ | ----- |
| `buy`      | 27344  | 31967 |
| `claim`    | 28734  | 31416 |
| `claimFor` | 29744  | 32515 |
| `refund`   | 33166  | 31100 |

A committed `.gas-snapshot` tracks per-test gas so regressions show up in diffs.

## Notes on rigor

A v2 pass over the originally shipped contracts fixed a real bug: a **dust buy** whose payment rounded
down to zero sale tokens (`tokensFor(received) == 0` at a high price) previously took the payment yet
credited nothing claimable. It now reverts `ZeroAmount`, with a regression test that fails without the
guard. The same pass added `claimFor`, the view set (`saleState`, `refundable`, `userInfo`), and the
extended invariants above.

## Status

**Unaudited.** This code has not been audited or formally verified. Do not use it with real value
without an independent security review. See [DEPLOY.md](DEPLOY.md) for testnet-first deployment.

## License

MIT
