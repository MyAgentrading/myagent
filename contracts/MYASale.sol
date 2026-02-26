// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";
import "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";

interface IMYAToken {
    function burn(uint256 amount) external;
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

/**
 * @title MYA Token Sale V3
 * @dev 4-round ICO contract for MyAgent Trading with ETH + USDC support
 *
 * V3 Improvements over V2:
 * - Added buyTokensWithETH() for single-transaction ETH purchases
 * - Chainlink ETH/USD price feed for real-time ETH pricing
 * - Staleness protection on price feed (max 1 hour)
 * - Slippage protection via minTokensOut parameter
 * - ETH sent directly to treasury (no on-chain swap)
 *
 * Sale Rounds (all open, no whitelist):
 * - Round 0: Pre-Sale      - $0.005/MYA, 50M cap
 * - Round 1: ICO Round 1   - $0.006/MYA, 50M cap
 * - Round 2: ICO Round 2   - $0.008/MYA, 50M cap
 * - Round 3: ICO Round 3   - $0.010/MYA, 50M cap
 *
 * Total: 200M tokens for sale
 * Min purchase: 5 USDC equivalent, Max purchase: 25,000 USDC equivalent per transaction
 *
 * Admin Features:
 * - Round activation/deactivation
 * - Admin mint for Stripe card payments
 * - Burn unsold tokens
 * - Emergency withdraw any token
 * - Update prices, caps, wallet limits
 * - Update treasury address
 * - Update price feed address and staleness
 */
contract MYASaleV3 is Ownable, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    IMYAToken public immutable myaToken;
    IERC20 public immutable usdc;
    address public treasury;

    AggregatorV3Interface public ethUsdPriceFeed;
    uint256 public maxStaleness = 3600;

    uint256 public constant USDC_DECIMALS = 6;
    uint256 public constant MYA_DECIMALS = 18;
    uint256 public constant NUM_ROUNDS = 4;
    uint256 public minPurchaseUSDC = 5 * 10**USDC_DECIMALS;
    uint256 public maxPurchaseUSDC = 25_000 * 10**USDC_DECIMALS;

    struct Round {
        string name;
        uint256 startTime;
        uint256 endTime;
        uint256 priceUSDC;
        uint256 tokenCap;
        uint256 tokensSold;
        uint256 maxPerWallet;
        bool burnComplete;
        bool active;
    }

    Round[4] public rounds;

    mapping(address => mapping(uint256 => uint256)) public userTokensPerRound;
    mapping(address => uint256) public userTotalTokens;
    mapping(address => uint256) public adminMintedTokens;
    uint256 public totalAdminMinted;
    uint256 public totalUSDCRaised;
    uint256 public totalTokensSold;
    uint256 public totalTokensBurned;
    uint256 public totalETHRaised;

    event TokensPurchased(address indexed buyer, uint256 indexed round, uint256 usdcAmount, uint256 tokenAmount);
    event TokensPurchasedWithETH(address indexed buyer, uint256 indexed round, uint256 ethAmount, uint256 usdcEquivalent, uint256 tokenAmount);
    event TokensMintedByAdmin(address indexed buyer, uint256 indexed round, uint256 tokenAmount, string paymentRef);
    event RoundActivated(uint256 indexed round, string name);
    event RoundDeactivated(uint256 indexed round);
    event UnsoldTokensBurned(uint256 indexed round, uint256 amount);
    event EmergencyWithdraw(address indexed token, uint256 amount);
    event TreasuryUpdated(address indexed oldTreasury, address indexed newTreasury);
    event RoundPriceUpdated(uint256 indexed round, uint256 oldPrice, uint256 newPrice);
    event RoundCapUpdated(uint256 indexed round, uint256 oldCap, uint256 newCap);
    event RoundWalletCapUpdated(uint256 indexed round, uint256 oldCap, uint256 newCap);
    event PurchaseLimitsUpdated(uint256 minUSDC, uint256 maxUSDC);
    event PriceFeedUpdated(address indexed oldFeed, address indexed newFeed);
    event MaxStalenessUpdated(uint256 oldMax, uint256 newMax);
    event EmergencyETHWithdraw(uint256 amount);

    error SaleNotActive();
    error RoundNotActive();
    error BelowMinPurchase();
    error ExceedsMaxPurchase();
    error ExceedsWalletCap();
    error ExceedsRoundAllocation();
    error InvalidRound();
    error RoundAlreadyBurned();
    error RoundNotEnded();
    error ZeroAddress();
    error ZeroAmount();
    error TransferFailed();
    error RoundAlreadyEnded();
    error RoundsOverlap();
    error StalePrice();
    error InvalidPrice();
    error ETHTransferFailed();
    error SlippageExceeded();

    constructor(
        address _myaToken,
        address _usdc,
        address _treasury,
        address _ethUsdPriceFeed
    ) Ownable(msg.sender) {
        if (_myaToken == address(0)) revert ZeroAddress();
        if (_usdc == address(0)) revert ZeroAddress();
        if (_treasury == address(0)) revert ZeroAddress();
        if (_ethUsdPriceFeed == address(0)) revert ZeroAddress();

        myaToken = IMYAToken(_myaToken);
        usdc = IERC20(_usdc);
        treasury = _treasury;
        ethUsdPriceFeed = AggregatorV3Interface(_ethUsdPriceFeed);

        _initializeRounds();
    }

    function _initializeRounds() internal {
        rounds[0] = Round({
            name: "Pre-Sale",
            startTime: 0,
            endTime: 0,
            priceUSDC: 5000,
            tokenCap: 50_000_000 * 10**18,
            tokensSold: 0,
            maxPerWallet: 5_000_000 * 10**18,
            burnComplete: false,
            active: false
        });

        rounds[1] = Round({
            name: "ICO Round 1",
            startTime: 0,
            endTime: 0,
            priceUSDC: 6000,
            tokenCap: 50_000_000 * 10**18,
            tokensSold: 0,
            maxPerWallet: 4_166_667 * 10**18,
            burnComplete: false,
            active: false
        });

        rounds[2] = Round({
            name: "ICO Round 2",
            startTime: 0,
            endTime: 0,
            priceUSDC: 8000,
            tokenCap: 50_000_000 * 10**18,
            tokensSold: 0,
            maxPerWallet: 3_125_000 * 10**18,
            burnComplete: false,
            active: false
        });

        rounds[3] = Round({
            name: "ICO Round 3",
            startTime: 0,
            endTime: 0,
            priceUSDC: 10000,
            tokenCap: 50_000_000 * 10**18,
            tokensSold: 0,
            maxPerWallet: 2_500_000 * 10**18,
            burnComplete: false,
            active: false
        });
    }

    // ============ ETH Price Feed ============

    function getETHPrice() public view returns (uint256) {
        (, int256 price, , uint256 updatedAt, ) = ethUsdPriceFeed.latestRoundData();
        if (price <= 0) revert InvalidPrice();
        if (block.timestamp - updatedAt > maxStaleness) revert StalePrice();
        return uint256(price);
    }

    function ethToUsdcEquivalent(uint256 ethAmount) public view returns (uint256) {
        uint256 ethPrice = getETHPrice();
        return (ethAmount * ethPrice) / (10**20);
    }

    // ============ Buy Functions ============

    function buyTokens(uint256 usdcAmount, uint256 roundIndex) external nonReentrant whenNotPaused {
        if (roundIndex >= NUM_ROUNDS) revert InvalidRound();
        if (usdcAmount == 0) revert ZeroAmount();
        if (usdcAmount < minPurchaseUSDC) revert BelowMinPurchase();
        if (usdcAmount > maxPurchaseUSDC) revert ExceedsMaxPurchase();

        Round storage round = rounds[roundIndex];
        if (!round.active) revert RoundNotActive();
        if (block.timestamp < round.startTime || block.timestamp > round.endTime) revert RoundNotActive();

        uint256 tokenAmount = (usdcAmount * 10**MYA_DECIMALS) / round.priceUSDC;

        uint256 newUserTokens = userTokensPerRound[msg.sender][roundIndex] + tokenAmount;
        if (newUserTokens > round.maxPerWallet) revert ExceedsWalletCap();
        if (round.tokensSold + tokenAmount > round.tokenCap) revert ExceedsRoundAllocation();

        usdc.safeTransferFrom(msg.sender, treasury, usdcAmount);

        bool success = myaToken.transfer(msg.sender, tokenAmount);
        if (!success) revert TransferFailed();

        round.tokensSold += tokenAmount;
        userTokensPerRound[msg.sender][roundIndex] += tokenAmount;
        userTotalTokens[msg.sender] += tokenAmount;
        totalUSDCRaised += usdcAmount;
        totalTokensSold += tokenAmount;

        emit TokensPurchased(msg.sender, roundIndex, usdcAmount, tokenAmount);
    }

    function buyTokensWithETH(uint256 roundIndex, uint256 minTokensOut) external payable nonReentrant whenNotPaused {
        if (roundIndex >= NUM_ROUNDS) revert InvalidRound();
        if (msg.value == 0) revert ZeroAmount();

        uint256 usdcEquivalent = ethToUsdcEquivalent(msg.value);
        if (usdcEquivalent < minPurchaseUSDC) revert BelowMinPurchase();
        if (usdcEquivalent > maxPurchaseUSDC) revert ExceedsMaxPurchase();

        Round storage round = rounds[roundIndex];
        if (!round.active) revert RoundNotActive();
        if (block.timestamp < round.startTime || block.timestamp > round.endTime) revert RoundNotActive();

        uint256 tokenAmount = (usdcEquivalent * 10**MYA_DECIMALS) / round.priceUSDC;
        if (tokenAmount < minTokensOut) revert SlippageExceeded();

        uint256 newUserTokens = userTokensPerRound[msg.sender][roundIndex] + tokenAmount;
        if (newUserTokens > round.maxPerWallet) revert ExceedsWalletCap();
        if (round.tokensSold + tokenAmount > round.tokenCap) revert ExceedsRoundAllocation();

        bool success = myaToken.transfer(msg.sender, tokenAmount);
        if (!success) revert TransferFailed();

        round.tokensSold += tokenAmount;
        userTokensPerRound[msg.sender][roundIndex] += tokenAmount;
        userTotalTokens[msg.sender] += tokenAmount;
        totalUSDCRaised += usdcEquivalent;
        totalETHRaised += msg.value;
        totalTokensSold += tokenAmount;

        (bool ethSent, ) = payable(treasury).call{value: msg.value}("");
        if (!ethSent) revert ETHTransferFailed();

        emit TokensPurchasedWithETH(msg.sender, roundIndex, msg.value, usdcEquivalent, tokenAmount);
    }

    // ============ Admin Mint ============

    function adminMintForBuyer(
        address buyer,
        uint256 tokenAmount,
        uint256 roundIndex,
        string calldata paymentRef
    ) external onlyOwner nonReentrant {
        if (buyer == address(0)) revert ZeroAddress();
        if (tokenAmount == 0) revert ZeroAmount();
        if (roundIndex >= NUM_ROUNDS) revert InvalidRound();

        Round storage round = rounds[roundIndex];

        uint256 newUserTokens = userTokensPerRound[buyer][roundIndex] + tokenAmount;
        if (newUserTokens > round.maxPerWallet) revert ExceedsWalletCap();
        if (round.tokensSold + tokenAmount > round.tokenCap) revert ExceedsRoundAllocation();

        bool success = myaToken.transfer(buyer, tokenAmount);
        if (!success) revert TransferFailed();

        round.tokensSold += tokenAmount;
        userTokensPerRound[buyer][roundIndex] += tokenAmount;
        userTotalTokens[buyer] += tokenAmount;
        adminMintedTokens[buyer] += tokenAmount;
        totalAdminMinted += tokenAmount;
        totalTokensSold += tokenAmount;

        uint256 usdcEquivalent = (tokenAmount * round.priceUSDC) / 10**MYA_DECIMALS;
        totalUSDCRaised += usdcEquivalent;

        emit TokensMintedByAdmin(buyer, roundIndex, tokenAmount, paymentRef);
    }

    // ============ Round Management ============

    function activateRound(uint256 roundIndex, uint256 startTime, uint256 endTime) external onlyOwner {
        if (roundIndex >= NUM_ROUNDS) revert InvalidRound();
        require(endTime > startTime, "End must be after start");

        Round storage round = rounds[roundIndex];
        if (round.burnComplete) revert RoundAlreadyEnded();
        if (endTime <= block.timestamp) revert RoundAlreadyEnded();

        for (uint256 i = 0; i < NUM_ROUNDS; i++) {
            if (i != roundIndex && rounds[i].active) {
                if (startTime < rounds[i].endTime && endTime > rounds[i].startTime) {
                    revert RoundsOverlap();
                }
            }
        }

        round.startTime = startTime;
        round.endTime = endTime;
        round.active = true;

        emit RoundActivated(roundIndex, round.name);
    }

    function deactivateRound(uint256 roundIndex) external onlyOwner {
        if (roundIndex >= NUM_ROUNDS) revert InvalidRound();
        rounds[roundIndex].active = false;
        emit RoundDeactivated(roundIndex);
    }

    function burnUnsoldTokens(uint256 roundIndex) external onlyOwner nonReentrant {
        if (roundIndex >= NUM_ROUNDS) revert InvalidRound();

        Round storage round = rounds[roundIndex];
        if (block.timestamp <= round.endTime && round.active) revert RoundNotEnded();
        if (round.burnComplete) revert RoundAlreadyBurned();

        uint256 unsoldTokens = round.tokenCap - round.tokensSold;

        if (unsoldTokens > 0) {
            myaToken.burn(unsoldTokens);
            totalTokensBurned += unsoldTokens;
            emit UnsoldTokensBurned(roundIndex, unsoldTokens);
        }

        round.burnComplete = true;
    }

    // ============ View Functions ============

    function getCurrentRound() public view returns (uint256) {
        uint256 currentTime = block.timestamp;
        for (uint256 i = 0; i < NUM_ROUNDS; i++) {
            if (rounds[i].active && currentTime >= rounds[i].startTime && currentTime <= rounds[i].endTime) {
                return i;
            }
        }
        return NUM_ROUNDS;
    }

    function isSaleActive() public view returns (bool) {
        return getCurrentRound() < NUM_ROUNDS;
    }

    function getRound(uint256 roundIndex) external view returns (
        string memory name,
        uint256 startTime,
        uint256 endTime,
        uint256 priceUSDC,
        uint256 tokenCap,
        uint256 tokensSold,
        uint256 tokensRemaining,
        uint256 maxPerWallet,
        bool burnComplete,
        bool active,
        bool isCurrentlyActive
    ) {
        if (roundIndex >= NUM_ROUNDS) revert InvalidRound();
        Round storage round = rounds[roundIndex];

        return (
            round.name,
            round.startTime,
            round.endTime,
            round.priceUSDC,
            round.tokenCap,
            round.tokensSold,
            round.tokenCap - round.tokensSold,
            round.maxPerWallet,
            round.burnComplete,
            round.active,
            round.active && block.timestamp >= round.startTime && block.timestamp <= round.endTime
        );
    }

    function getAllRoundStats() external view returns (
        uint256[4] memory sold,
        uint256[4] memory caps,
        uint256[4] memory prices,
        bool[4] memory activeStatus
    ) {
        for (uint256 i = 0; i < NUM_ROUNDS; i++) {
            sold[i] = rounds[i].tokensSold;
            caps[i] = rounds[i].tokenCap;
            prices[i] = rounds[i].priceUSDC;
            activeStatus[i] = rounds[i].active;
        }
    }

    function getUserPurchases(address user) external view returns (
        uint256 totalTokens,
        uint256[4] memory tokensPerRound
    ) {
        totalTokens = userTotalTokens[user];
        for (uint256 i = 0; i < NUM_ROUNDS; i++) {
            tokensPerRound[i] = userTokensPerRound[user][i];
        }
    }

    function calculateTokensForUSDC(uint256 usdcAmount, uint256 roundIndex) external view returns (uint256 tokens) {
        if (roundIndex >= NUM_ROUNDS) return 0;
        tokens = (usdcAmount * 10**MYA_DECIMALS) / rounds[roundIndex].priceUSDC;
    }

    function calculateTokensForETH(uint256 ethAmount, uint256 roundIndex) external view returns (uint256 tokens, uint256 usdcEquivalent) {
        if (roundIndex >= NUM_ROUNDS) return (0, 0);
        usdcEquivalent = ethToUsdcEquivalent(ethAmount);
        tokens = (usdcEquivalent * 10**MYA_DECIMALS) / rounds[roundIndex].priceUSDC;
    }

    function getSaleSummary() external view returns (
        uint256 _totalUSDCRaised,
        uint256 _totalTokensSold,
        uint256 _totalTokensBurned,
        uint256 _totalAdminMinted,
        uint256 _currentRound,
        bool _isActive,
        uint256 _totalETHRaised
    ) {
        return (
            totalUSDCRaised,
            totalTokensSold,
            totalTokensBurned,
            totalAdminMinted,
            getCurrentRound(),
            isSaleActive(),
            totalETHRaised
        );
    }

    // ============ Admin Functions ============

    function updateRoundPrice(uint256 roundIndex, uint256 newPrice) external onlyOwner {
        if (roundIndex >= NUM_ROUNDS) revert InvalidRound();
        require(newPrice > 0, "Price must be > 0");
        uint256 oldPrice = rounds[roundIndex].priceUSDC;
        rounds[roundIndex].priceUSDC = newPrice;
        emit RoundPriceUpdated(roundIndex, oldPrice, newPrice);
    }

    function updateRoundCap(uint256 roundIndex, uint256 newCap) external onlyOwner {
        if (roundIndex >= NUM_ROUNDS) revert InvalidRound();
        require(newCap >= rounds[roundIndex].tokensSold, "Cap below already sold");
        uint256 oldCap = rounds[roundIndex].tokenCap;
        rounds[roundIndex].tokenCap = newCap;
        emit RoundCapUpdated(roundIndex, oldCap, newCap);
    }

    function updateRoundWalletCap(uint256 roundIndex, uint256 newWalletCap) external onlyOwner {
        if (roundIndex >= NUM_ROUNDS) revert InvalidRound();
        require(newWalletCap > 0, "Wallet cap must be > 0");
        uint256 oldCap = rounds[roundIndex].maxPerWallet;
        rounds[roundIndex].maxPerWallet = newWalletCap;
        emit RoundWalletCapUpdated(roundIndex, oldCap, newWalletCap);
    }

    function updatePurchaseLimits(uint256 _minUSDC, uint256 _maxUSDC) external onlyOwner {
        require(_minUSDC < _maxUSDC, "Min must be less than max");
        minPurchaseUSDC = _minUSDC;
        maxPurchaseUSDC = _maxUSDC;
        emit PurchaseLimitsUpdated(_minUSDC, _maxUSDC);
    }

    function setTreasury(address _treasury) external onlyOwner {
        if (_treasury == address(0)) revert ZeroAddress();
        address old = treasury;
        treasury = _treasury;
        emit TreasuryUpdated(old, _treasury);
    }

    function updatePriceFeed(address _newFeed) external onlyOwner {
        if (_newFeed == address(0)) revert ZeroAddress();
        address oldFeed = address(ethUsdPriceFeed);
        ethUsdPriceFeed = AggregatorV3Interface(_newFeed);
        emit PriceFeedUpdated(oldFeed, _newFeed);
    }

    function updateMaxStaleness(uint256 _newMax) external onlyOwner {
        require(_newMax >= 60, "Min staleness 60s");
        require(_newMax <= 86400, "Max staleness 24h");
        uint256 old = maxStaleness;
        maxStaleness = _newMax;
        emit MaxStalenessUpdated(old, _newMax);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    function emergencyWithdraw(address token, uint256 amount) external onlyOwner {
        IERC20(token).safeTransfer(owner(), amount);
        emit EmergencyWithdraw(token, amount);
    }

    function emergencyWithdrawETH() external onlyOwner {
        uint256 balance = address(this).balance;
        if (balance == 0) revert ZeroAmount();
        (bool success, ) = payable(owner()).call{value: balance}("");
        if (!success) revert ETHTransferFailed();
        emit EmergencyETHWithdraw(balance);
    }

    receive() external payable {
        revert("Use buyTokensWithETH");
    }
}
