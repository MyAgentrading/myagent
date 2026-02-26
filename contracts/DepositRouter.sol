// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

interface IMYAToken {
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IMYAPriceOracle {
    function usdcToMYA(uint256 usdcAmount) external view returns (uint256);
}

/**
 * @title Deposit Router
 * @dev Routes user deposits: splits USDC between Hyperliquid bridge and MYA purchase
 * 
 * Flow:
 * 1. User deposits USDC with split percentage
 * 2. X% goes to Hyperliquid for trading
 * 3. Y% converts to MYA tokens for platform usage
 */
contract DepositRouter is AccessControl, ReentrancyGuard {
    using SafeERC20 for IERC20;

    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");
    bytes32 public constant OPERATOR_ROLE = keccak256("OPERATOR_ROLE");

    IERC20 public immutable usdc;
    IMYAToken public immutable myaToken;
    IMYAPriceOracle public priceOracle;

    address public hyperliquidBridge;
    address public treasury;
    address public myaPool; // Pool holding MYA for sales

    // Minimum MYA percentage required (e.g., 5%)
    uint256 public minMYAPercentage = 500; // 5% in basis points
    uint256 public constant BASIS_POINTS = 10000;

    // User balances
    mapping(address => uint256) public userMYABalance;
    mapping(address => uint256) public userTotalDeposited;

    event Deposited(
        address indexed user,
        uint256 totalUsdc,
        uint256 toHyperliquid,
        uint256 toMYA,
        uint256 myaReceived
    );
    event MYAPurchased(address indexed user, uint256 usdcSpent, uint256 myaReceived);
    event Withdrawn(address indexed user, uint256 amount);
    event ConfigUpdated(string param, address value);

    constructor(
        address _usdc,
        address _myaToken,
        address _priceOracle,
        address _hyperliquidBridge,
        address _treasury,
        address _myaPool
    ) {
        require(_usdc != address(0), "Invalid USDC");
        require(_myaToken != address(0), "Invalid MYA");
        require(_priceOracle != address(0), "Invalid oracle");
        require(_hyperliquidBridge != address(0), "Invalid bridge");
        require(_treasury != address(0), "Invalid treasury");
        require(_myaPool != address(0), "Invalid MYA pool");

        usdc = IERC20(_usdc);
        myaToken = IMYAToken(_myaToken);
        priceOracle = IMYAPriceOracle(_priceOracle);
        hyperliquidBridge = _hyperliquidBridge;
        treasury = _treasury;
        myaPool = _myaPool;

        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(ADMIN_ROLE, msg.sender);
        _grantRole(OPERATOR_ROLE, msg.sender);
    }

    /**
     * @dev Deposit USDC with split between Hyperliquid and MYA
     * @param totalAmount Total USDC to deposit
     * @param myaPercentage Percentage to convert to MYA (in basis points, e.g., 1000 = 10%)
     */
    function deposit(uint256 totalAmount, uint256 myaPercentage) external nonReentrant {
        require(totalAmount > 0, "Amount must be > 0");
        require(myaPercentage >= minMYAPercentage, "MYA percentage too low");
        require(myaPercentage <= BASIS_POINTS, "Invalid percentage");

        // Transfer USDC from user
        usdc.safeTransferFrom(msg.sender, address(this), totalAmount);

        // Calculate split
        uint256 toMYA = (totalAmount * myaPercentage) / BASIS_POINTS;
        uint256 toHyperliquid = totalAmount - toMYA;

        // Send to Hyperliquid bridge
        if (toHyperliquid > 0) {
            usdc.safeTransfer(hyperliquidBridge, toHyperliquid);
        }

        // Convert to MYA
        uint256 myaReceived = 0;
        if (toMYA > 0) {
            myaReceived = _purchaseMYA(msg.sender, toMYA);
        }

        userTotalDeposited[msg.sender] += totalAmount;

        emit Deposited(msg.sender, totalAmount, toHyperliquid, toMYA, myaReceived);
    }

    /**
     * @dev Purchase MYA tokens with USDC
     * @param amount USDC amount to spend on MYA
     */
    function purchaseMYA(uint256 amount) external nonReentrant {
        require(amount > 0, "Amount must be > 0");
        
        usdc.safeTransferFrom(msg.sender, address(this), amount);
        uint256 myaReceived = _purchaseMYA(msg.sender, amount);
        
        emit MYAPurchased(msg.sender, amount, myaReceived);
    }

    /**
     * @dev Internal function to purchase MYA
     */
    function _purchaseMYA(address user, uint256 usdcAmount) internal returns (uint256) {
        // Get MYA amount from oracle
        uint256 myaAmount = priceOracle.usdcToMYA(usdcAmount);
        require(myaAmount > 0, "MYA amount is 0");

        // Check pool has enough MYA
        require(myaToken.balanceOf(myaPool) >= myaAmount, "Insufficient MYA in pool");

        // Send USDC to treasury
        usdc.safeTransfer(treasury, usdcAmount);

        // Transfer MYA from pool to this contract
        // Note: Pool must have approved this contract
        require(myaToken.transfer(user, myaAmount), "MYA transfer failed");

        userMYABalance[user] += myaAmount;

        return myaAmount;
    }

    /**
     * @dev Get user's MYA balance in the platform
     */
    function getUserMYABalance(address user) external view returns (uint256) {
        return userMYABalance[user];
    }

    /**
     * @dev Get current MYA price quote
     * @param usdcAmount USDC amount to quote
     * @return myaAmount Estimated MYA tokens
     */
    function quoteMYA(uint256 usdcAmount) external view returns (uint256 myaAmount) {
        return priceOracle.usdcToMYA(usdcAmount);
    }

    /**
     * @dev Set minimum MYA percentage
     */
    function setMinMYAPercentage(uint256 newMin) external onlyRole(ADMIN_ROLE) {
        require(newMin <= 5000, "Max 50%");
        minMYAPercentage = newMin;
    }

    /**
     * @dev Update Hyperliquid bridge address
     */
    function setHyperliquidBridge(address newBridge) external onlyRole(ADMIN_ROLE) {
        require(newBridge != address(0), "Invalid address");
        hyperliquidBridge = newBridge;
        emit ConfigUpdated("hyperliquidBridge", newBridge);
    }

    /**
     * @dev Update treasury address
     */
    function setTreasury(address newTreasury) external onlyRole(ADMIN_ROLE) {
        require(newTreasury != address(0), "Invalid address");
        treasury = newTreasury;
        emit ConfigUpdated("treasury", newTreasury);
    }

    /**
     * @dev Update MYA pool address
     */
    function setMYAPool(address newPool) external onlyRole(ADMIN_ROLE) {
        require(newPool != address(0), "Invalid address");
        myaPool = newPool;
        emit ConfigUpdated("myaPool", newPool);
    }

    /**
     * @dev Update price oracle address
     */
    function setPriceOracle(address newOracle) external onlyRole(ADMIN_ROLE) {
        require(newOracle != address(0), "Invalid address");
        priceOracle = IMYAPriceOracle(newOracle);
        emit ConfigUpdated("priceOracle", newOracle);
    }

    /**
     * @dev Emergency withdraw stuck tokens
     */
    function emergencyWithdraw(address token, uint256 amount) external onlyRole(DEFAULT_ADMIN_ROLE) {
        IERC20(token).safeTransfer(msg.sender, amount);
    }
}
