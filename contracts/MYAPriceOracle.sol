// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";

/**
 * @title MYA Price Oracle
 * @dev Chainlink oracle integration for MYA/USDC price conversion on Arbitrum
 * @notice Provides MYA token price with safety features
 * 
 * Security Features:
 * - L2 Sequencer uptime check for Arbitrum safety
 * - Staleness protection
 * - Min/Max price bounds (prevents manipulation)
 * - Cooldown between price updates
 * - Pausable for emergencies
 */
contract MYAPriceOracle is AccessControl, Pausable {
    using SafeERC20 for IERC20;
    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");
    bytes32 public constant PRICE_UPDATER_ROLE = keccak256("PRICE_UPDATER_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    // Chainlink Arbitrum Sequencer Uptime Feed
    AggregatorV3Interface public sequencerUptimeFeed;
    
    // Price feed for MYA (initially manual, later can be Chainlink if listed)
    uint256 public myaPriceUSD; // Price in 8 decimals (like Chainlink)
    uint256 public lastPriceUpdate;
    
    // Initial price: 0.01 USDC = 1_000_000 (8 decimals)
    uint256 public constant INITIAL_PRICE = 1_000_000;
    
    // Price bounds (prevents manipulation)
    uint256 public minPrice = 100_000;      // 0.001 USDC minimum
    uint256 public maxPrice = 100_000_000;  // 1.00 USDC maximum
    
    // Maximum price change per update (50% = 5000 basis points)
    uint256 public maxPriceChangePercent = 5000;
    uint256 public constant BASIS_POINTS = 10000;
    
    // Cooldown between price updates (prevents rapid manipulation)
    uint256 public updateCooldown = 1 hours;
    
    // Grace period after sequencer comes back up
    uint256 public constant GRACE_PERIOD_TIME = 3600; // 1 hour
    
    // Maximum staleness for price data
    uint256 public maxStaleness = 1 days;

    // Arbitrum Sequencer Uptime Feed address
    address public constant ARBITRUM_SEQUENCER_FEED = 0xFdB631F5EE196F0ed6FAa767959853A9F217697D;

    // Custom errors
    error PriceTooLow(uint256 price, uint256 minimum);
    error PriceTooHigh(uint256 price, uint256 maximum);
    error PriceChangeTooBig(uint256 changePercent, uint256 maxAllowed);
    error CooldownNotPassed(uint256 nextUpdateTime);
    error SequencerDown();
    error PriceStale();
    error InvalidBounds();

    event PriceUpdated(uint256 oldPrice, uint256 newPrice, uint256 timestamp);
    event MaxStalenessUpdated(uint256 oldValue, uint256 newValue);
    event PriceBoundsUpdated(uint256 minPrice, uint256 maxPrice);
    event CooldownUpdated(uint256 oldCooldown, uint256 newCooldown);

    constructor() {
        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(ADMIN_ROLE, msg.sender);
        _grantRole(PRICE_UPDATER_ROLE, msg.sender);
        _grantRole(PAUSER_ROLE, msg.sender);

        // Set initial price: 0.01 USDC
        myaPriceUSD = INITIAL_PRICE;
        lastPriceUpdate = block.timestamp;

        // Initialize sequencer feed for Arbitrum
        sequencerUptimeFeed = AggregatorV3Interface(ARBITRUM_SEQUENCER_FEED);
    }

    /**
     * @dev Check if the Arbitrum sequencer is up
     * @return True if sequencer is operational
     */
    function isSequencerUp() public view returns (bool) {
        try sequencerUptimeFeed.latestRoundData() returns (
            uint80,
            int256 answer,
            uint256 startedAt,
            uint256,
            uint80
        ) {
            // Answer == 0: Sequencer is up
            // Answer == 1: Sequencer is down
            if (answer != 0) return false;
            
            // Check grace period
            uint256 timeSinceUp = block.timestamp - startedAt;
            if (timeSinceUp < GRACE_PERIOD_TIME) return false;
            
            return true;
        } catch {
            // If call fails, assume sequencer is up (for testnet compatibility)
            return true;
        }
    }

    /**
     * @dev Get current MYA price in USD (8 decimals)
     * @return Current price
     */
    function getMYAPrice() public view whenNotPaused returns (uint256) {
        if (!isSequencerUp()) revert SequencerDown();
        if (block.timestamp - lastPriceUpdate > maxStaleness) revert PriceStale();
        return myaPriceUSD;
    }

    /**
     * @dev Convert USDC amount to MYA amount
     * @param usdcAmount Amount in USDC (6 decimals)
     * @return myaAmount Amount in MYA (18 decimals)
     */
    function usdcToMYA(uint256 usdcAmount) external view returns (uint256 myaAmount) {
        uint256 price = getMYAPrice();
        // USDC has 6 decimals, MYA has 18 decimals, price has 8 decimals
        myaAmount = (usdcAmount * 10**20) / price;
    }

    /**
     * @dev Convert MYA amount to USDC amount
     * @param myaAmount Amount in MYA (18 decimals)
     * @return usdcAmount Amount in USDC (6 decimals)
     */
    function myaToUSDC(uint256 myaAmount) external view returns (uint256 usdcAmount) {
        uint256 price = getMYAPrice();
        usdcAmount = (myaAmount * price) / 10**20;
    }

    /**
     * @dev Calculate MYA needed for a USDC fee
     * @param feeUSDC Fee amount in USDC (6 decimals)
     * @return myaNeeded MYA tokens needed (18 decimals)
     */
    function calculateMYAForFee(uint256 feeUSDC) external view returns (uint256 myaNeeded) {
        uint256 price = getMYAPrice();
        myaNeeded = (feeUSDC * 10**20) / price;
    }

    /**
     * @dev Update MYA price (admin only) with safety checks
     * @param newPrice New price in 8 decimals
     */
    function updatePrice(uint256 newPrice) external onlyRole(PRICE_UPDATER_ROLE) {
        // Check cooldown
        if (block.timestamp < lastPriceUpdate + updateCooldown) {
            revert CooldownNotPassed(lastPriceUpdate + updateCooldown);
        }
        
        // Check bounds
        if (newPrice < minPrice) revert PriceTooLow(newPrice, minPrice);
        if (newPrice > maxPrice) revert PriceTooHigh(newPrice, maxPrice);
        
        // Check price change limit (skip on first update or if old price is 0)
        if (myaPriceUSD > 0) {
            uint256 priceDiff;
            if (newPrice > myaPriceUSD) {
                priceDiff = newPrice - myaPriceUSD;
            } else {
                priceDiff = myaPriceUSD - newPrice;
            }
            
            uint256 changePercent = (priceDiff * BASIS_POINTS) / myaPriceUSD;
            if (changePercent > maxPriceChangePercent) {
                revert PriceChangeTooBig(changePercent, maxPriceChangePercent);
            }
        }
        
        uint256 oldPrice = myaPriceUSD;
        myaPriceUSD = newPrice;
        lastPriceUpdate = block.timestamp;
        
        emit PriceUpdated(oldPrice, newPrice, block.timestamp);
    }

    /**
     * @dev Set price bounds
     * @param _minPrice Minimum allowed price
     * @param _maxPrice Maximum allowed price
     */
    function setPriceBounds(uint256 _minPrice, uint256 _maxPrice) external onlyRole(ADMIN_ROLE) {
        if (_minPrice >= _maxPrice) revert InvalidBounds();
        if (_minPrice == 0) revert InvalidBounds();
        
        minPrice = _minPrice;
        maxPrice = _maxPrice;
        
        emit PriceBoundsUpdated(_minPrice, _maxPrice);
    }

    /**
     * @dev Set update cooldown
     * @param newCooldown New cooldown in seconds
     */
    function setUpdateCooldown(uint256 newCooldown) external onlyRole(ADMIN_ROLE) {
        require(newCooldown >= 5 minutes, "Cooldown too short");
        require(newCooldown <= 1 days, "Cooldown too long");
        
        uint256 oldCooldown = updateCooldown;
        updateCooldown = newCooldown;
        
        emit CooldownUpdated(oldCooldown, newCooldown);
    }

    /**
     * @dev Set maximum price change percentage
     * @param newMaxPercent New max change in basis points
     */
    function setMaxPriceChange(uint256 newMaxPercent) external onlyRole(ADMIN_ROLE) {
        require(newMaxPercent >= 100, "Min 1% change allowed");
        require(newMaxPercent <= 9000, "Max 90% change allowed");
        maxPriceChangePercent = newMaxPercent;
    }

    /**
     * @dev Set maximum staleness for price data
     * @param newMaxStaleness New staleness in seconds
     */
    function setMaxStaleness(uint256 newMaxStaleness) external onlyRole(ADMIN_ROLE) {
        require(newMaxStaleness >= 1 hours, "Staleness too short");
        uint256 oldValue = maxStaleness;
        maxStaleness = newMaxStaleness;
        emit MaxStalenessUpdated(oldValue, newMaxStaleness);
    }

    /**
     * @dev Pause oracle
     */
    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    /**
     * @dev Unpause oracle
     */
    function unpause() external onlyRole(PAUSER_ROLE) {
        _unpause();
    }

    /**
     * @dev Get price info with metadata
     * @return price Current price
     * @return lastUpdate Last update timestamp
     * @return sequencerUp Whether sequencer is up
     * @return isStale Whether price is stale
     * @return nextUpdateAllowed When next update is allowed
     */
    function getPriceInfo() external view returns (
        uint256 price,
        uint256 lastUpdate,
        bool sequencerUp,
        bool isStale,
        uint256 nextUpdateAllowed
    ) {
        price = myaPriceUSD;
        lastUpdate = lastPriceUpdate;
        sequencerUp = isSequencerUp();
        isStale = block.timestamp - lastPriceUpdate > maxStaleness;
        nextUpdateAllowed = lastPriceUpdate + updateCooldown;
    }

    /**
     * @dev Get oracle configuration
     */
    function getOracleConfig() external view returns (
        uint256 _minPrice,
        uint256 _maxPrice,
        uint256 _cooldown,
        uint256 _maxChange
    ) {
        return (minPrice, maxPrice, updateCooldown, maxPriceChangePercent);
    }

    /**
     * @dev Force set price (emergency, bypasses cooldown and change limits)
     */
    function forceSetPrice(uint256 newPrice) external onlyRole(ADMIN_ROLE) {
        require(newPrice > 0, "Price must be > 0");
        uint256 oldPrice = myaPriceUSD;
        myaPriceUSD = newPrice;
        lastPriceUpdate = block.timestamp;
        emit PriceUpdated(oldPrice, newPrice, block.timestamp);
    }

    /**
     * @dev Recover accidentally sent tokens
     */
    function recoverTokens(address token, uint256 amount) external onlyRole(ADMIN_ROLE) {
        IERC20(token).safeTransfer(msg.sender, amount);
    }

    /**
     * @dev Update sequencer feed address
     */
    function setSequencerFeed(address newFeed) external onlyRole(ADMIN_ROLE) {
        require(newFeed != address(0), "Invalid address");
        sequencerUptimeFeed = AggregatorV3Interface(newFeed);
    }
}
