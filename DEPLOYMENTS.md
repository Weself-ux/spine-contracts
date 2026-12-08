# DEPLOYMENTS

Arc Testnet, chain id `5042002` (`0x4CEF52`). Every Spine address below was taken
from broadcast output, never from simulation. Predicted addresses were computed
before the transaction was sent and confirmed against the receipt.

## Live — Spine

| Contract | Address | Tx |
|---|---|---|
| `PolicyExecutor` v1.1 | `0xccAdE206373A5E845E0cdca1b7A7247769771c84` | `0x7529c5924a585339592e7ddd90165b23785a77be762ce348acaef3657cdfddea` |
| `TipSplitBatcher` v1.0 | `0x00D7771d4ddb60Da2EAd156C9c131942dA62A8b8` | `0x08858493b28364b6d8045ef2c096231f4b4e63e31b2ee43068a87779624cde1d` |
| `ReferenceVaultFactory` v3 | `0x86CD3841bcE21e588D78F0091f37EA274Df81723` | `0x71cd390a14f1403a9714d4c306cee3304b1f07a55de971c91c781bb07eee6be9` |

Deployer `0x40C7329C3B39EBece3e0883DaF0dd1Eab6F504b7`, nonces 63 and 64.
CREATE addresses derive from deployer and nonce alone -- NOT from bytecode or
constructor args, so an address match proves the key and nonce were right and
says nothing about what code landed. Verify code separately.

> Note: `idFor(bytes32,address)` and `bind(bytes32,address)` live on each vault
> factory, never on `PolicyExecutor`. Binding is per-factory, permissionless, and
> idempotent.

### `PolicyExecutor` v1.1

| | |
|---|---|
| Constructor | `(0x40C7329C3B39EBece3e0883DaF0dd1Eab6F504b7, 120, 500000000)` |
| `owner()` | `0x40C7329C3B39EBece3e0883DaF0dd1Eab6F504b7` |
| `guardian()` | `0x40C7329C3B39EBece3e0883DaF0dd1Eab6F504b7` (same key on testnet; see RUNBOOK) |
| `delay` | `120` s -- MEASURED, not read: `eta - blockTimestamp` on the propose receipt |
| `dailyLimit` | `500000000` = 500.000000 USDC, per user per UTC day |
| Active keeper | `0xe8207182feE17FB5C6F0297aE7cCD0BAD6b8C7e6` (`setKeeper` tx `0xbc9d8b1184d812becd71464c47cda1c3379af12d2baafe420feca62c16e975df`) |
| Verified by | `guardian()` returning the owner (function did not exist in v1.0) |

### `TipSplitBatcher` v1.0 (T3 Async Co-Host Tip-Splitting)

| | |
|---|---|
| Constructor | `(0x40C7329C3B39EBece3e0883DaF0dd1Eab6F504b7, 120, 500000000)` |
| `owner()` | `0x40C7329C3B39EBece3e0883DaF0dd1Eab6F504b7` |
| `delay()` | `120` s |
| `dailyLimit()` | `500000000` = 500.000000 USDC per creator per UTC day |
| `payoutToken()` | `0x3600000000000000000000000000000000000000` (Arc USDC ERC-20, 6 dp) |
| Active keeper | `0xe8207182feE17FB5C6F0297aE7cCD0BAD6b8C7e6` (`setKeeper` tx `0x6e69d47271dcf49c2bc709e5b1d2504b5b2069b1e8c0afc845dcf587dde49d2c`, block `75910297`; `keepers() == true`) |
| Fault isolation | Per-recipient `PullPayment` fallback (`claim()`) prevents one blocked co-host from stalling other co-hosts |

### `ReferenceVaultFactory` v3

No constructor args; deploys its own `ReferenceVault` implementation (with
`withdrawTo(address)`). Verified by `bind(bytes32,address)` returning the
canonical chain-verified test vector (`0x853537b2b565467d15dfeb22b03d80a899d228b0cab2947933b424b677e0fb29`).

### Registered Factories on `PolicyExecutor` v1.1

| Factory | Registration Txs / Blocks | Proposal Id | Status |
|---|---|---|---|
| `ReferenceVaultFactory` v3 `0x86CD3841bcE21e588D78F0091f37EA274Df81723` | propose `0xcad3290faab8fddbdce0d84649d84f956c7c0cbbe0203e74b252a6994f17337c` (57932861), execute `0x5ac3a7814ed3e621ee0d6c6521ffd24ceb56a612acec34d788064597db049342` (57933363) | `0x6f5becb4abc41a5b7fa3260fb122dc8d1964f2aa04f19628c20758df4fa1ca39` | Allowlisted; end-to-end loop proven |
| `SafemiFactory` v2.1 `0x7DC7A5fee8001638A87E7a451B706bD7d3847E03` | propose `0xf710e7b24667797bcca3bc9c7875d66306b2e3ea93088fd9592ca7b8c160552e` (75711080), execute `0xf07a2caefb27a41bbba9d223f3ae97e606d8ad8cc35a6adc270292748375faef` (75711473) | `0xcc1aae74d460aa88e8e36b996c6872e767e8919d9490718740ab92f05e87a802` | **Allowlisted** (`_syncFlex` v2.1; old SafeMi v2.0 `0xCC62763B...` revoked in tx `0x417317c5...`, block 75711053) |
| `PersonalVaultFactory` v2 `0xeb835aB92C27ebb141BAd371306f80EbfD89C7b6` | propose `0x986f45bd1fc64f5d4b4532a2daaabb273ba37a89263c74e27d0b01ffa48abc85` (75711095), execute `0xb7185633cce00242374c25cc49feb2c4c30ca7a632ac0a63221497f189fac320` (75711500) | `0x01aa55fa349efa7fe4387b217fbefe4c2c005375bb559ad86dc397541a3e8cf2` | **Allowlisted** (locked impl + `_syncFlex`) |

### Proven End-to-End Auto-Save Loop (v1.1 + ReferenceVaultFactory v3)

| Artifact | Value |
|---|---|
| Creator wallet | `0xBcB1192526aFCC7De0171D253761BdfEdba12195` |
| `subjectId` (bound) | `0xce393e7f0930d5a4e83630a3e25be4aa1e2de98ef3e33133e32defe8e99016b0` |
| `bind` tx | `0x2bff8481b24b30c19903f902c61d5df210f59e480a5733ee37c1914a76b4ab79` (block 58084859, 46,953 gas) |
| Pinned vault | `0xb8b7B659B75993f10bdFfBf69D713ede5412CF8f` |
| `ruleHash` | `0x8c60bbeb83fe0a110579c92d8fb8dc3b960ee0ac99c89e23e8071dea4d49bac2` |
| `registerRule` tx | `0xcbea65790538943fbd7664fb68b86eb6d3628a19421f3d0d4239e1b2eb842fbf` (block 58086097, 87,680 gas) |
| Permit2 `approve` tx | `0x4bacc07a8f525090117651ff8e6167992c23dd71738a055bdc2c782ebcf800a6` (block 58092726) |
| Test tip tx (`TipRouter` v1.1) | `0x69b0728032ea9d30f739731be6288cee11c219cc54bd831b513b84804b9f55e6` (block 58094631, 85,100 gas; 1 USDC gross, 0.94 net) |
| Keeper `execute` tx | `0x1dd0c6939a7b1cb6d3a76635d2c463e5e8cad6c8f7c1667cac2dd1da273e20e3` (222,775 gas; `94000` 6dp = 0.094 USDC) |
| Verified vault balance | `balanceOf(0xb8b7B659B75993f10bdFfBf69D713ede5412CF8f)` = `94000` (0.094 USDC) |

## Live — Sibling Ecosystem Contracts (Arc Testnet)

### Tiplyfi

| Contract / Account | Address | Notes |
|---|---|---|
| `TipRouter` v1.1 | `0x707BBFCE1Ca35e72Bd40B1B6671b0807896a2f98` | Block 55179516; `Tipped` trigger source |
| Tiplyfi Treasury (Circle DCW) | `0x0fB13B58737D522Ee9DAd2D3539dA95cBb3a5530` | **Valid EIP-55 checksum (`...3539dA95c...`).** Never use the lowercase-`a` spelling (`...3539da95c...`) |

### Safemi v2.1 (Arc Testnet)

| Contract | Address | Notes |
|---|---|---|
| `SafemiFactory` v2.1 | `0x7DC7A5fee8001638A87E7a451B706bD7d3847E03` | Allowlisted on `PolicyExecutor` v1.1 (`_syncFlex` active) |
| `SafemiVault` impl v2.1 | `0x90648228574C537e6bcfC7aAC73f54750999D3E5` | |
| `SafemiYieldPool` v2.1 | `0xe2a92Aac8625E0Cf470C226949020a8c1bC35fc5` | |
| `SimulatedYieldStrategy` v2.1 | `0x499bbC9c1608e24eB01C089E5b77a9Dcf6f4dB3c` | |

### Parte v2

| Contract | Address | Notes |
|---|---|---|
| `GroupVaultFactory` v2 | `0x1D1945CDaC2F72a1E4a70258729dBE8FEf904674` | Block 58374151; `isSoleOwner` always false (never allowlisted for standing rules) |
| `GroupVault` impl v2 | `0x05f839c529Ac7FdD76192D5f1E0B690aBE25716E` | |
| `PersonalVaultFactory` v2 | `0xeb835aB92C27ebb141BAd371306f80EbfD89C7b6` | Allowlisted on `PolicyExecutor` v1.1 (locked impl + `_syncFlex`) |
| `PersonalVault` impl v2 | `0x1570f2f8DEcf4E610d8F3A4C3b1Ca1B9565e08ad` | `initialised() == true` verified on-chain |
| `ClaimReceiverFactory` | `0xdC471109b629372Fe9A345d6AbcD73af8F1D9C71` | P1 Invite-Before-Pay ghost-creditor claim receiver factory |
| `ClaimReceiver` impl | `0x987c0ac5A80e0B21c80dA4ecFAc0cC62265eedEC` | `initialised() == true` verified on-chain |

## Superseded / Abandoned -- Do Not Point Anything New At These

| Contract | Address | Status |
|---|---|---|
| `PolicyExecutor` v1.0 | `0xEA21A74ab8bC14542AEc2B4a78Cc5570E2dD433d` | **PAUSED** (tx `0xa17792e3...`, block 75709280; `paused() == true`) |
| `SafemiFactory` v2.0 | `0xCC62763B033b8f52523c25f41c7D9DcECE3150E7` | **REVOKED** on `PolicyExecutor` v1.1 (tx `0x417317c5...`, block 75711053; lacked `_syncFlex`) |
| `PersonalVaultFactory` v1 | `0x0b9F3b19B7993311C6dE1f71831998DcF7d5588b` | Superseded by v2 (unlocked impl + lacked `_syncFlex`) |
| `ReferenceVaultFactory` v2 | `0xB64c4ed4271f07977FAC2Dd86fF78db19A6BC0bA` | Superseded by v3 (v2 vault had no `withdrawTo`; 0.094 test USDC unrecoverable) |
| `ReferenceVaultFactory` v1 | `0xD65A1Bed72A66B3a4BdDA0fAb9b112ed47F6f4d1` | Vulnerable (`NotBound` missing), deregistered |
| `Permit2Prober` | `0x2e652eA40062F519909c826EdEdb65e62D63F48C` | Throwaway probe; source deleted |
| `TipRouter` v1.0 | `0xb8BEb5F544143754072Ac715C7573B36ffcbd2aF` | Superseded by v1.1 (blocklist-escrow evidence `pendingWithdrawals` is on v1.0) |
| `SafemiFactory` v1 | `0xB61C8649253fB13215AC8FE6445DEA4219De175F` | Abandoned (squattable salt); also superseded v1 impl/pool/strategy |
| `GroupVaultFactory` v1 | `0x02e76aFE28055Dea0532aeC8659cC8BA748751a8` | Abandoned (squattable salt) |
| **PHANTOM** | `0xB624ad165c3698C79822e4c0aF385e219fB3A005` | **NEVER EXISTED.** Predicted address from a failed dry run; do not confuse with `0xB64c4ed4...` |

## Arc Testnet Constants

| | |
|---|---|
| Chain ID | `5042002` (`0x4CEF52`) |
| RPC | `https://rpc.testnet.arc.io` *(legacy `rpc.testnet.arc.network` failed DNS Dec 2026)* |
| USDC ERC-20 (6 dp, has bytecode) | `0x3600000000000000000000000000000000000000` |
| USDC precompile (no bytecode) | `0x1800000000000000000000000000000000000000` |
| `callFrom` precompile | `0x1800000000000000000000000000000000000003` (access-controlled; unauthorized callers revert `unauthorized caller`) |
| System `Transfer` emitter (18 dp) | `0xfffffffffffffffffffffffffffffffffffffffe` |
| Permit2 | `0x000000000022D473030F116dDEE9F6B43aC78BA3` |
| Multicall3 | `0xcA11bde05977b3631167028862bE2a173976CA11` |
| `Multicall3From` | `0x522fAf9A91c41c443c66765030741e4AaCe147D0` (routes through `callFrom`, preserves `msg.sender`; `aggregate3Value` absent) |
| Memo (ABI unpublished) | `0x5294E9927c3306DcBaDb03fe70b92e01cCede505` (do not integrate on a guess) |
| Blocklisted test address | `0x70997970C51812dc3A010C7d01b50e0d17dc79C8` |

## Selectors and Event Topics

| | |
|---|---|
| `allowFactory(address)` | `0x8f5fae62` |
| `revokeFactory(address)` | `0x001189dd` |
| `setDailyLimit(uint256)` | `0xb20d30a9` |
| `Proposed(bytes32,uint256)` | `0x0af1f8bc479af80df371c19ac2b486fe8c994a84fd189ecd1f0251be9ae7c1ee` |
| `Executed(bytes32)` (admin) | `0xa74c8847d513feba22a0f0cb38d53081abf97562cdb293926ba243689e7c41ca` |
| `FactorySet(address,bool)` | `0xd2d4e3a83ac9d0a9b63090bf351ec30eec27ecd0d7e79ba3b57f1a3ec79a3de7` |
| `DailyLimitSet(uint256,uint256)` | `0xfea4e84ac5d7449769a479158f085ae31a48a05bdbac12e0e7f954ced76894f7` |
| `RuleRegistered(...)` (v1.1, with `destination`) | `0xea809572e169283db6a3373668e2ced7f1a8d10643263d1e583160bc720ec938` |
| `Bound(bytes32,bytes32,address)` | `0x00a4025b9fba73c261143a2ff32a914ee67fc5beca312e5b8809886ca901f5bd` |

## Measured Gas

Gas units are stable; USDC cost varies with floating gas price (~21 gwei observed).

| Operation | Gas | Approx. Cost @ 21 gwei |
|---|---|---|
| `allowFactory` propose | 50,309 | 0.001056 USDC |
| `allowFactory` execute | 55,599 (55,636 Safemi) | 0.001168 USDC |
| Full timelocked registration | 105,908 | **0.002224 USDC** |
| `setDailyLimit` propose / execute | 49,946 / 31,451 | — |
| `bind` | 46,953 | — |
| `registerRule` (v1.1, 2-slot `RuleState`) | 87,680 | — |
| Permit2 `approve` | 47,374 | — |
| `setKeeper` | 47,832 | — |
| `tip` (`TipRouter` v1.1) | 85,100 | — |
| Keeper `execute` (cold, deploys vault) | 222,775 | ~0.00468 USDC |
| Keeper `execute` (warm, prior measurement) | 129,903–134,415 | ~0.0027–0.0028 USDC |

## Timelock Rehearsal (`setDailyLimit`, unchanged value)

Proved the two-call flow live at `delay = 120`:

| Call | Tx | Gas |
|---|---|---|
| propose | `0x56e156c507764177e1a6e7179bfcdfa7503eda1bec1874ec088afeae01ff56bb` | 49,946 |
| execute | `0x1cacc5943dfcb42958dc3a8dc5d89934f47e7ba142511c7d9d8193d52e35238b` | 31,451 |

Proposal id `0xfbfd78c4623a0a559c92ce2c95a0c4e4cf330376d249faf5e0c6b3c3866224f9`.
Execute costs LESS than propose: propose does a cold SSTORE, execute does a
delete refund plus the setter. Counterintuitive, correct, not a fault.
