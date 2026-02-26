# Architecture

## Overview

MyAgent.Trading operates as a three-layer protocol with a strict separation between on-chain financial logic and off-chain AI computation. The protocol is fully non-custodial — users maintain control of their funds at all times through their own exchange API keys and wallets.

## Layer 1: Smart Contract Layer (On-Chain)

All financial operations are executed on Arbitrum One through verified smart contracts:

```
┌──────────────────────────────────────────────────────┐
│                  Arbitrum One                         │
│                                                      │
│  ┌─────────────┐  ┌──────────────┐  ┌─────────────┐ │
│  │  MYA Token   │  │  MYA Vesting  │  │ MYA Staking │ │
│  │  (ERC-20)    │  │  (Linear)     │  │ (Dynamic)   │ │
│  │              │  │              │  │              │ │
│  │ • 500M cap   │  │ • Cliff      │  │ • 5 lock    │ │
│  │ • 20% burn   │  │ • Monthly    │  │   periods   │ │
│  │ • Pausable   │  │ • Revocable  │  │ • Decay APY │ │
│  └──────┬───────┘  └──────────────┘  └─────────────┘ │
│         │                                             │
│  ┌──────▼───────┐                                    │
│  │ MYA Timelock  │                                    │
│  │ (Governance)  │                                    │
│  │ • 24h delay   │                                    │
│  │ • Multi-role  │                                    │
│  └──────────────┘                                    │
└──────────────────────────────────────────────────────┘
```

### Token Economics (MYAToken.sol)
- Fixed supply of 500,000,000 MYA
- Deflationary: 20% of consumed tokens are permanently burned
- Treasury receives 80% of consumed tokens for protocol operations
- AccessControl with PAUSER, MINTER, and BURNER roles

### Vesting (MYAVesting.sol)
- Supports multiple vesting schedules per beneficiary
- Configurable cliff duration and vesting period
- Monthly linear unlock after cliff
- Admin revocation with automatic claim of vested amount

### Staking (MYAStaking.sol)
- 25M MYA reward pool with 10% yearly decay
- Five lock tiers with increasing multipliers (1x to 5x)
- Dynamic APY bounded by configurable min/max limits
- Emergency withdraw functionality

### Governance (MYATimelock.sol)
- Minimum 24-hour delay on all critical operations
- Queue → Execute → Cancel transaction lifecycle
- 7-day grace period for execution
- Role-based access: Proposer, Executor, Canceller

## Layer 2: AI Execution Layer (Off-Chain)

The AI engine operates entirely off-chain and is not included in this repository.

```
┌──────────────────────────────────────────────────────┐
│              AI Execution Engine                      │
│                                                      │
│  ┌───────────────┐  ┌────────────────┐               │
│  │ Market Data    │  │ LLM Providers  │               │
│  │ • Candles      │  │ • Multi-model  │               │
│  │ • Order book   │  │ • Configurable │               │
│  │ • Sentiment    │  │ • Per-agent    │               │
│  └───────┬───────┘  └────────┬───────┘               │
│          │                    │                       │
│  ┌───────▼────────────────────▼───────┐              │
│  │      Signal Generation Engine      │              │
│  │  • 27 Technical Indicators         │              │
│  │  • 7 Built-in Strategies           │              │
│  │  • Risk Management Rules           │              │
│  │  • AI Memory & Learning            │              │
│  └───────────────┬───────────────────┘              │
│                  │                                    │
│          ┌───────▼───────┐                           │
│          │  BUY / SELL /  │                           │
│          │  WAIT Signal   │                           │
│          └───────────────┘                           │
└──────────────────────────────────────────────────────┘
```

Key characteristics:
- **Non-custodial**: Users provide their own exchange API keys
- **Multi-provider**: Supports multiple LLM providers (configurable per agent)
- **Strategy modular**: 7 native strategies + custom strategy builder
- **Memory system**: Behavioral rules derived from trade history

## Layer 3: User Interface

Mobile-first web application providing:
- Agent creation and management dashboard
- Real-time P&L tracking
- Strategy marketplace
- Staking interface
- Token purchase (ICO rounds)

## Execution Flow

```
1. User creates AI agent with strategy + risk parameters
2. Agent runs on configurable cycle (e.g., every 15 minutes)
3. AI Engine fetches market data + indicators
4. LLM generates trading signal (BUY/SELL/WAIT)
5. If actionable signal → order placed via user's exchange API
6. Position managed with TP/SL/Trailing stop
7. MYA tokens consumed per analysis cycle (20% burned)
8. Results tracked in AI memory for behavioral optimization
```

## Non-Custodial Design

The protocol never has access to user funds:

- Exchange API keys are encrypted and stored per-user
- Orders are executed through the user's own exchange account
- Smart contracts only handle MYA token operations
- No fund pooling or shared custody
