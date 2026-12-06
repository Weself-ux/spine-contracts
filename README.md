# weself/core — Spine Contracts

Shared on-chain primitives, interfaces, and the immutable policy executor for
the Weself ecosystem (**Tiplyfi · Parte · Safemi · Jubile · Spine**) on Arc.

> **Ownership rule:** Any interface consumed by two or more products lives here.
> Implementations stay with the product that writes them.

## Architecture & Security Model

- **`PolicyExecutor` is immutable and never proxied.** It holds zero funds and
  has no withdrawal function. Users register rules on-chain (`msg.sender == r.user`)
  and grant capped, self-expiring Permit2 allowances.
- **Destination pinning:** At rule registration, the executor verifies sole
  ownership via `IWeselfVaultFactory.isSoleOwner` and pins `predictVault(subjectId)`
  in storage. At execution, Permit2 moves USDC directly from the user's wallet to
  the pinned destination.
- **Asymmetric authority:** Granting authority (`allowFactory`, `setGuardian`,
  `setDelay`, `setDailyLimit`) is timelocked; removing authority (`revokeFactory`,
  `clearGuardian`, `pause`) is instant. `renounceOwnership` is disabled. Users
  can always call `revokeRule` (even while paused) or revoke Permit2 directly.

## Repository Layout

```text
contracts/
  executor/
    PolicyExecutor.sol          Immutable rule executor (v1.1)
    TipSplitBatcher.sol         Immutable async co-host tip-split distributor (T3)
  interfaces/
    IWeselfVaultFactory.sol     Deterministic CREATE2 vault factory contract
    IYieldStrategy.sol          Yield venue abstraction (Safemi implements)
    IPayoutSink.sol             On-chain half of fiat/off-chain payout rails
    IEscrowHook.sol             Non-blocking escrow telemetry & settlement hook
  primitives/
    TimelockedAdmin.sol         One-way timelock, guardian role, Ownable2Step
    PullPayment.sol             Push-with-pull-fallback for Arc blocklist safety
    ArcDecimals.sol             18dp native <-> 6dp ERC-20 USDC conversion
  reference/
    ReferenceVaultFactory.sol   Reference IWeselfVaultFactory + ReferenceVault (v3)
  test/
    PolicyExecutor.t.sol        56 tests
    TipSplitBatcher.t.sol       8 tests (incl. conservation & blocklist fuzz)
    TimelockedAdmin.t.sol       26 tests
    ReferenceVaultFactory.t.sol 22 tests
    PullPayment.t.sol           11 tests
    ArcDecimals.t.sol           6 tests
```

## Operations & Deployments

- Live Arc Testnet addresses, selectors, topics, and gas benchmarks: [`DEPLOYMENTS.md`](./DEPLOYMENTS.md)
- Timelock procedure, emergency actions, and mainnet ceremony: [`RUNBOOK.md`](./RUNBOOK.md)
- Verified Arc technical findings, pitfalls, and testing standards: see the standalone **`arc-gotchas`** repository.

## Development

```bash
forge test
```

## License

MIT — see [`LICENSE`](./LICENSE).
