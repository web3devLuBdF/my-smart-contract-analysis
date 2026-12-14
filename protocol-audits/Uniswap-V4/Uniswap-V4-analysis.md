# Uniswap v4 — Price Manipulation & Range Fee Isolation Verification

An independent smart contract security and mathematical verification suite built with **Foundry**, executing directly against the live **Uniswap v4 `PoolManager` singleton on Ethereum Mainnet** via fork testing—with **zero external dependencies**.

---

## 1. Uniswap v4 Architecture & Core Mechanics

Unlike earlier Automated Market Makers that spread liquidity uniformly from zero to infinity across separate pool contracts, **Uniswap v4** combines a concentrated liquidity engine with a unified singleton contract architecture.

### How Concentrated Liquidity Works
In a traditional constant-product market maker, most deposited capital sits idle far away from the current market price. Uniswap v4 solves this capital inefficiency through **concentrated liquidity**: instead of funding the entire price curve, liquidity providers (LPs) choose specific upper and lower price boundaries—called **ticks**—within which their tokens are actively used to facilitate trades.

Because liquidity is concentrated into narrow price intervals rather than diluted across all possible prices, the pool achieves far greater market depth around the active price with the same amount of capital. As trades occur and the price moves within an active interval, the pool behaves like a local constant-product curve. Whenever the price crosses a tick boundary into an adjacent interval, the protocol automatically updates the active liquidity to reflect only the positions covering that new price range. If the market price moves outside an LP's chosen range, their position becomes inactive and stops earning trading fees until the price returns within their boundaries.

### Singleton Design & Flash Accounting
At the smart contract level, Uniswap v4 replaces the traditional factory-and-pair model with a single immutable **`PoolManager` singleton contract** (`0x000000000004444c5dc75cB358380D2e3dE08A90` on Ethereum Mainnet) that holds the state and balances of all pools.

Rather than transferring ERC-20 tokens back and forth during every intermediate step of a swap or liquidity update, Uniswap v4 relies on **Flash Accounting** powered by Ethereum's Transient Storage (`EIP-1153`). When a caller interacts with the `PoolManager` through an `unlock` callback, all token credits and debts are tracked temporarily in transient slots and netted out at the very end of the transaction. Before execution finishes, the `PoolManager` enforces that every single token delta has been settled; if even one wei remains unaccounted for, the entire transaction reverts atomically.

### Modular Hooks & Oracle Separation
To keep the core `PoolManager` lean and gas-efficient, Uniswap v4 removes built-in historical TWAP price oracles from the core contract and delegates custom pool behavior to external **Hook** contracts. Hooks can intercept pool lifecycle events (such as swaps or liquidity modifications) to implement dynamic fees, custom accounting, or external oracle tracking, while their permissions are strictly sandboxed to their specific pool via bitmasks encoded in the hook's deployment address. Inside the core contract itself, swap safety relies directly on concentrated curve geometry, discrete tick boundary transitions, and caller-defined price limits.

---

## 2. Specific Verification: Two-Layer Defense Against Price & Fee Manipulation

This repository models a two-stage adversarial scenario against the live **Ethereum Mainnet `ETH / USDC (0.05%)` pool** (`fee = 500`, `tickSpacing = 10`, `hooks = address(0)`) to demonstrate how Uniswap v4's internal math defeats price manipulation across two consecutive layers.

### Layer 1 — Geometric Defense: Why Deep Price Manipulation Becomes Prohibitively Costly

In a classic AMM, the product of the two token reserves always remains constant, which means a pool can never completely run out of either token regardless of how far the price moves. In Uniswap v4, because liquidity is concentrated between a lower and an upper price boundary, the constant-product curve is shifted by adding two virtual reserve offsets—one proportional to the upper price bound and one proportional to the lower price bound. In practical terms, this virtual padding allows the real token balance inside a position to hit zero right as the market price reaches the edge of its range.

This geometry defends the pool against deep price manipulation in two ways:
1. **Accelerating Slippage (Curve Steepening):** Because the curve bends sharply as one reserve shrinks, every unit of token bought makes the next unit more expensive. Pushing the price further requires exponentially more capital for smaller price movements.
2. **Liquidity Concentration Multiplier:** The amount of capital needed to shift the price by a given percentage is directly proportional to the active liquidity depth in that range. Because LPs concentrate their capital tightly around the current market price, the curve acts like a heavy wall that resists displacement.

To verify this behavior on Ethereum Mainnet, the test executes **two identical `1,000,000 USDC` upward swap tranches** back-to-back and measures how much ETH each tranche acquires and how many ticks it shifts the price:

| Capital Tranche (`USDC -> ETH`) | ETH Acquired (`wei`) | Tick Displacement (`Δtick`) | Marginal Efficiency Loss |
| :--- | :--- | :--- | :--- |
| **Tranche 1 (`1,000,000 USDC`)** | `526,563,914,689,708,595,529` (~526.56 ETH) | `+4,980` ticks | Baseline |
| **Tranche 2 (`1,000,000 USDC`)** | `363,663,803,517,462,803,805` (~363.66 ETH) | `+2,925` ticks | **-30.94% ETH output / -41.26% tick shift** |

The second `1,000,000 USDC` tranche acquires nearly **31% less ETH** and moves the price **41% fewer ticks** than the first tranche, confirming that pushing the price deeper rapidly drains the attacker's capital.

---

### Layer 2 — Accounting Defense: How Boundary Crossing Prevents Out-of-Range Fee Leakage

Because pushing the price far along the curve is too expensive, an adversary's fallback strategy is a **surgical boundary-crossing attack** around a narrow concentrated range:
1. Open a tight concentrated position around the current market tick.
2. Execute a swap to push the price just below the lower boundary, exiting the range.
3. Generate heavy external swap volume (`250 ETH` + `300,000 USDC`) strictly **outside** the range to inflate the pool's global fee counter.
4. Push the price back across the lower boundary into the range and attempt to claim fees from that external volume.

**Why this fails mathematically:**
Uniswap v4 never calculates a position's rewards directly from the pool's global fee counter. Instead, it determines the fees earned inside a range by taking the **total fees generated across the entire pool** and subtracting all fees generated **below the lower boundary** and **above the upper boundary**.

Whenever the market price crosses a tick boundary, the protocol updates that boundary's outside fee tracker by subtracting its previous recorded value from the pool's current global fee total. Because of this mirror subtraction, whenever the price sits below a position's lower boundary, every external swap adds the exact same fee increment to both the pool's global total and the region below the range. When the protocol subtracts the outside region from the global total to find the fees earned inside the range, those two identical increments cancel each other out completely—leaving the position's accrued fees frozen at zero while out of range, even after the price re-enters.

| Lifecycle Checkpoint | Measured On-Chain Metric | Mainnet Fork Value | Verification Outcome |
| :--- | :--- | :--- | :--- |
| **Exit Phase (`-150 ETH`)** | ETH fees accrued while crossing out | `3,155,214,502,249 wei` | Harvested & reset via `modifyLiquidity(..., 0)` |
| **External Volume (`-250 ETH` out-of-range)** | Pool global fees inflated externally | `250 ETH` traded below `rangeLower` | Completely isolated from position |
| **Re-entry Phase (`+600k USDC`)** | New ETH fees accrued after re-entering | **`0 wei`** | **Zero external ETH fee leakage (`assertEq == 0`)** |

---

## 3. Repository Structure

```text
├── src/
│   └── IUniswapV4Mainnet.sol                  # Minimal standalone interfaces & types (zero external deps)
├── test/
│   └── UniswapV4PriceAndRangeDefense.t.sol    # Mainnet fork verification suite
└── README.md
```

---

## 4. How to Reproduce

### Prerequisites
* [Foundry](https://getfoundry.sh) (`forge`)

### Run the Verification Suite
```bash
forge test --match-contract UniswapV4PriceAndRangeDefenseTest --fork-url https://ethereum-rpc.publicnode.com -vvvv
```
