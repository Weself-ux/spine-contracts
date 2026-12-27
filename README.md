# spine-contracts

Shared on-chain interfaces, primitives, and the immutable policy executor for
WeSelf on Arc Testnet (chain 5042002).

Any interface shared by two or more WeSelf products lives here; product-specific
implementations live in their own repositories.

## Security model

- `PolicyExecutor` is immutable and never proxied. It holds zero funds and has
  no withdrawal function. Users register rules on-chain (`msg.sender == r.user`)
  with capped, expiring Permit2 allowances.
- At registration, `PolicyExecutor` checks sole ownership via
  `IWeselfVaultFactory.isSoleOwner` and pins `predictVault(subjectId)` in
  storage. At execution, Permit2 moves USDC straight from the user's wallet to
  the pinned vault.
- Authority is asymmetric: granting (`allowFactory`, `setGuardian`, `setDelay`,
  `setDailyLimit`) waits behind a timelock; revoking (`revokeFactory`,
  `clearGuardian`, `pause`) is instant. `renounceOwnership` is disabled. Users
  can call `revokeRule` even while paused or revoke Permit2 directly.

## Layout

```text
contracts/
  executor/
    PolicyExecutor.sol          Immutable rule executor (v1.1)
    TipSplitBatcher.sol         Async co-host tip-split distributor
  interfaces/
    IWeselfVaultFactory.sol     Deterministic CREATE2 vault factory interface
    IYieldStrategy.sol          Strategy adapter interface
    IPayoutSink.sol             On-chain payout sink interface
    IEscrowHook.sol             Non-blocking escrow settlement hook
  primitives/
    TimelockedAdmin.sol         One-way timelock, guardian role, Ownable2Step
    PullPayment.sol             Push-with-pull-fallback for Arc blocklist safety
    ArcDecimals.sol             18dp native <-> 6dp ERC-20 USDC conversion
  reference/
    ReferenceVaultFactory.sol   Reference IWeselfVaultFactory + ReferenceVault (v3)
  test/
    PolicyExecutor.t.sol        56 tests
    TipSplitBatcher.t.sol       8 tests
    TimelockedAdmin.t.sol       26 tests
    ReferenceVaultFactory.t.sol 22 tests
    PullPayment.t.sol           11 tests
    ArcDecimals.t.sol           6 tests
```

## Operations

- Live Arc Testnet addresses, selectors, topics, and gas benchmarks: [DEPLOYMENTS.md](./DEPLOYMENTS.md)
- Timelock runbook, emergency actions, and mainnet ceremony: [RUNBOOK.md](./RUNBOOK.md)
- Measured Arc pitfalls and testing notes: [arc-gotchas](https://github.com/Weself-ux/arc-gotchas)

## Build and test

```bash
forge build
forge test
```

## License

MIT. See [LICENSE](./LICENSE).
