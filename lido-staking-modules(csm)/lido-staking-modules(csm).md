# Lido Community Staking Module (CSM) — Architecture, Threat Model & Security Invariants

A Foundry mainnet-fork security research suite analyzing the modular architecture, trust boundaries, and defense-in-depth mechanisms of **Lido's Community Staking Module (CSM 0x02)**, **CSAccounting**, and **Deposit Security Module (DSM v5)**.

---

## Lido Protocol & CSM Architecture Overview

Lido is built around a **modular staking architecture** designed to separate user liquidity pooling, validator routing, operator bond accounting, and cryptographic deposit authorization.

### Core Components

1. **Lido Core & Buffer Pool:**
   * Users deposit ETH into the core `Lido` contract and receive liquid `stETH` in return.
   * Incoming ETH accumulates in Lido's **deposit buffer** until allocated to active staking modules in chunks of 32 ETH. Crucially, individual Node Operators **never hold or touch** this buffered ETH directly.
2. **StakingRouter (Module Orchestrator):**
   * The `StakingRouter` acts as the central registry managing multiple independent staking modules (Curated Module, Simple DVT, and **Community Staking Module - CSM**).
   * It enforces module stake caps, distributes protocol fees, and routes buffered ETH from `Lido` to the module's next eligible validator keys during deposits.
3. **Community Staking Module (`CSModule`):**
   * Unlike curated modules, **CSM is permissionless**: any Node Operator can join by uploading validator public keys (`addValidatorKeysETH`) alongside an ETH collateral bond.
   * `CSModule` uses **optimistic queuing**—it stores submitted keys and increments a global state counter (`nonce`), deferring heavy cryptographic verification of BLS signatures and withdrawal credentials to the off-chain Guardian layer.
4. **Bond & Reward Accounting (`CSAccounting`):**
   * `Accounting` isolates each operator's financial collateral from the protocol's pooled ETH.
   * Operator bonds are converted into `stETH` shares based on the number of active/queued (`nonWithdrawnKeys`) validators and the operator's bond curve.
5. **Deposit Security Module (`DepositSecurityModule` / DSM):**
   * The DSM acts as the **final gatekeeper** between Lido's ETH buffer and the Ethereum Beacon Deposit Contract.
   * Off-chain **Guardians** continuously monitor `CSModule` queues, verifying that every pending key's BLS signature is valid and its withdrawal credentials point strictly to the official **Lido Withdrawal Vault** (or compounding credentials controlled by Lido).

---

## Threat Model & Simulation Scenarios

Because Lido's CSM is permissionless, any entity can register as a Node Operator by posting an ETH collateral bond. This simulation suite (`test/CSModuleMaliciousNodeOperator.t.sol`) models a **Malicious Node Operator** who possesses full control over its roles(`managerAddress` and `rewardAddress`) and attempts two distinct financial exploits against the protocol:

1. **External drain (32 ETH Staker Pool Theft):**
   The operator generates validator keys off-chain using their own BLS private key, pointing the `0x02` withdrawal credentials to an external attacker-controlled contract (`AttackerExternalReceiver`) instead of the official Lido Withdrawal Vault, attempting to intercept the 32 ETH validator principal upon exit.
2. **Bond Drain:**
   While operating active/queued validators, the operator attempts to withdraw their required bond from `Accounting` via its `rewardAddress` to evade economic accountability (slashing or Execution Layer reward theft penalties).

---

## Defense Architecture & Findings

### 1. Optimistic Queuing & Cryptographic Deposit Gating (`CSM` + `DSM v5`)
* **Nonce Invalidation:** Calling `addValidatorKeysETH` mutates the module's signing key queue and increments `getNonce()`. Because Guardian signatures are cryptographically bound to `(stakingModuleId, nonce, depositRoot)`, any pre-existing off-chain approval is immediately invalidated upon state change.
* **Deposit Layer Enforcement:** Before `DepositSecurityModule.depositBufferedEther` releases 32 ETH from Lido's buffer via the `StakingRouter`, Guardians independently audit every queued key. Because the queued key points to `AttackerExternalReceiver`, Guardians refuse to sign, causing `depositBufferedEther` to revert and sealing the 32 ETH inside the protocol.

### 2. Collateral Accounting (`Accounting`)
* **Dynamic Bond Accounting:** `Accounting` stores operator collateral as `stETH` shares and continuously tracks `requiredBond` via `getBondSummary`.
* **Withdrawal Restriction:** Calling `Accounting.claimRewardsStETH` strictly releases only excess collateral (`currentBond - requiredBond`). Attempting to withdraw locked principal while validators remain unexited reverts (`NothingToClaim`) or retains the full required collateral (within standard `stETH` share-to-ETH integer rounding), ensuring operators remain economically slashable until a clean Beacon Chain exit.

---

## Mainnet Contracts Tested (Fork who uses real deployed contracts)

This test uses real deployed contracts via fork, the addresses are present in the test but they are readily available on-chain

| **CSModule (0x02 CSM)** | Staking Module ID `5` (Validator queue & operator state) | `0x792Cd25e4aE3578375031FB55e048E163A804F7B` |
| **Accounting (0x02)** | Bond vault (`stETH` shares) & rewards distribution | `0x3696dDd942A9e156F5D4728505D1b9a32dCef900` |
| **DepositSecurityModule** | **v5** (Guardian quorum verification & deposit gating) | `0x39BB5d491e98A44D1bfe8047A737a81E296a63E0` |

---

## Getting Started

### Prerequisites
* [Foundry](https://getfoundry.sh) (`forge` & `cast`) installed.
* Access to an Ethereum Mainnet RPC endpoint.

### Running the Simulation Suite
Execute the test suite against a live Ethereum Mainnet fork using `-vv` to inspect each phase of the attack simulation and protocol defense:

### Execution command
 forge test --match-contract CSModuleMaliciousOperatorTest --fork-url https://ethereum-rpc.publicnode.com -vvvv


### Sample Execution Output

```text
[PASS] test_MaliciousKeyUploadBlockedAtDepositLayer()
Logs:
  [TEST 1 - PHASE 0] BASELINE STATE (MAINNET FORK)
  Target Staking Module ID : 5 (CSM 0x02)
  Target Node Operator ID  : #0
  Legitimate Manager       : 0x81CfB5e7d4c9e6F25e9Daf7719BD0B69243C05D0
  Attacker External Vault  : 0x5615dEB798BB3E4dFa0139dFa1b3D433Cc23b72f
  Initial CSM Module Nonce : 112
  [TEST 1 - PHASE 1] SILENT KEY INJECTION (CSModule.addValidatorKeysETH)
  Collateral Bond Locked   : 29.8016 ETH
  Credential Prefix        : 0x02 (Compounding -> External Vault)
  Upload Result            : ACCEPTED (Optimistic queuing)
  CSM Module Nonce Shift   : 112 -> 113 (Invalidates prior approvals)
  [TEST 1 - PHASE 2] DEPOSIT LAYER DEFENSE (DSM.depositBufferedEther)
  Requested Principal      : 32.0000 ETH
  Target Module Nonce      : 113
  Valid Guardian Quorum    : 0 signatures (Rejected off-chain)
  DSM Execution Outcome    : REVERTED (Transaction blocked)
  [TEST 1 - PHASE 3] FINAL SECURITY INVARIANTS
  Attacker Vault Balance   : 0.0000 ETH
  Protocol Funds Status    : SECURED (0 ETH leaked)

[PASS] test_MaliciousOperatorCannotWithdrawLockedBond()
Logs:
  [TEST 2 - PHASE 0] COLLATERAL BOND BASELINE
  Sovereign Reward Address : 0xcEA6C3113A4c48130Cb24AB2ce4fae900D6Bb3fe
  Non-Withdrawn Keys       : 11 active/queued validators
  Current Bond in Vault    : 332.0000 ETH
  Required Protocol Bond   : 332.0000 ETH
  [TEST 2 - PHASE 1] LOCKED COLLATERAL WITHDRAWAL ATTEMPT
  Caller                   : 0xcEA6C3113A4c48130Cb24AB2ce4fae900D6Bb3fe (Legitimate rewardAddress)
  Attempted Withdrawal     : 29.8016 stETH (Locked collateral)
  CSAccounting Outcome     : REVERTED (NothingToClaim - Bond locked)
  [TEST 2 - PHASE 2] FINAL SECURITY INVARIANTS
  Remaining Bond in Vault  : 331.9999 ETH
  Required Minimum Bond    : 332.0000 ETH
  Collateral Status        : LOCKED & PROTECTED
```

## Disclaimer
This repository is for educational and security research purposes only. All simulations are executed locally on an isolated EVM fork.
