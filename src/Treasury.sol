// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/AccessControl.sol";

/// @title Treasury
/// @notice Holds ETH and ERC-20 tokens on behalf of the DAO
/// @dev Only the Timelock (EXECUTOR_ROLE) can move funds or change parameters
contract Treasury is AccessControl {
    using SafeERC20 for IERC20;

    // ─── Roles ────────────────────────────────────────────────────────────────
    bytes32 public constant EXECUTOR_ROLE = keccak256("EXECUTOR_ROLE");

    // ─── State ────────────────────────────────────────────────────────────────
    uint256 public feePercentage; // basis points (e.g. 100 = 1%)

    // ─── Events ───────────────────────────────────────────────────────────────
    event ETHReceived(address indexed sender, uint256 amount);
    event ETHTransferred(address indexed to, uint256 amount);
    event ERC20Transferred(address indexed token, address indexed to, uint256 amount);
    event FeePercentageChanged(uint256 oldFee, uint256 newFee);

    // ─── Constructor ──────────────────────────────────────────────────────────
    /// @param timelockAddress The Timelock contract that controls this treasury
    constructor(address timelockAddress) {
        require(timelockAddress != address(0), "Zero timelock");

        // Timelock is the admin and executor
        _grantRole(DEFAULT_ADMIN_ROLE, timelockAddress);
        _grantRole(EXECUTOR_ROLE,      timelockAddress);

        feePercentage = 100; // 1% default
    }

    // ─── Receive ETH ──────────────────────────────────────────────────────────
    receive() external payable {
        emit ETHReceived(msg.sender, msg.value);
    }

    // ─── Executor-only functions ───────────────────────────────────────────────

    /// @notice Transfer ETH to any address (governance decision)
    function transferETH(address payable to, uint256 amount)
        external
        onlyRole(EXECUTOR_ROLE)
    {
        require(to != address(0), "Zero address");
        require(address(this).balance >= amount, "Insufficient ETH");

        (bool success, ) = to.call{value: amount}("");
        require(success, "ETH transfer failed");

        emit ETHTransferred(to, amount);
    }

    /// @notice Transfer ERC-20 tokens to any address (governance decision)
    function transferERC20(
        address token,
        address to,
        uint256 amount
    ) external onlyRole(EXECUTOR_ROLE) {
        require(to    != address(0), "Zero address");
        require(token != address(0), "Zero token");

        IERC20(token).safeTransfer(to, amount);
        emit ERC20Transferred(token, to, amount);
    }

    /// @notice Change the fee percentage (governance decision)
    /// @param newFee New fee in basis points (max 1000 = 10%)
    function setFeePercentage(uint256 newFee)
        external
        onlyRole(EXECUTOR_ROLE)
    {
        require(newFee <= 1000, "Fee too high");
        uint256 old = feePercentage;
        feePercentage = newFee;
        emit FeePercentageChanged(old, newFee);
    }

    // ─── View functions ───────────────────────────────────────────────────────

    /// @notice ETH balance of the treasury
    function ethBalance() external view returns (uint256) {
        return address(this).balance;
    }

    /// @notice ERC-20 balance of the treasury
    function tokenBalance(address token) external view returns (uint256) {
        return IERC20(token).balanceOf(address(this));
    }
}
