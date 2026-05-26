// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20Vault {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
}

contract FuzeVault {
    address public owner;
    address public pendingOwner;

    event Deposit(address indexed from, uint256 amount);
    event Claimed(address indexed to, uint256 amount);
    event TokenClaimed(address indexed token, address indexed to, uint256 amount);
    event OwnershipTransferStarted(address indexed oldOwner, address indexed pendingOwner);
    event OwnershipTransferred(address indexed oldOwner, address indexed newOwner);

    modifier onlyOwner() {
        require(msg.sender == owner, "NOT_OWNER");
        _;
    }

    constructor(address owner_) {
        require(owner_ != address(0), "ZERO_OWNER");
        owner = owner_;
    }

    receive() external payable {
        emit Deposit(msg.sender, msg.value);
    }

    function claim(address payable to, uint256 amount) external onlyOwner {
        require(to != address(0), "ZERO_TO");
        require(amount > 0, "ZERO_AMOUNT");
        require(amount <= address(this).balance, "INSUFFICIENT_BALANCE");

        (bool ok, ) = to.call{value: amount}("");
        require(ok, "TRANSFER_FAILED");

        emit Claimed(to, amount);
    }

    function claimAll(address payable to) external onlyOwner {
        require(to != address(0), "ZERO_TO");

        uint256 amount = address(this).balance;
        require(amount > 0, "ZERO_BALANCE");

        (bool ok, ) = to.call{value: amount}("");
        require(ok, "TRANSFER_FAILED");

        emit Claimed(to, amount);
    }

    function tokenBalance(address token) external view returns (uint256) {
        require(token != address(0), "ZERO_TOKEN");
        return IERC20Vault(token).balanceOf(address(this));
    }

    function claimToken(address token, address to, uint256 amount) external onlyOwner {
        require(token != address(0), "ZERO_TOKEN");
        require(to != address(0), "ZERO_TO");
        require(amount > 0, "ZERO_AMOUNT");

        uint256 balance = IERC20Vault(token).balanceOf(address(this));
        require(amount <= balance, "INSUFFICIENT_TOKEN_BALANCE");

        bool ok = IERC20Vault(token).transfer(to, amount);
        require(ok, "TOKEN_TRANSFER_FAILED");

        emit TokenClaimed(token, to, amount);
    }

    function claimAllToken(address token, address to) external onlyOwner {
        require(token != address(0), "ZERO_TOKEN");
        require(to != address(0), "ZERO_TO");

        uint256 amount = IERC20Vault(token).balanceOf(address(this));
        require(amount > 0, "ZERO_TOKEN_BALANCE");

        bool ok = IERC20Vault(token).transfer(to, amount);
        require(ok, "TOKEN_TRANSFER_FAILED");

        emit TokenClaimed(token, to, amount);
    }

    function startOwnershipTransfer(address newOwner) external onlyOwner {
        require(newOwner != address(0), "ZERO_OWNER");
        pendingOwner = newOwner;

        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        require(msg.sender == pendingOwner, "NOT_PENDING_OWNER");

        address oldOwner = owner;
        owner = pendingOwner;
        pendingOwner = address(0);

        emit OwnershipTransferred(oldOwner, owner);
    }

    function cancelOwnershipTransfer() external onlyOwner {
        pendingOwner = address(0);
    }
}