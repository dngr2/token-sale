# Pitch

**A presale a buyer can join without trusting the seller.**

Projects run presales/IDOs constantly, and most reach for ad-hoc, unaudited sale contracts where the
buyer has to trust that the seller funded the tokens, will honor a failed raise, and can't drain the
pot. This crowdsale turns each of those into a property the contract enforces — and that a stateful
invariant suite checks across full random lifecycles.

## What makes it different

- **Claim or refund, never both — provably.** After the sale ends it settles once: `raised` is frozen,
  so exactly one of success/failure is permanently true. A buyer claims tokens (success) or reclaims
  payment (failure), and neither path can flip back or double-spend.
- **Can't oversell.** Every buy reverts unless the contract already holds enough sale tokens to cover
  it, so claims are always fully funded — the seller can't take money for tokens that aren't there.
- **Refund on soft-cap fail, no fee.** If a raise falls short, every buyer gets their full payment back
  and the protocol takes nothing. Falling short costs the buyer nothing.
- **Fee-on-transfer-safe accounting** and **no admin path to buyer funds**: the seller can only take
  bounded proceeds after success and unsold tokens — never buyer contributions or refundable balances.

## The business

The factory takes a **bounded** protocol fee (≤ 5%) from each successful raise, plus an optional flat
creation fee. Deploy the factory once, set your fee, and every project that launches a sale through it
becomes recurring protocol revenue.

## Honest status

Unaudited, standard OpenZeppelin patterns, 57 passing tests including a stateful invariant suite
(payment conservation, sale-token conservation, no over-claim). Not yet audited or deployed to
mainnet — get an independent review before value-bearing use.
