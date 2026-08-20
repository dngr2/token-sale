# Token Sale

A production-quality fixed-price **token sale / crowdsale** (presale / IDO) in Solidity, plus a
factory that deploys sales and earns a bounded protocol fee on funds raised.

- **Fixed price** — buyers pay an ERC20 `paymentToken` for a project's ERC20 `saleToken` at a fixed,
  scaled price (`tokensOut = paymentIn * 1e18 / price`).
- **Soft / hard cap** — the sale succeeds only if it raises at least `softCap`; buys that would push
  `raised` past `hardCap` revert (no partial fills).
- **Refund on fail** — if the soft cap is not reached, buyers reclaim their full payment and no fee is
  taken; the seller recovers all sale tokens.
- **Purchase vesting** — on success, purchased tokens vest linearly with an optional cliff
  (`vestCliff` / `vestDuration`); zero params mean instant claim at end.
- **Allowlist** — optional Merkle-root allowlist (`allowlistRoot = 0` for a public sale).
- **Protocol fee** — on success the seller receives `raised - fee`; a bounded fee (`feeBps <= 500`,
  i.e. 5%) goes to the fee recipient. No fee on failure.

## Design notes

- **Payment is ERC20, not native ETH**, to avoid value-transfer edge cases. The payment pull is
  **fee-on-transfer safe**: buyers are credited the amount actually received. The `saleToken` is
  assumed to be a standard (non fee-on-transfer, non-rebasing) ERC20.
- **Hard-cap rule:** a buy that would cross the hard cap **reverts** rather than being partially
  filled, so buyers always get exactly what they paid for or nothing.
- The seller must **fund** the sale with enough sale tokens to cover purchases before/at start;
  each buy checks the contract holds enough and reverts (`Underfunded`) otherwise.
- Standard patterns: OpenZeppelin `SafeERC20`, `ReentrancyGuard`, `Ownable`, `Math.mulDiv`,
  `MerkleProof`; custom errors, events, NatSpec, checks-effects-interactions on all value movement.
- Claim / refund / withdraw are each **exactly-once** and cannot double-spend.

## Contracts

| Contract               | Purpose                                                                 |
| ---------------------- | ----------------------------------------------------------------------- |
| `src/TokenSale.sol`        | A single fixed-price sale with caps, refund-on-fail and vesting.    |
| `src/TokenSaleFactory.sol` | Deploys sales wired with the factory fee config; indexes by creator. |

## Lifecycle

1. **Deploy & fund** — deploy a `TokenSale` (directly or via `TokenSaleFactory.createSale`); the
   seller transfers sale tokens to cover the hard cap.
2. **Buy** — during `[startTime, endTime)` buyers call `buy(paymentAmount, proof)`; per-wallet
   min/max and (if set) the allowlist are enforced.
3. **Settle** — after `endTime`:
   - **Success** (`raised >= softCap`): buyers `claim()` vested tokens; seller `withdrawProceeds()`
     (gets `raised - fee`, fee to recipient) and `withdrawSaleTokens()` (unsold remainder).
   - **Failure** (`raised < softCap`): buyers `refund()`; seller `withdrawSaleTokens()` (all tokens);
     no fee.

## Test

```bash
forge test
```

57 tests: window / per-wallet / hard-cap / allowlist enforcement, success + vesting, failure +
refund, fee-on-transfer accounting, dust-guard, `claimFor`, view set, factory wiring & fees, and a
stateful invariant suite (payment and sale-token conservation, no over-claim, nothing claimable in a
failed sale, exact fee split).

## Deep dive (v2): hardening + claimFor + views

A second security/optimization/feature pass over the shipped contracts.

- **Security review** — verified the two highest-value properties hold: **claim vs refund are mutually
  exclusive** (`raised` is frozen after `endTime`, so exactly one of `succeeded()`/`failed()` is
  permanently true), and **seller funding always covers claims** (each buy requires
  `balanceOf >= soldTokens`, the balance can only grow during the sale, and `withdrawSaleTokens`
  leaves exactly `soldTokens` on success). No double-claim/refund, no proceeds-on-failure, no
  unsold+proceeds double-dip. No exploitable bug found.
- **Hardening (real fix)** — a dust buy whose payment rounds down to **zero** sale tokens
  (`tokensFor(received) == 0` at a high price) previously took the payment yet credited nothing and
  could never be claimed. It now reverts `ZeroAmount`. Regression-tested (fails without the guard).
- **`claimFor(address)`** — permissionless claim that delivers a buyer's vested tokens **to the
  buyer** (never the caller); enables automated/batched distribution without touching custody.
- **View set** — `saleState()` (`Pending`/`Active`/`Succeeded`/`Failed`), `refundable(buyer)`, and a
  bundled `userInfo(buyer)` for frontends.
- **Gas** — `claim`/`claimFor` cache `claimed[buyer]` to drop a redundant SLOAD on the hot path.
- **Tests** — 57 total (was 43): dust-guard regression, `claimFor` (delivery/vesting/terminal-state),
  the view set, plus extended invariants (no over-claim, `claimFor` wired into conservation,
  `saleState` consistency). Mutation-checked on the dust guard and the vesting math.

## License

MIT
