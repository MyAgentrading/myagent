// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";

/**
 * @title MYA Token Vesting
 * @dev Manages token vesting schedules for team tokens (25M MYA, 24-month vesting)
 *
 * Features:
 * - Monthly linear vesting after start time
 * - Multiple vesting schedules per user
 * - Claim function for users to withdraw unlocked tokens
 * - Admin can create/revoke vesting schedules
 * - Pausable for emergencies
 * - Emergency withdraw for owner
 * - Configurable cliff period
 */
contract MYAVesting is Ownable, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    IERC20 public myaToken;
    address public saleContract;

    struct VestingSchedule {
        uint256 totalAmount;
        uint256 claimed;
        uint256 startTime;
        uint256 cliffDuration;
        uint256 vestingMonths;
        bool exists;
        bool revoked;
    }

    mapping(address => mapping(uint256 => VestingSchedule)) public vestingSchedules;
    mapping(address => uint256) public userScheduleCount;
    mapping(address => uint256) public userTotalPurchased;

    uint256 public totalVested;
    uint256 public totalClaimed;
    uint256 public totalRevoked;

    event VestingScheduleCreated(
        address indexed beneficiary,
        uint256 indexed scheduleId,
        uint256 amount,
        uint256 vestingMonths,
        uint256 cliffDuration,
        uint256 startTime
    );
    event TokensClaimed(address indexed beneficiary, uint256 indexed scheduleId, uint256 amount);
    event VestingRevoked(address indexed beneficiary, uint256 indexed scheduleId, uint256 amountReturned);
    event SaleContractUpdated(address indexed oldSale, address indexed newSale);
    event TokenAddressUpdated(address indexed oldToken, address indexed newToken);

    error ZeroAddress();
    error ZeroAmount();
    error OnlySaleContract();
    error NoSchedule();
    error NothingToClaim();
    error ScheduleRevoked();

    modifier onlySaleContract() {
        if (msg.sender != saleContract && msg.sender != owner()) revert OnlySaleContract();
        _;
    }

    constructor(address _myaToken) Ownable(msg.sender) {
        if (_myaToken == address(0)) revert ZeroAddress();
        myaToken = IERC20(_myaToken);
    }

    function setSaleContract(address _saleContract) external onlyOwner {
        if (_saleContract == address(0)) revert ZeroAddress();
        address oldSale = saleContract;
        saleContract = _saleContract;
        emit SaleContractUpdated(oldSale, _saleContract);
    }

    function setTokenAddress(address _myaToken) external onlyOwner {
        if (_myaToken == address(0)) revert ZeroAddress();
        address oldToken = address(myaToken);
        myaToken = IERC20(_myaToken);
        emit TokenAddressUpdated(oldToken, _myaToken);
    }

    function createVestingSchedule(
        address beneficiary,
        uint256 totalAmount,
        uint256 cliffDuration,
        uint256 vestingMonths,
        uint256 startTime
    ) external onlySaleContract {
        if (beneficiary == address(0)) revert ZeroAddress();
        if (totalAmount == 0) revert ZeroAmount();

        uint256 scheduleId = userScheduleCount[beneficiary];

        vestingSchedules[beneficiary][scheduleId] = VestingSchedule({
            totalAmount: totalAmount,
            claimed: 0,
            startTime: startTime,
            cliffDuration: cliffDuration,
            vestingMonths: vestingMonths,
            exists: true,
            revoked: false
        });

        userScheduleCount[beneficiary]++;
        userTotalPurchased[beneficiary] += totalAmount;
        totalVested += totalAmount;

        emit VestingScheduleCreated(
            beneficiary,
            scheduleId,
            totalAmount,
            vestingMonths,
            cliffDuration,
            startTime
        );
    }

    function getClaimableAmount(address beneficiary, uint256 scheduleId) public view returns (uint256) {
        VestingSchedule storage schedule = vestingSchedules[beneficiary][scheduleId];
        if (!schedule.exists || schedule.revoked) return 0;
        if (block.timestamp < schedule.startTime + schedule.cliffDuration) return 0;

        uint256 vestedAmount;
        uint256 vestingStart = schedule.startTime + schedule.cliffDuration;

        if (schedule.vestingMonths == 0) {
            vestedAmount = schedule.totalAmount;
        } else {
            if (block.timestamp < vestingStart) {
                vestedAmount = 0;
            } else {
                uint256 monthsPassed = (block.timestamp - vestingStart) / 30 days;
                if (monthsPassed >= schedule.vestingMonths) {
                    vestedAmount = schedule.totalAmount;
                } else {
                    vestedAmount = (schedule.totalAmount * monthsPassed) / schedule.vestingMonths;
                }
            }
        }

        return vestedAmount > schedule.claimed ? vestedAmount - schedule.claimed : 0;
    }

    function claim(uint256 scheduleId) external nonReentrant whenNotPaused {
        VestingSchedule storage schedule = vestingSchedules[msg.sender][scheduleId];
        if (!schedule.exists) revert NoSchedule();
        if (schedule.revoked) revert ScheduleRevoked();

        uint256 claimable = getClaimableAmount(msg.sender, scheduleId);
        if (claimable == 0) revert NothingToClaim();

        schedule.claimed += claimable;
        totalClaimed += claimable;

        myaToken.safeTransfer(msg.sender, claimable);

        emit TokensClaimed(msg.sender, scheduleId, claimable);
    }

    function claimAll() external nonReentrant whenNotPaused {
        uint256 totalClaimable = 0;
        uint256 scheduleCount = userScheduleCount[msg.sender];

        for (uint256 i = 0; i < scheduleCount; i++) {
            if (vestingSchedules[msg.sender][i].revoked) continue;
            uint256 claimable = getClaimableAmount(msg.sender, i);
            if (claimable > 0) {
                vestingSchedules[msg.sender][i].claimed += claimable;
                totalClaimable += claimable;
                emit TokensClaimed(msg.sender, i, claimable);
            }
        }

        if (totalClaimable == 0) revert NothingToClaim();

        totalClaimed += totalClaimable;
        myaToken.safeTransfer(msg.sender, totalClaimable);
    }

    function revokeVesting(address beneficiary, uint256 scheduleId) external onlyOwner {
        VestingSchedule storage schedule = vestingSchedules[beneficiary][scheduleId];
        if (!schedule.exists) revert NoSchedule();
        require(!schedule.revoked, "Already revoked");

        uint256 claimable = getClaimableAmount(beneficiary, scheduleId);
        if (claimable > 0) {
            schedule.claimed += claimable;
            totalClaimed += claimable;
            myaToken.safeTransfer(beneficiary, claimable);
            emit TokensClaimed(beneficiary, scheduleId, claimable);
        }

        schedule.revoked = true;
        uint256 remaining = schedule.totalAmount - schedule.claimed;
        totalRevoked += remaining;

        if (remaining > 0) {
            myaToken.safeTransfer(owner(), remaining);
        }

        emit VestingRevoked(beneficiary, scheduleId, remaining);
    }

    function getUserVestingSummary(address user) external view returns (
        uint256 totalPurchased,
        uint256 totalVestedAmount,
        uint256 totalClaimedAmount,
        uint256 totalClaimableNow,
        uint256 totalLocked,
        uint256 numSchedules
    ) {
        numSchedules = userScheduleCount[user];
        totalPurchased = userTotalPurchased[user];

        for (uint256 i = 0; i < numSchedules; i++) {
            VestingSchedule storage schedule = vestingSchedules[user][i];
            if (schedule.exists && !schedule.revoked) {
                totalVestedAmount += schedule.totalAmount;
                totalClaimedAmount += schedule.claimed;
                totalClaimableNow += getClaimableAmount(user, i);
            }
        }

        totalLocked = totalVestedAmount > (totalClaimedAmount + totalClaimableNow)
            ? totalVestedAmount - totalClaimedAmount - totalClaimableNow
            : 0;
    }

    function getScheduleDetails(address user, uint256 scheduleId) external view returns (
        uint256 totalAmount,
        uint256 claimed,
        uint256 claimable,
        uint256 locked,
        uint256 startTime,
        uint256 cliffDuration,
        uint256 vestingMonths,
        uint256 nextUnlockTime,
        bool exists,
        bool revoked
    ) {
        VestingSchedule storage schedule = vestingSchedules[user][scheduleId];
        if (!schedule.exists) {
            return (0, 0, 0, 0, 0, 0, 0, 0, false, false);
        }

        claimable = getClaimableAmount(user, scheduleId);
        locked = schedule.totalAmount > (schedule.claimed + claimable)
            ? schedule.totalAmount - schedule.claimed - claimable
            : 0;

        uint256 vestingStart = schedule.startTime + schedule.cliffDuration;
        if (block.timestamp < vestingStart) {
            nextUnlockTime = vestingStart;
        } else if (schedule.vestingMonths == 0 || locked == 0) {
            nextUnlockTime = 0;
        } else {
            uint256 monthsPassed = (block.timestamp - vestingStart) / 30 days;
            nextUnlockTime = vestingStart + ((monthsPassed + 1) * 30 days);
        }

        return (
            schedule.totalAmount,
            schedule.claimed,
            claimable,
            locked,
            schedule.startTime,
            schedule.cliffDuration,
            schedule.vestingMonths,
            nextUnlockTime,
            true,
            schedule.revoked
        );
    }

    function getUserTier(address user) external view returns (
        string memory tierName,
        uint256 discountPercentage,
        uint256 tokensHeld
    ) {
        tokensHeld = userTotalPurchased[user];

        if (tokensHeld >= 100_000 * 10**18) {
            return ("Diamond", 20, tokensHeld);
        } else if (tokensHeld >= 50_000 * 10**18) {
            return ("Gold", 15, tokensHeld);
        } else if (tokensHeld >= 10_000 * 10**18) {
            return ("Silver", 10, tokensHeld);
        } else if (tokensHeld >= 1_000 * 10**18) {
            return ("Bronze", 5, tokensHeld);
        } else {
            return ("None", 0, tokensHeld);
        }
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    function emergencyWithdraw(address token, uint256 amount) external onlyOwner {
        IERC20(token).safeTransfer(owner(), amount);
    }
}
