// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";

/**
 * @title MYA Staking — Dynamic APY with Min/Max Bounds
 * @dev Staking contract for MyAgent Trading $MYA token
 *
 * Reward Model: 10% yearly decay (diminishing emissions)
 * - Year 1: ~2.5M MYA, Year 2: ~2.25M, Year 3: ~2.025M, ...
 * - Total pool: 25M MYA
 * - In practice, emissions become negligible after ~50 years
 *
 * APY Bounds:
 * - Minimum APY: 10% (floor, even with many stakers)
 * - Maximum APY: 200% (cap, even as first staker)
 * - Dynamic between bounds based on total staked
 *
 * Lock Period Multipliers:
 * - Flexible: 1.0x
 * - 30 days:  1.5x
 * - 90 days:  2.0x
 * - 180 days: 3.0x
 * - 365 days: 5.0x
 *
 * Admin Features:
 * - recoverRewards: Owner can withdraw undistributed reward tokens
 * - updateMinStake: Owner can change minimum stake amount
 * - updateAPYBounds: Owner can adjust min/max APY
 * - pause/unpause: Emergency controls
 * - recoverTokens: Recover any accidentally sent tokens
 */
contract MYAStaking is Ownable, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    IERC20 public immutable myaToken;

    uint256 public constant REWARD_POOL = 25_000_000 * 1e18;
    uint256 public constant INITIAL_YEARLY_REWARD = 2_500_000 * 1e18;
    uint256 public constant DECAY_RATE = 90;
    uint256 public constant DECAY_DENOMINATOR = 100;
    uint256 public constant PRECISION = 1e18;
    uint256 public constant YEAR_SECONDS = 365 days;
    uint256 public constant MAX_DECAY_YEARS = 80;
    uint256 public constant BASIS_POINTS = 10000;

    uint256 public minStakeAmount = 100 * 1e18;
    uint256 public minAPY = 1000;
    uint256 public maxAPY = 20000;

    enum LockPeriod {
        FLEXIBLE,
        DAYS_30,
        DAYS_90,
        DAYS_180,
        DAYS_365
    }

    struct StakeInfo {
        uint256 amount;
        uint256 rewardDebt;
        uint256 pendingRewards;
        LockPeriod lockPeriod;
        uint256 lockEndTime;
        uint256 stakeTime;
        bool active;
    }

    uint256 public totalStaked;
    uint256 public totalWeightedStaked;
    uint256 public totalRewardsDistributed;
    uint256 public rewardPerWeightedShare;
    uint256 public lastRewardTime;
    uint256 public immutable stakingStartTime;

    mapping(address => StakeInfo[]) public userStakes;
    mapping(LockPeriod => uint256) public lockMultipliers;
    mapping(LockPeriod => uint256) public lockDurations;

    event Staked(address indexed user, uint256 amount, LockPeriod lockPeriod, uint256 stakeIndex);
    event Unstaked(address indexed user, uint256 amount, uint256 rewards, uint256 stakeIndex);
    event RewardsClaimed(address indexed user, uint256 amount, uint256 stakeIndex);
    event EmergencyWithdraw(address indexed user, uint256 amount, uint256 stakeIndex);
    event RewardsRecovered(address indexed owner, uint256 amount);
    event MinStakeUpdated(uint256 oldMin, uint256 newMin);
    event APYBoundsUpdated(uint256 minAPY, uint256 maxAPY);

    constructor(address _myaToken) Ownable(msg.sender) {
        myaToken = IERC20(_myaToken);
        stakingStartTime = block.timestamp;
        lastRewardTime = block.timestamp;

        lockMultipliers[LockPeriod.FLEXIBLE] = 100;
        lockMultipliers[LockPeriod.DAYS_30] = 150;
        lockMultipliers[LockPeriod.DAYS_90] = 200;
        lockMultipliers[LockPeriod.DAYS_180] = 300;
        lockMultipliers[LockPeriod.DAYS_365] = 500;

        lockDurations[LockPeriod.FLEXIBLE] = 0;
        lockDurations[LockPeriod.DAYS_30] = 30 days;
        lockDurations[LockPeriod.DAYS_90] = 90 days;
        lockDurations[LockPeriod.DAYS_180] = 180 days;
        lockDurations[LockPeriod.DAYS_365] = 365 days;
    }

    function _getYearlyReward(uint256 year) internal pure returns (uint256) {
        if (year >= MAX_DECAY_YEARS) return 0;

        uint256 reward = INITIAL_YEARLY_REWARD;
        uint256 base = DECAY_RATE;
        uint256 denom = DECAY_DENOMINATOR;
        uint256 n = year;

        uint256 resultNum = 1;
        uint256 resultDen = 1;
        while (n > 0) {
            if (n % 2 == 1) {
                resultNum *= base;
                resultDen *= denom;
            }
            base *= base;
            denom *= denom;
            n /= 2;
        }

        return (reward * resultNum) / resultDen;
    }

    function _calculatePendingReward() internal view returns (uint256) {
        uint256 fromTime = lastRewardTime;
        uint256 toTime = block.timestamp;
        if (fromTime >= toTime) return 0;

        uint256 totalReward = 0;
        uint256 currentTime = fromTime;

        uint256 iterations = 0;
        while (currentTime < toTime && iterations < MAX_DECAY_YEARS) {
            uint256 elapsedSinceStart = currentTime - stakingStartTime;
            uint256 currentYear = elapsedSinceStart / YEAR_SECONDS;
            if (currentYear >= MAX_DECAY_YEARS) break;

            uint256 yearStart = stakingStartTime + (currentYear * YEAR_SECONDS);
            uint256 yearEnd = yearStart + YEAR_SECONDS;

            uint256 segmentEnd = yearEnd < toTime ? yearEnd : toTime;
            uint256 segmentDuration = segmentEnd - currentTime;

            uint256 yearlyReward = _getYearlyReward(currentYear);
            uint256 segmentReward = (yearlyReward * segmentDuration) / YEAR_SECONDS;

            totalReward += segmentReward;
            currentTime = segmentEnd;
            iterations++;
        }

        return totalReward;
    }

    function _capRewardByAPY(uint256 reward, uint256 timeElapsed) internal view returns (uint256) {
        if (totalStaked == 0 || timeElapsed == 0) return reward;

        uint256 maxRewardByAPY = (totalStaked * maxAPY * timeElapsed) / (BASIS_POINTS * YEAR_SECONDS);

        if (reward > maxRewardByAPY) {
            return maxRewardByAPY;
        }
        return reward;
    }

    function _updateRewards() internal {
        if (totalWeightedStaked == 0) {
            lastRewardTime = block.timestamp;
            return;
        }

        uint256 timeElapsed = block.timestamp - lastRewardTime;
        uint256 reward = _calculatePendingReward();

        reward = _capRewardByAPY(reward, timeElapsed);

        if (totalRewardsDistributed + reward > REWARD_POOL) {
            reward = REWARD_POOL - totalRewardsDistributed;
        }

        if (reward > 0) {
            rewardPerWeightedShare += (reward * PRECISION) / totalWeightedStaked;
            totalRewardsDistributed += reward;
        }

        lastRewardTime = block.timestamp;
    }

    function _getWeightedAmount(uint256 amount, LockPeriod lockPeriod) internal view returns (uint256) {
        return (amount * lockMultipliers[lockPeriod]) / 100;
    }

    function stake(uint256 amount, LockPeriod lockPeriod) external nonReentrant whenNotPaused {
        require(amount >= minStakeAmount, "Below minimum stake");

        _updateRewards();

        uint256 weightedAmount = _getWeightedAmount(amount, lockPeriod);
        uint256 lockEnd = lockPeriod == LockPeriod.FLEXIBLE
            ? 0
            : block.timestamp + lockDurations[lockPeriod];

        userStakes[msg.sender].push(StakeInfo({
            amount: amount,
            rewardDebt: (weightedAmount * rewardPerWeightedShare) / PRECISION,
            pendingRewards: 0,
            lockPeriod: lockPeriod,
            lockEndTime: lockEnd,
            stakeTime: block.timestamp,
            active: true
        }));

        totalStaked += amount;
        totalWeightedStaked += weightedAmount;

        myaToken.safeTransferFrom(msg.sender, address(this), amount);

        emit Staked(msg.sender, amount, lockPeriod, userStakes[msg.sender].length - 1);
    }

    function unstake(uint256 stakeIndex) external nonReentrant {
        require(stakeIndex < userStakes[msg.sender].length, "Invalid stake index");
        StakeInfo storage stakeInfo = userStakes[msg.sender][stakeIndex];
        require(stakeInfo.active, "Stake not active");

        if (stakeInfo.lockPeriod != LockPeriod.FLEXIBLE) {
            require(block.timestamp >= stakeInfo.lockEndTime, "Lock period not ended");
        }

        _updateRewards();

        uint256 weightedAmount = _getWeightedAmount(stakeInfo.amount, stakeInfo.lockPeriod);
        uint256 pending = ((weightedAmount * rewardPerWeightedShare) / PRECISION) - stakeInfo.rewardDebt + stakeInfo.pendingRewards;

        stakeInfo.active = false;
        totalStaked -= stakeInfo.amount;
        totalWeightedStaked -= weightedAmount;

        uint256 totalTransfer = stakeInfo.amount + pending;
        if (totalTransfer > 0) {
            myaToken.safeTransfer(msg.sender, totalTransfer);
        }

        emit Unstaked(msg.sender, stakeInfo.amount, pending, stakeIndex);
    }

    function claimRewards(uint256 stakeIndex) external nonReentrant {
        require(stakeIndex < userStakes[msg.sender].length, "Invalid stake index");
        StakeInfo storage stakeInfo = userStakes[msg.sender][stakeIndex];
        require(stakeInfo.active, "Stake not active");

        _updateRewards();

        uint256 weightedAmount = _getWeightedAmount(stakeInfo.amount, stakeInfo.lockPeriod);
        uint256 pending = ((weightedAmount * rewardPerWeightedShare) / PRECISION) - stakeInfo.rewardDebt + stakeInfo.pendingRewards;
        require(pending > 0, "No rewards to claim");

        stakeInfo.rewardDebt = (weightedAmount * rewardPerWeightedShare) / PRECISION;
        stakeInfo.pendingRewards = 0;

        myaToken.safeTransfer(msg.sender, pending);

        emit RewardsClaimed(msg.sender, pending, stakeIndex);
    }

    function emergencyWithdraw(uint256 stakeIndex) external nonReentrant {
        require(stakeIndex < userStakes[msg.sender].length, "Invalid stake index");
        StakeInfo storage stakeInfo = userStakes[msg.sender][stakeIndex];
        require(stakeInfo.active, "Stake not active");

        _updateRewards();

        uint256 weightedAmount = _getWeightedAmount(stakeInfo.amount, stakeInfo.lockPeriod);
        stakeInfo.active = false;
        totalStaked -= stakeInfo.amount;
        totalWeightedStaked -= weightedAmount;

        myaToken.safeTransfer(msg.sender, stakeInfo.amount);

        emit EmergencyWithdraw(msg.sender, stakeInfo.amount, stakeIndex);
    }

    // View functions

    function pendingReward(address user, uint256 stakeIndex) external view returns (uint256) {
        if (stakeIndex >= userStakes[user].length) return 0;
        StakeInfo storage stakeInfo = userStakes[user][stakeIndex];
        if (!stakeInfo.active) return 0;

        uint256 currentRewardPerShare = rewardPerWeightedShare;
        if (totalWeightedStaked > 0) {
            uint256 timeElapsed = block.timestamp - lastRewardTime;
            uint256 reward = _calculatePendingReward();
            reward = _capRewardByAPY(reward, timeElapsed);
            if (totalRewardsDistributed + reward > REWARD_POOL) {
                reward = REWARD_POOL - totalRewardsDistributed;
            }
            currentRewardPerShare += (reward * PRECISION) / totalWeightedStaked;
        }

        uint256 weightedAmount = _getWeightedAmount(stakeInfo.amount, stakeInfo.lockPeriod);
        return ((weightedAmount * currentRewardPerShare) / PRECISION) - stakeInfo.rewardDebt + stakeInfo.pendingRewards;
    }

    function getUserStakes(address user) external view returns (StakeInfo[] memory) {
        return userStakes[user];
    }

    function getUserStakeCount(address user) external view returns (uint256) {
        return userStakes[user].length;
    }

    function getCurrentYearlyReward() public view returns (uint256) {
        uint256 currentYear = (block.timestamp - stakingStartTime) / YEAR_SECONDS;
        return _getYearlyReward(currentYear);
    }

    function getCurrentAPY(LockPeriod lockPeriod) external view returns (uint256) {
        if (totalWeightedStaked == 0) return maxAPY;

        uint256 yearlyReward = getCurrentYearlyReward();
        uint256 yearlyForWeight = (yearlyReward * lockMultipliers[lockPeriod]) / 100;
        uint256 apy = (yearlyForWeight * BASIS_POINTS) / totalWeightedStaked;

        if (apy < minAPY) return minAPY;
        if (apy > maxAPY) return maxAPY;
        return apy;
    }

    function getStakingInfo() external view returns (
        uint256 _totalStaked,
        uint256 _totalWeightedStaked,
        uint256 _totalRewardsDistributed,
        uint256 _rewardsRemaining,
        uint256 _currentYearlyReward,
        uint256 _stakingStartTime
    ) {
        return (
            totalStaked,
            totalWeightedStaked,
            totalRewardsDistributed,
            REWARD_POOL - totalRewardsDistributed,
            getCurrentYearlyReward(),
            stakingStartTime
        );
    }

    function getLockMultiplier(LockPeriod lockPeriod) external view returns (uint256) {
        return lockMultipliers[lockPeriod];
    }

    function getLockDuration(LockPeriod lockPeriod) external view returns (uint256) {
        return lockDurations[lockPeriod];
    }

    function getAPYBounds() external view returns (uint256 _minAPY, uint256 _maxAPY) {
        return (minAPY, maxAPY);
    }

    function getMinStake() external view returns (uint256) {
        return minStakeAmount;
    }

    // Admin functions

    function recoverRewards(uint256 amount) external onlyOwner {
        uint256 contractBalance = myaToken.balanceOf(address(this));
        uint256 stakedTokens = totalStaked;
        uint256 available = contractBalance > stakedTokens ? contractBalance - stakedTokens : 0;
        require(amount <= available, "Amount exceeds available rewards");

        myaToken.safeTransfer(owner(), amount);
        emit RewardsRecovered(owner(), amount);
    }

    function recoverTokens(address token, uint256 amount) external onlyOwner {
        if (token == address(myaToken)) {
            uint256 contractBalance = myaToken.balanceOf(address(this));
            uint256 stakedTokens = totalStaked;
            uint256 available = contractBalance > stakedTokens ? contractBalance - stakedTokens : 0;
            require(amount <= available, "Cannot withdraw staked tokens");
        }
        IERC20(token).safeTransfer(owner(), amount);
    }

    function updateMinStake(uint256 newMinStake) external onlyOwner {
        require(newMinStake > 0, "Min stake must be > 0");
        require(newMinStake <= 100_000 * 1e18, "Min stake too high");
        uint256 oldMin = minStakeAmount;
        minStakeAmount = newMinStake;
        emit MinStakeUpdated(oldMin, newMinStake);
    }

    function updateAPYBounds(uint256 _minAPY, uint256 _maxAPY) external onlyOwner {
        require(_minAPY < _maxAPY, "Min must be less than max");
        require(_minAPY >= 100, "Min APY at least 1%");
        require(_maxAPY <= 100000, "Max APY at most 1000%");
        minAPY = _minAPY;
        maxAPY = _maxAPY;
        emit APYBoundsUpdated(_minAPY, _maxAPY);
    }

    function updateLockMultiplier(LockPeriod lockPeriod, uint256 multiplier) external onlyOwner {
        require(multiplier >= 100, "Multiplier must be >= 100 (1.0x)");
        require(multiplier <= 1000, "Multiplier must be <= 1000 (10.0x)");
        lockMultipliers[lockPeriod] = multiplier;
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }
}
