# weself/core — spine contracts

Shared on-chain primitives and interfaces for the Weself ecosystem
(Tiplyfi, Parte, Safemi, Jubile).

Ownership rule: any interface consumed by two or more products lives here.
Implementations stay with the product that writes them.

## Contents
- `interfaces/IYieldStrategy.sol` — yield venues (Safemi writes implementations)
- `interfaces/IPayoutSink.sol` — on-chain half of fiat payout rails
- `interfaces/IWeselfVaultFactory.sol` — CREATE2 vault address derivation
- `primitives/TimelockedAdmin.sol` — one-way timelock, instant pause, Ownable2Step
- `primitives/PullPayment.sol` — push-with-pull-fallback for Arc blocklist safety

## Arc facts these encode
- USDC is the native gas asset; native is 18dp, the ERC-20 interface is 6dp
- ERC-20 movements emit two Transfer logs (system `0xffff…fffe` 18dp,
  ERC-20 `0x3600…0000` 6dp); native sends emit only the system log
- Arc's blocklist reverts transfers at runtime — never push without a pull fallback
- Never assert this contract's own balance: native and ERC-20 share one ledger,
  so dust donations would permanently brick an immutable contract
