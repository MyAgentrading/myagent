// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/AccessControl.sol";

/**
 * @title MYA Timelock Controller
 * @dev Adds time delay to critical admin functions for security
 * @notice Ensures transparency and gives users time to react to changes
 * 
 * Features:
 * - Minimum 24-hour delay on critical operations
 * - Queue system for pending transactions
 * - Cancel functionality for queued transactions
 * - Grace period for execution window
 * 
 * Use Cases:
 * - Treasury address changes
 * - Oracle price bound changes
 * - Admin role transfers
 * - Contract upgrades
 */
contract MYATimelock is AccessControl {
    using SafeERC20 for IERC20;
    bytes32 public constant PROPOSER_ROLE = keccak256("PROPOSER_ROLE");
    bytes32 public constant EXECUTOR_ROLE = keccak256("EXECUTOR_ROLE");
    bytes32 public constant CANCELLER_ROLE = keccak256("CANCELLER_ROLE");

    // Minimum delay for transactions (24 hours)
    uint256 public constant MIN_DELAY = 24 hours;
    
    // Maximum delay (30 days)
    uint256 public constant MAX_DELAY = 30 days;
    
    // Grace period after delay passes (7 days)
    uint256 public constant GRACE_PERIOD = 7 days;

    // Current delay setting
    uint256 public delay;

    // Transaction state
    enum TxState { NonExistent, Queued, Executed, Cancelled }

    struct QueuedTransaction {
        address target;
        uint256 value;
        bytes data;
        uint256 eta;        // Execution time allowed
        TxState state;
        string description;
    }

    // Transaction ID => Transaction
    mapping(bytes32 => QueuedTransaction) public queuedTransactions;
    
    // List of all transaction IDs
    bytes32[] public transactionIds;

    // Custom errors
    error DelayTooShort(uint256 delay, uint256 minimum);
    error DelayTooLong(uint256 delay, uint256 maximum);
    error TransactionAlreadyQueued(bytes32 txId);
    error TransactionNotQueued(bytes32 txId);
    error TransactionNotReady(uint256 eta, uint256 currentTime);
    error TransactionExpired(uint256 expiry, uint256 currentTime);
    error TransactionExecutionFailed();
    error ZeroAddress();

    event TransactionQueued(
        bytes32 indexed txId,
        address indexed target,
        uint256 value,
        bytes data,
        uint256 eta,
        string description
    );
    event TransactionExecuted(bytes32 indexed txId);
    event TransactionCancelled(bytes32 indexed txId);
    event DelayUpdated(uint256 oldDelay, uint256 newDelay);

    constructor(uint256 _delay) {
        if (_delay < MIN_DELAY) revert DelayTooShort(_delay, MIN_DELAY);
        if (_delay > MAX_DELAY) revert DelayTooLong(_delay, MAX_DELAY);

        delay = _delay;

        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(PROPOSER_ROLE, msg.sender);
        _grantRole(EXECUTOR_ROLE, msg.sender);
        _grantRole(CANCELLER_ROLE, msg.sender);
    }

    /**
     * @dev Queue a transaction for execution after delay
     * @param target Contract to call
     * @param value ETH value to send
     * @param data Calldata for the function
     * @param description Human-readable description
     * @return txId Transaction ID
     */
    function queueTransaction(
        address target,
        uint256 value,
        bytes calldata data,
        string calldata description
    ) external onlyRole(PROPOSER_ROLE) returns (bytes32 txId) {
        if (target == address(0)) revert ZeroAddress();

        uint256 eta = block.timestamp + delay;
        txId = keccak256(abi.encode(target, value, data, eta));

        if (queuedTransactions[txId].state == TxState.Queued) {
            revert TransactionAlreadyQueued(txId);
        }

        queuedTransactions[txId] = QueuedTransaction({
            target: target,
            value: value,
            data: data,
            eta: eta,
            state: TxState.Queued,
            description: description
        });

        transactionIds.push(txId);

        emit TransactionQueued(txId, target, value, data, eta, description);
    }

    /**
     * @dev Execute a queued transaction after delay has passed
     * @param txId Transaction ID to execute
     */
    function executeTransaction(bytes32 txId) external payable onlyRole(EXECUTOR_ROLE) {
        QueuedTransaction storage txn = queuedTransactions[txId];
        
        if (txn.state != TxState.Queued) revert TransactionNotQueued(txId);
        if (block.timestamp < txn.eta) revert TransactionNotReady(txn.eta, block.timestamp);
        if (block.timestamp > txn.eta + GRACE_PERIOD) revert TransactionExpired(txn.eta + GRACE_PERIOD, block.timestamp);

        txn.state = TxState.Executed;

        (bool success, ) = txn.target.call{value: txn.value}(txn.data);
        if (!success) revert TransactionExecutionFailed();

        emit TransactionExecuted(txId);
    }

    /**
     * @dev Cancel a queued transaction
     * @param txId Transaction ID to cancel
     */
    function cancelTransaction(bytes32 txId) external onlyRole(CANCELLER_ROLE) {
        QueuedTransaction storage txn = queuedTransactions[txId];
        
        if (txn.state != TxState.Queued) revert TransactionNotQueued(txId);

        txn.state = TxState.Cancelled;

        emit TransactionCancelled(txId);
    }

    /**
     * @dev Update the delay (requires going through timelock itself)
     * @param newDelay New delay in seconds
     */
    function setDelay(uint256 newDelay) external {
        require(msg.sender == address(this), "Must go through timelock");
        if (newDelay < MIN_DELAY) revert DelayTooShort(newDelay, MIN_DELAY);
        if (newDelay > MAX_DELAY) revert DelayTooLong(newDelay, MAX_DELAY);

        uint256 oldDelay = delay;
        delay = newDelay;

        emit DelayUpdated(oldDelay, newDelay);
    }

    /**
     * @dev Get transaction state
     * @param txId Transaction ID
     * @return Transaction state enum
     */
    function getTransactionState(bytes32 txId) external view returns (TxState) {
        return queuedTransactions[txId].state;
    }

    /**
     * @dev Get transaction details
     * @param txId Transaction ID
     * @return target Target contract
     * @return value ETH value
     * @return data Calldata
     * @return eta Execution time allowed
     * @return state Transaction state
     * @return description Description
     */
    function getTransaction(bytes32 txId) external view returns (
        address target,
        uint256 value,
        bytes memory data,
        uint256 eta,
        TxState state,
        string memory description
    ) {
        QueuedTransaction storage txn = queuedTransactions[txId];
        return (txn.target, txn.value, txn.data, txn.eta, txn.state, txn.description);
    }

    /**
     * @dev Get all pending transactions
     * @return Array of pending transaction IDs
     */
    function getPendingTransactions() external view returns (bytes32[] memory) {
        uint256 pendingCount = 0;
        
        for (uint256 i = 0; i < transactionIds.length; i++) {
            if (queuedTransactions[transactionIds[i]].state == TxState.Queued) {
                pendingCount++;
            }
        }

        bytes32[] memory pending = new bytes32[](pendingCount);
        uint256 index = 0;
        
        for (uint256 i = 0; i < transactionIds.length; i++) {
            if (queuedTransactions[transactionIds[i]].state == TxState.Queued) {
                pending[index] = transactionIds[i];
                index++;
            }
        }

        return pending;
    }

    /**
     * @dev Check if transaction is ready to execute
     * @param txId Transaction ID
     * @return isReady Whether transaction can be executed
     * @return timeUntilReady Seconds until ready (0 if ready)
     * @return timeUntilExpiry Seconds until expiry
     */
    function canExecute(bytes32 txId) external view returns (
        bool isReady,
        uint256 timeUntilReady,
        uint256 timeUntilExpiry
    ) {
        QueuedTransaction storage txn = queuedTransactions[txId];
        
        if (txn.state != TxState.Queued) {
            return (false, 0, 0);
        }

        if (block.timestamp < txn.eta) {
            timeUntilReady = txn.eta - block.timestamp;
            timeUntilExpiry = txn.eta + GRACE_PERIOD - block.timestamp;
            return (false, timeUntilReady, timeUntilExpiry);
        }

        if (block.timestamp > txn.eta + GRACE_PERIOD) {
            return (false, 0, 0);
        }

        timeUntilExpiry = txn.eta + GRACE_PERIOD - block.timestamp;
        return (true, 0, timeUntilExpiry);
    }

    /**
     * @dev Get timelock configuration
     * @return _delay Current delay
     * @return _minDelay Minimum delay
     * @return _maxDelay Maximum delay
     * @return _gracePeriod Grace period
     */
    function getConfig() external view returns (
        uint256 _delay,
        uint256 _minDelay,
        uint256 _maxDelay,
        uint256 _gracePeriod
    ) {
        return (delay, MIN_DELAY, MAX_DELAY, GRACE_PERIOD);
    }

    /**
     * @dev Recover accidentally sent tokens
     */
    function recoverTokens(address token, uint256 amount) external onlyRole(DEFAULT_ADMIN_ROLE) {
        IERC20(token).safeTransfer(msg.sender, amount);
    }

    /**
     * @dev Receive ETH for transactions that need to send ETH
     */
    receive() external payable {}
}
