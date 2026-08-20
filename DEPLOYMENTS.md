# DEPLOYMENTS

Arc Testnet, chain id `5042002`. Every address below was taken from broadcast
output, never from simulation. Predicted addresses were computed before the
transaction was sent and confirmed against the receipt.

## Live

| Contract | Address | Tx |
|---|---|---|
| `PolicyExecutor` v1.1 | `0xccAdE206373A5E845E0cdca1b7A7247769771c84` | `0x7529c5924a585339592e7ddd90165b23785a77be762ce348acaef3657cdfddea` |
| `ReferenceVaultFactory` v3 | `0x86CD3841bcE21e588D78F0091f37EA274Df81723` | `0x71cd390a14f1403a9714d4c306cee3304b1f07a55de971c91c781bb07eee6be9` |

Deployer `0x40C7329C3B39EBece3e0883DaF0dd1Eab6F504b7`, nonces 63 and 64.
CREATE addresses derive from deployer and nonce alone -- NOT from bytecode or
constructor args, so an address match proves the key and nonce were right and
says nothing about what code landed. Verify code separately.

### `PolicyExecutor` v1.1

| | |
|---|---|
| Constructor | `(0x40C7329C3B39EBece3e0883DaF0dd1Eab6F504b7, 120, 500000000)` |
| `owner()` | `0x40C7329C3B39EBece3e0883DaF0dd1Eab6F504b7` |
| `guardian()` | `0x40C7329C3B39EBece3e0883DaF0dd1Eab6F504b7` (same key; see RUNBOOK) |
| `delay` | 120 s -- MEASURED, not read: eta minus blockTimestamp on the propose |
| `dailyLimit` | `500000000` = 500.000000 USDC, per user per UTC day |
| Verified by | `guardian()` returning the owner. That function did not exist in v1.0 |

### `ReferenceVaultFactory` v3

No constructor args; deploys its own `ReferenceVault` implementation.
Verified by `bind(bytes32,address)` returning the published test vector --
a selector that did not exist in v2.

### Registered factories

| Factory | Tx | Proposal id |
|---|---|---|
| `0x86CD3841bcE21e588D78F0091f37EA274Df81723` | propose `0xcad3290faab8fddbdce0d84649d84f956c7c0cbbe0203e74b252a6994f17337c` (block 57932861), execute `0x5ac3a7814ed3e621ee0d6c6521ffd24ceb56a612acec34d788064597db049342` (block 57933363) | `0x6f5becb4abc41a5b7fa3260fb122dc8d1964f2aa04f19628c20758df4fa1ca39` |

## Superseded -- do not point anything new at these

| Contract | Address | Status |
|---|---|---|
| `PolicyExecutor` v1.0 | `0xEA21A74ab8bC14542AEc2B4a78Cc5570E2dD433d` | STILL LIVE. Has a keeper, a rule, an allowlisted factory, and a valid Permit2 allowance. Pause it once the new loop is proven |
| `ReferenceVaultFactory` v2 | `0xB64c4ed4271f07977FAC2Dd86fF78db19A6BC0bA` | Superseded by v3 |
| `ReferenceVaultFactory` v1 | `0xD65A1Bed72A66B3a4BdDA0fAb9b112ed47F6f4d1` | Vulnerable, deregistered |
| `Permit2Prober` | `0x2e652eA40062F519909c826EdEdb65e62D63F48C` | Throwaway. Source deleted from this repo |

`0xB624ad...A005` is a PHANTOM -- a predicted address from a failed dry run.
It has never existed. Do not confuse it with `0xB64c4ed4...` above.

## Arc constants

| | |
|---|---|
| USDC ERC-20 (6 dp) | `0x3600000000000000000000000000000000000000` |
| USDC precompile (NO bytecode) | `0x1800000000000000000000000000000000000000` |
| `callFrom` precompile | `0x1800000000000000000000000000000000000003` -- access-controlled; an EOA calling it gets `unauthorized caller` |
| Permit2 | `0x000000000022D473030F116dDEE9F6B43aC78BA3` |
| Multicall3 | `0xcA11bde05977b3631167028862bE2a173976CA11` |
| RPC | `https://rpc.testnet.arc.network` |

`Multicall3From` reaches `callFrom` and preserves the original sender.
Its full address is not recorded here because only a truncated form has been
seen. Do not write a partial address into this file.

## Selectors and topics

| | |
|---|---|
| `allowFactory(address)` | `0x8f5fae62` |
| `revokeFactory(address)` | `0x001189dd` |
| `Proposed(bytes32,uint256)` | `0x0af1f8bc479af80df371c19ac2b486fe8c994a84fd189ecd1f0251be9ae7c1ee` |
| `Executed(bytes32)` | `0xa74c8847d513feba22a0f0cb38d53081abf97562cdb293926ba243689e7c41ca` |
| `FactorySet(address,bool)` | `0xd2d4e3a83ac9d0a9b63090bf351ec30eec27ecd0d7e79ba3b57f1a3ec79a3de7` |
| `DailyLimitSet(uint256,uint256)` | `0xfea4e84ac5d7449769a479158f085ae31a48a05bdbac12e0e7f954ced76894f7` |

## Measured gas

At 21 gwei, gas denominated in USDC.

| Operation | Gas | Cost |
|---|---|---|
| `allowFactory` propose | 50,309 | 0.001056 USDC |
| `allowFactory` execute | 55,599 | 0.001168 USDC |
| Full timelocked registration | 105,908 | **0.002224 USDC** |

## Timelock rehearsal (setDailyLimit, unchanged value)

Proved the two-call flow live at delay=120.

| Call | Tx | Gas |
|---|---|---|
| propose | `0x56e156c507764177e1a6e7179bfcdfa7503eda1bec1874ec088afeae01ff56bb` | 49,946 |
| execute | `0x1cacc5943dfcb42958dc3a8dc5d89934f47e7ba142511c7d9d8193d52e35238b` | 31,451 |

Proposal id `0xfbfd78c4623a0a559c92ce2c95a0c4e4cf330376d249faf5e0c6b3c3866224f9`.
Execute costs LESS than propose: propose does a cold SSTORE, execute does a
delete (refund) plus the setter. Counterintuitive, correct, not a fault.
