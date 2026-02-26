// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Pausable.sol";
import "@openzeppelin/contracts/access/AccessControl.sol";

/**
 * @title MYA Token
 * @dev MyAgent Trading utility token on Arbitrum
 *
 * Tokenomics:
 * - Total Supply: 500,000,000 (500M) - HARD CAP
 * - Burn: 20% of consumed tokens are burned (deflationary)
 * - Treasury: 80% of consumed tokens go to treasury
 *
 * Distribution:
 * - 40% Public Sale (200M) - 4-round ICO via MYASale contract
 * - 25% Treasury (125M) - Operations & development
 * - 15% Liquidity (75M) - DEX liquidity provision
 * - 5%  Team (25M) - 24-month vesting
 * - 5%  Marketing (25M) - Promotions & partnerships
 * - 5%  Staking (25M) - Staking reward pool
 * - 3%  Referral (15M) - Referral program
 * - 2%  Airdrop (10M) - Community airdrops
 */
contract MYAToken is ERC20, ERC20Burnable, ERC20Pausable, AccessControl {
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");
    bytes32 public constant MINTER_ROLE = keccak256("MINTER_ROLE");
    bytes32 public constant BURNER_ROLE = keccak256("BURNER_ROLE");

    uint256 public constant MAX_SUPPLY = 500_000_000 * 10**18;
    uint256 public constant BURN_PERCENTAGE = 20;
    uint256 public constant TREASURY_PERCENTAGE = 80;

    address public treasury;
    uint256 public totalBurned;
    uint256 public totalToTreasury;
    uint256 public totalMinted;

    uint256 public constant PUBLIC_SALE_ALLOCATION = 200_000_000 * 10**18;
    uint256 public constant TREASURY_ALLOCATION = 125_000_000 * 10**18;
    uint256 public constant LIQUIDITY_ALLOCATION = 75_000_000 * 10**18;
    uint256 public constant TEAM_ALLOCATION = 25_000_000 * 10**18;
    uint256 public constant MARKETING_ALLOCATION = 25_000_000 * 10**18;
    uint256 public constant STAKING_ALLOCATION = 25_000_000 * 10**18;
    uint256 public constant REFERRAL_ALLOCATION = 15_000_000 * 10**18;
    uint256 public constant AIRDROP_ALLOCATION = 10_000_000 * 10**18;

    bool public distributionComplete;

    event TokensConsumed(address indexed user, uint256 amount, uint256 burned, uint256 toTreasury);
    event TreasuryUpdated(address indexed oldTreasury, address indexed newTreasury);
    event DistributionComplete(
        address treasury,
        address vesting,
        address liquidity,
        address marketing,
        address staking,
        address referral,
        address airdrop,
        address publicSale
    );

    error ExceedsMaxSupply(uint256 requested, uint256 available);
    error ZeroAddress();
    error InsufficientBalance(uint256 requested, uint256 available);
    error DistributionAlreadyComplete();

    constructor(address _treasury) ERC20("MyAgent Token", "MYA") {
        if (_treasury == address(0)) revert ZeroAddress();

        treasury = _treasury;

        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(PAUSER_ROLE, msg.sender);
        _grantRole(MINTER_ROLE, msg.sender);
        _grantRole(BURNER_ROLE, msg.sender);

        _mint(msg.sender, MAX_SUPPLY);
        totalMinted = MAX_SUPPLY;
    }

    function distributeTokens(
        address _vestingContract,
        address _liquidityWallet,
        address _marketingWallet,
        address _stakingContract,
        address _referralWallet,
        address _airdropWallet
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (distributionComplete) revert DistributionAlreadyComplete();
        if (_vestingContract == address(0)) revert ZeroAddress();
        if (_liquidityWallet == address(0)) revert ZeroAddress();
        if (_marketingWallet == address(0)) revert ZeroAddress();
        if (_stakingContract == address(0)) revert ZeroAddress();
        if (_referralWallet == address(0)) revert ZeroAddress();
        if (_airdropWallet == address(0)) revert ZeroAddress();

        distributionComplete = true;

        _transfer(msg.sender, treasury, TREASURY_ALLOCATION);
        _transfer(msg.sender, _vestingContract, TEAM_ALLOCATION);
        _transfer(msg.sender, _liquidityWallet, LIQUIDITY_ALLOCATION);
        _transfer(msg.sender, _marketingWallet, MARKETING_ALLOCATION);
        _transfer(msg.sender, _stakingContract, STAKING_ALLOCATION);
        _transfer(msg.sender, _referralWallet, REFERRAL_ALLOCATION);
        _transfer(msg.sender, _airdropWallet, AIRDROP_ALLOCATION);

        emit DistributionComplete(
            treasury,
            _vestingContract,
            _liquidityWallet,
            _marketingWallet,
            _stakingContract,
            _referralWallet,
            _airdropWallet,
            msg.sender
        );
    }

    function consumeTokens(uint256 amount) external {
        uint256 balance = balanceOf(msg.sender);
        if (balance < amount) revert InsufficientBalance(amount, balance);

        uint256 burnAmount = (amount * BURN_PERCENTAGE) / 100;
        uint256 treasuryAmount = amount - burnAmount;

        _burn(msg.sender, burnAmount);
        totalBurned += burnAmount;

        _transfer(msg.sender, treasury, treasuryAmount);
        totalToTreasury += treasuryAmount;

        emit TokensConsumed(msg.sender, amount, burnAmount, treasuryAmount);
    }

    function consumeTokensFor(address user, uint256 amount) external onlyRole(BURNER_ROLE) {
        uint256 balance = balanceOf(user);
        if (balance < amount) revert InsufficientBalance(amount, balance);

        uint256 burnAmount = (amount * BURN_PERCENTAGE) / 100;
        uint256 treasuryAmount = amount - burnAmount;

        _burn(user, burnAmount);
        totalBurned += burnAmount;

        _transfer(user, treasury, treasuryAmount);
        totalToTreasury += treasuryAmount;

        emit TokensConsumed(user, amount, burnAmount, treasuryAmount);
    }

    function mint(address to, uint256 amount) external onlyRole(MINTER_ROLE) {
        if (to == address(0)) revert ZeroAddress();
        uint256 newTotal = totalMinted + amount;
        if (newTotal > MAX_SUPPLY) {
            revert ExceedsMaxSupply(amount, MAX_SUPPLY - totalMinted);
        }
        _mint(to, amount);
        totalMinted += amount;
    }

    function remainingMintableSupply() external view returns (uint256) {
        return MAX_SUPPLY - totalMinted;
    }

    function setTreasury(address newTreasury) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (newTreasury == address(0)) revert ZeroAddress();
        address oldTreasury = treasury;
        treasury = newTreasury;
        emit TreasuryUpdated(oldTreasury, newTreasury);
    }

    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(PAUSER_ROLE) {
        _unpause();
    }

    function circulatingSupply() external view returns (uint256) {
        return totalSupply();
    }

    function getTokenStats() external view returns (
        uint256 _totalSupply,
        uint256 _totalBurned,
        uint256 _totalToTreasury,
        uint256 _maxSupply
    ) {
        return (totalSupply(), totalBurned, totalToTreasury, MAX_SUPPLY);
    }

    function recoverTokens(address token, uint256 amount) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (token == address(this)) {
            _transfer(address(this), msg.sender, amount);
        } else {
            IERC20(token).transfer(msg.sender, amount);
        }
    }

    function _update(address from, address to, uint256 value) internal override(ERC20, ERC20Pausable) {
        super._update(from, to, value);
    }
}
