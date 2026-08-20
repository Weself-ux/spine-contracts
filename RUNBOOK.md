# RUNBOOK

Written from observed behaviour on Arc testnet, not from source. Every claim
here was produced by running the command and reading the receipt.

Testnet runs `delay = 120`. Mainnet will run `delay = 48 hours`. The FLOW is
identical; only the wait changes. That is why testnet does not run `delay = 0`
-- at zero the entire two-call structure is invisible and the first time you
would ever see it is at mainnet with real keys.

## The one behaviour that surprises everyone

A timelocked call SUCCEEDS AND DOES NOTHING the first time.

`status 1`, gas spent, a `Proposed` log, and the state unchanged. It is not a
failure and there is no error to read. The only way to tell a proposal from an
execution is the logs: `Proposed` alone means proposed; `Executed` plus the
setter's own event means it took effect.

Timelocked: `allowFactory`, `setDelay`, `setDailyLimit`, `setGuardian`.
NOT timelocked: `revokeFactory`, `clearGuardian`, `pause`, `unpause`,
`setKeeper`, `cancelProposal`. Granting authority waits; removing it never does.

## Compute the proposal id BEFORE you send

The id is `keccak256(msg.data)` -- selector plus ABI-encoded arguments. You
need it for `etaOf` and for `cancelProposal`, and there is no on-chain
enumeration of pending proposals. Reconstructing it later from scrollback is
not a procedure.

    cast calldata "allowFactory(address)" 0x86CD3841bcE21e588D78F0091f37EA274Df81723
    cast keccak <the calldata from above>

Record the id in your change log with the date and the reason. An alert with
no matching log entry means the key is compromised.

## Propose, wait, execute

1. Send the call. Expect ONE log, `Proposed`, topic1 = the id you computed.
   The data field is the eta as a unix timestamp.
2. Wait until eta. Calling early reverts `TooEarly(eta)`.
3. Send the IDENTICAL call. Byte-identical -- one changed argument is a
   different id and starts a fresh clock instead of executing.
4. Expect TWO logs: `Executed` clearing the proposal, then the setter's event.

Guards that sit inside a timelocked function DO NOT RUN on the proposing call,
because the modifier returns before the body. `allowFactory` checks
`code.length` and probes `predictVault` -- neither fires until execution. So
proposing `allowFactory(<an EOA>)` succeeds silently and reverts `NotAContract`
a full delay later. Only `nonZeroAddress` fires at propose time; it is placed
before `timelocked` deliberately.

## The stale trap

A proposal is executable from eta until eta + `GRACE_PERIOD` (14 days). Past
that it reverts `Stale` FOREVER and `proposedAt` is never cleared -- that exact
call is permanently blocked. Re-proposing does not help; the id is the same.

The only way out is `cancelProposal(id)`, which needs the id computed from the
original calldata. `etaOf(id)` returns 0 when nothing is pending and the eta
when something is, so it tells you whether a call is blocked before you try it.

## Emergency

| Situation | Action | Waits? |
|---|---|---|
| Compromised factory | `revokeFactory(addr)` | No. Works while paused |
| Anything else urgent | `pause()` | No. Halts ALL products' auto-save |
| Resume | `unpause()` | No, but owner only -- never the guardian |
| Compromised guardian key | `clearGuardian()` | No |
| Stolen owner key, proposal seen | `pause()` then `cancelProposal(id)` | No |

`revokeRule` is deliberately NOT pausable: a user must always be able to
withdraw authority, including while the system is halted. A user's other
kill switch is revoking their Permit2 allowance, which needs nothing from us.

`renounceOwnership()` reverts `RenounceDisabled()` for everyone. On an
immutable contract it would zero the owner and destroy pause, factory
revocation and keeper rotation with no recovery path.

## Guardian

`guardian` is set to the owner at construction, so today it changes nothing.
It becomes real protection only when that key lives on DIFFERENT HARDWARE from
the owner key -- not necessarily a second person.

The guardian may only ever REDUCE authority: `pause` and `revokeFactory`.
Never `unpause`, never `allowFactory`, never a parameter. A compromised
guardian key can cost availability, never continuity, and can never move a
unit of money.

## Mainnet ceremony

1. Deploy the bytecode that has been live on testnet -- NOT "identical
   bytecode" to the current testnet deployment, which is a different thing and
   was the wording in the original plan.
2. `setDelay(48 hours)`. One-way: delay can only increase once non-zero.
3. Deploy the Safe multisig.
4. `transferOwnership(safe)` then `acceptOwnership()` from the Safe.
5. VERIFY the deployer holds no role -- four reads, no writes: `owner()` is
   the Safe, `pendingOwner()` is zero, `guardian()` is not the deployer,
   `keepers(deployer)` is false.
6. Verify on the explorer and publish the addresses.

Steps 3-5 go together; step 4 needs the Safe from step 3. The mainnet key is
generated on the day, in a clean session, and never touches the build machine.

STEP 5 USED TO READ "renounce the deployer EOA". That was wrong and dangerous.
`Ownable2Step` already removes the old owner at step 4, so renouncing would
either revert or -- in the failure case where ownership had not transferred --
zero the owner of an immutable contract. It is now a verification, not an
action, and `renounceOwnership` reverts regardless.
