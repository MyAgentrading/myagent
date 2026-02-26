# MyAgent.Trading — Smart Contracts

**Decentralized AI-Powered DeFi Protocol on Arbitrum**

MyAgent.Trading is a non-custodial, AI-driven trading infrastructure protocol deployed on Arbitrum One. The protocol enables autonomous trading agents powered by artificial intelligence, operating entirely on-chain for settlement while leveraging off-chain AI computation for signal generation.

## Architecture

```
┌─────────────────────────────────────────────────────┐
│                   User Interface                     │
│            https://myagent.trading                   │
└──────────────┬──────────────────────┬────────────────┘
               │                      │
┌──────────────▼──────────┐ ┌────────▼─────────────────┐
│   AI Execution Layer    │ │   Smart Contract Layer    │
│      (Off-Chain)        │ │      (On-Chain)           │
│                         │ │                           │
│ • Signal Generation     │ │ • MYA Token (ERC-20)      │
│ • Market Analysis       │ │ • Vesting Schedules       │
│ • Strategy Processing   │ │ • Staking System          │
│ • Risk Management       │ │ • Timelock Governance     │
│                         │ │ • Treasury Management     │
└─────────────────────────┘ └───────────────────────────┘
```

The protocol is designed with a clear separation of concerns:

- **Smart Contract Layer** handles all financial logic, token economics, vesting, and staking on-chain with full transparency.
- **AI Execution Layer** operates off-chain, generating trading signals through multiple LLM providers and technical analysis. No proprietary AI code is included in this repository.
- **User Interface** provides a mobile-first trading dashboard for managing agents, strategies, and portfolio.

## Token: $MYA

| Property       | Value                                            |
|----------------|--------------------------------------------------|
| Name           | MyAgent Token                                    |
| Symbol         | MYA                                              |
| Standard       | ERC-20                                           |
| Network        | Arbitrum One                                     |
| Total Supply   | 500,000,000 (Hard Cap)                           |
| Decimals       | 18                                               |
| Deflationary   | 20% of consumed tokens are permanently burned    |

### Token Utility

- **Platform fuel**: AI agent operations consume MYA tokens
- **Staking rewards**: Lock MYA to earn yield with multiplier bonuses
- **Tier access**: Token holdings unlock premium features and fee discounts
- **Governance**: Future DAO voting rights

## Deployed Contracts (Arbitrum One)

| Contract        | Address                                      | Verified |
|-----------------|----------------------------------------------|----------|
| MYA Token       | [`0xF0090Eb51a8A1c92cB5a6D3aD594c3c942B58802`](https://arbiscan.io/address/0xF0090Eb51a8A1c92cB5a6D3aD594c3c942B58802) | Yes |
| MYA Vesting     | [`0x4d68e87da680c0429F9475539b352378eB2608CC`](https://arbiscan.io/address/0x4d68e87da680c0429F9475539b352378eB2608CC) | Yes |
| MYA Staking     | [`0xEaa1EDA70923c0aA3FE4C0517210d14F2d5880DA`](https://arbiscan.io/address/0xEaa1EDA70923c0aA3FE4C0517210d14F2d5880DA) | Yes |
| MYA Timelock    | [`0x0FB13Cde9CbaF15693e6c209d1B848f6388f42F8`](https://arbiscan.io/address/0x0FB13Cde9CbaF15693e6c209d1B848f6388f42F8) | Yes |
| MYA Sale (V3)   | [`0xDB8C80dBe364e28e50c71A5e39203E099Aaa201E`](https://arbiscan.io/address/0xDB8C80dBe364e28e50c71A5e39203E099Aaa201E) | Yes |
| Price Oracle    | [`0x5b5a8D07fD8c76364feBAAfBA7c41a9cE54c594D`](https://arbiscan.io/address/0x5b5a8D07fD8c76364feBAAfBA7c41a9cE54c594D) | Yes |
| Deposit Router  | [`0x073De14C2D1E23a69411AC1f983f596E134f6807`](https://arbiscan.io/address/0x073De14C2D1E23a69411AC1f983f596E134f6807) | Yes |

## Contracts

### MYAToken.sol
ERC-20 token with built-in deflationary mechanics. 20% of all consumed tokens are permanently burned, with 80% directed to the protocol treasury. Features AccessControl for role-based permissions, pausability for emergencies, and a hard-capped supply of 500M tokens.

### MYAVesting.sol
Linear vesting contract supporting configurable cliff periods and monthly unlocks. Manages team token vesting (25M MYA over 24 months) and ICO buyer vesting schedules. Includes claim, claimAll, and revocation functionality.

### MYAStaking.sol
Dynamic APY staking with 10% yearly decay model (diminishing emissions from a 25M reward pool). Supports five lock periods (Flexible, 30d, 90d, 180d, 365d) with multipliers up to 5x. APY is bounded between configurable min/max limits.

### MYATimelock.sol
Governance timelock with minimum 24-hour delay on critical operations. Implements queue, execute, and cancel patterns with a 7-day grace period. Ensures transparency for treasury changes, admin transfers, and contract upgrades.

### MYASale.sol
4-round ICO contract supporting USDC and native ETH purchases. Integrates Chainlink ETH/USD price feed with staleness protection and slippage control. Features per-round token caps, per-wallet limits, admin mint for card payments, and unsold token burn.

### MYAPriceOracle.sol
Chainlink-integrated price oracle for MYA/USDC conversion. Includes L2 sequencer uptime verification for Arbitrum safety, price bounds to prevent manipulation, cooldown between updates, and configurable staleness thresholds.

### DepositRouter.sol
Routes user USDC deposits with configurable split between Hyperliquid bridge (for trading) and MYA token purchase (for platform usage). Integrates with the Price Oracle for real-time MYA pricing.

## Security

- All contracts use [OpenZeppelin](https://www.openzeppelin.com/) v5.x battle-tested implementations
- [Chainlink](https://chain.link/) price feeds with staleness and sequencer uptime checks
- Role-based access control (AccessControl / Ownable)
- ReentrancyGuard on all state-changing functions
- Pausable emergency circuit breakers
- Timelock governance for critical admin operations
- No proxy/upgradeable patterns — immutable deployment

### Audit Status

Smart contract audit is planned for Q3 2026. The `audits/` directory will be updated with the full audit report upon completion.

Preliminary security analysis available at: [https://myagent.trading/security](https://myagent.trading/security)

## Build & Test

```bash
npm install
npx hardhat compile
npx hardhat test
```

## Technology Stack

- Solidity ^0.8.20
- Hardhat
- OpenZeppelin Contracts v5.x
- Arbitrum One (Chain ID: 42161)

## Links

| Resource       | URL                                              |
|----------------|--------------------------------------------------|
| Website        | [https://myagent.trading](https://myagent.trading) |
| Documentation  | [https://myagent.trading/whitepaper](https://myagent.trading/whitepaper) |
| Arbiscan Token | [View on Arbiscan](https://arbiscan.io/token/0xF0090Eb51a8A1c92cB5a6D3aD594c3c942B58802) |
| Twitter / X    | [@MyAgentTrading](https://x.com/MyAgentTrading)  |
| Telegram       | [t.me/myagenttrading](https://t.me/myagenttrading) |

## License

MIT License — see [LICENSE](LICENSE)
