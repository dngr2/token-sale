# Pitch

**Launch a token sale in one transaction — and earn on every raise.**

Projects run presales/IDOs constantly, and most reach for ad-hoc, unaudited sale contracts. This is a
clean, standard-patterns crowdsale you can ship as a product:

- **Fair by construction** — fixed price, hard-cap-enforced, soft-cap refund. If a raise falls short,
  every buyer gets their money back automatically; no fee is taken on a failed sale.
- **Buyer protection built in** — per-wallet limits, optional Merkle allowlist, and optional linear
  vesting with a cliff to prevent day-one dumps.
- **A revenue model, not just a contract** — the factory takes a **bounded** protocol fee
  (≤ 5%) from each successful raise, plus an optional flat creation fee. Every sale a project runs
  earns the protocol.
- **Trustworthy** — fee-on-transfer-safe accounting, reentrancy-guarded value movement, exactly-once
  claim/refund/withdraw, and a stateful invariant suite proving payment and token conservation across
  the full lifecycle.

Deploy the factory, set your fee, and every project that launches a sale through it becomes recurring
protocol revenue.
