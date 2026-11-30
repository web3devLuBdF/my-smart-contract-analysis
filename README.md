# my-smart-contract-audits

Smart contract security portfolio: independent audits on real-world protocols, vulnerability analysis. Focuses on deep analysis enhanced by the AI, secure architecture, execution flow and Foundry PoCs. Highlights secure coding practices, explaining potential consequences on currently safe code if certain measures had not been implemented.

---

## 📊 Portfolio Overview

### 📖 Protocol Deep-Dives & Integration Simulations
Analysis of secure, battle-tested protocols to demonstrate a deep understanding of complex business logic, economic vectors, and integration mechanics using Mainnet Forking.

#### 🔹 Aave V4 — Next-Gen Lending Architecture
* **Core Focus:** Hub & Spoke Liquidity Model, Cross-Chain Isolation Safety, Unified Liquidity Layer
* **Simulation Stack:** Foundry (Mainnet Forking, Advanced Integration Testing)
* **Status:** [Read Deep-Dive Analysis](./protocol-reviews/aave-v4/)

#### 🔹 Lido Staking Modules (CSM) — Permissionless Validator Security & Bond Accounting
* **Core Focus:** Deposit Security Module (DSM) Guardian Gating, Optimistic Key Queuing & Nonce Invalidation, stETH Collateral Encumbrance
* **Simulation Stack:** Foundry (Ethereum Mainnet Forking, Insider Threat & Invariant Testing)
* **Status:** [Read Deep-Dive Analysis](./protocol-reviews/lido-csm/)

---

## 🛠️ Tech Stack & Tooling

I leverage industry-standard security tools and development frameworks to perform deep reviews and automated testing:
* **Frameworks:** Foundry (Solidity testing, fuzzing & mainnet fork simulations)
* **Methodology:** Deep-dive analysis enhanced by the AI

---

## 📁 Repository Structure

```text
└── protocol-reviews/
    ├── aave-v4/
    │   ├── src/
    │   │   └── interfaces/
    │   │       └── InterfacesForTest.sol
    │   └── test/
    │       └── HubAndSpokeExploitTest.t.sol
    └── lido-staking-modules(csm)/
        ├── src/
        │   └── interfaces/
        │       └── InterfacesForTest.sol
        └── test/
            └── CSModuleMaliciousNodeOperator.t.sol
```
