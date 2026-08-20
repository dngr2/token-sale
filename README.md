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

43 tests: window / per-wallet / hard-cap / allowlist enforcement, success + vesting, failure +
refund, fee-on-transfer accounting, factory wiring & fees, and a stateful invariant suite
(payment and sale-token conservation, nothing claimable in a failed sale, exact fee split).

## License

MIT
