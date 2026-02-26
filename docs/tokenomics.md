# Tokenomics

## Token Overview

| Property     | Value              |
|--------------|--------------------|
| Name         | MyAgent Token      |
| Symbol       | MYA                |
| Total Supply | 500,000,000        |
| Standard     | ERC-20             |
| Network      | Arbitrum One       |
| Hard Cap     | Yes (no inflation) |

## Supply Distribution

| Allocation     | Percentage | Amount (MYA)  | Purpose                                |
|----------------|------------|---------------|----------------------------------------|
| Public Sale    | 40%        | 200,000,000   | 4-round ICO via MYASale contract       |
| Treasury       | 25%        | 125,000,000   | Operations, development, partnerships  |
| Liquidity      | 15%        | 75,000,000    | DEX liquidity provision                |
| Team           | 5%         | 25,000,000    | 24-month vesting with cliff            |
| Marketing      | 5%         | 25,000,000    | Promotions, campaigns, partnerships    |
| Staking        | 5%         | 25,000,000    | Staking reward pool (decay model)      |
| Referral       | 3%         | 15,000,000    | Referral program rewards               |
| Airdrop        | 2%         | 10,000,000    | Community airdrops                     |

## Vesting Structure

### Team Tokens (5% — 25M MYA)
- **Cliff**: Configurable per schedule (typically 6 months)
- **Vesting**: Linear monthly over 24 months after cliff
- **Mechanism**: MYAVesting.sol with claim functionality
- **Revocable**: Yes, by contract owner (unvested tokens returned)

### ICO Buyer Tokens
- **Round 1**: 6-month vesting, monthly unlock
- **Round 2**: 4-month vesting, monthly unlock
- **Round 3**: 2-month vesting, monthly unlock
- **Round 4**: No vesting (immediate delivery)

Vesting schedules are managed on-chain through MYAVesting.sol, ensuring full transparency and trustless distribution.

## Burn Mechanism

MyAgent implements a deflationary model through the `consumeTokens` function:

```
User spends MYA for AI agent operations
         │
         ├── 20% → Permanently BURNED (removed from supply)
         │
         └── 80% → Sent to TREASURY (protocol operations)
```

- Every AI analysis cycle consumes MYA tokens
- 20% of consumed tokens are burned via ERC-20 `_burn()`
- 80% flows to the treasury for ongoing development
- `totalBurned` is tracked on-chain and publicly verifiable
- As usage grows, circulating supply continuously decreases

## Staking Rewards

The staking system distributes 25M MYA over time using a 10% yearly decay model:

| Year | Approximate Yearly Emission |
|------|-----------------------------|
| 1    | 2,500,000 MYA               |
| 2    | 2,250,000 MYA               |
| 3    | 2,025,000 MYA               |
| 4    | 1,822,500 MYA               |
| 5    | 1,640,250 MYA               |

### Lock Period Multipliers

| Lock Period | Multiplier | Effective APY Boost |
|-------------|------------|---------------------|
| Flexible    | 1.0x       | Base rate           |
| 30 days     | 1.5x       | +50%                |
| 90 days     | 2.0x       | +100%               |
| 180 days    | 3.0x       | +200%               |
| 365 days    | 5.0x       | +400%               |

APY is dynamically calculated based on total staked amount, bounded by configurable minimum (10%) and maximum (200%) limits.

## Tier System

Token holdings determine user tier, unlocking progressive benefits:

| Tier     | MYA Required | Fee Discount |
|----------|-------------|--------------|
| None     | < 1,000     | 0%           |
| Bronze   | 1,000+      | 5%           |
| Silver   | 10,000+     | 10%          |
| Gold     | 50,000+     | 15%          |
| Diamond  | 100,000+    | 20%          |

Tier calculation includes both wallet balance and staked tokens.
