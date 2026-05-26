// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IFuzeV4PositionManager {
    function modifyLiquidities(
        bytes calldata unlockData,
        uint256 deadline
    ) external payable;

    function ownerOf(uint256 tokenId) external view returns (address);
}

contract FuzeV4FeeLocker is IERC721Receiver {
    address public owner;
    address public factory;
    address public immutable positionManager;
    address public immutable wmon;

    uint256 public constant BPS_DENOMINATOR = 10_000;

    struct FeeSplit {
        address creator;
        address vault;
        uint256 creatorBps;
        uint256 fuzeBps;
        bool registered;
    }

    mapping(address => bool) public allowedPools;
    mapping(uint256 => FeeSplit) public feeSplits;

    mapping(uint256 => mapping(address => uint256)) public pendingCreatorFees;
    mapping(uint256 => mapping(address => uint256)) public pendingFuzeFees;

    mapping(address => uint256) public totalPendingCreatorByToken;
    mapping(address => uint256) public totalPendingFuzeByToken;

    event FactoryUpdated(address indexed factory);
    event AllowedPoolUpdated(address indexed pool, bool allowed);

    event PositionRegistered(
        uint256 indexed tokenId,
        address indexed creator,
        address indexed vault,
        uint256 creatorBps,
        uint256 fuzeBps
    );

    event FeesHarvested(
        uint256 indexed tokenId,
        address indexed token,
        uint256 creatorAmount,
        uint256 fuzeAmount
    );

    event CreatorFeesClaimed(
        uint256 indexed tokenId,
        address indexed token,
        address indexed creator,
        uint256 amount
    );

    event FuzeFeesClaimed(
        uint256 indexed tokenId,
        address indexed token,
        address indexed vault,
        uint256 amount
    );

    modifier onlyOwner() {
        require(msg.sender == owner, "NOT_OWNER");
        _;
    }

    modifier onlyFactoryOrOwner() {
        require(
            msg.sender == factory || msg.sender == owner,
            "NOT_FACTORY_OR_OWNER"
        );
        _;
    }

    modifier onlyAllowedPoolOrOwner() {
        require(
            msg.sender == owner || allowedPools[msg.sender],
            "NOT_ALLOWED_POOL"
        );
        _;
    }

    constructor(address positionManager_, address wmon_) {
        require(positionManager_ != address(0), "ZERO_POSITION_MANAGER");
        require(wmon_ != address(0), "ZERO_WMON");

        owner = msg.sender;
        positionManager = positionManager_;
        wmon = wmon_;
    }

    receive() external payable {}

    function setFactory(address factory_) external onlyOwner {
        require(factory_ != address(0), "ZERO_FACTORY");
        factory = factory_;
        emit FactoryUpdated(factory_);
    }

    function setAllowedPool(address pool, bool allowed) external onlyFactoryOrOwner {
        require(pool != address(0), "ZERO_POOL");

        allowedPools[pool] = allowed;

        emit AllowedPoolUpdated(pool, allowed);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "ZERO_OWNER");
        owner = newOwner;
    }

    function registerPosition(
        uint256 tokenId,
        address creator,
        address vault,
        uint256 creatorBps,
        uint256 fuzeBps
    ) external onlyAllowedPoolOrOwner {
        require(creator != address(0), "ZERO_CREATOR");
        require(vault != address(0), "ZERO_VAULT");
        require(creatorBps + fuzeBps == BPS_DENOMINATOR, "BAD_SPLIT");

        require(
            IFuzeV4PositionManager(positionManager).ownerOf(tokenId) == address(this),
            "LOCKER_NOT_OWNER"
        );

        require(!feeSplits[tokenId].registered, "ALREADY_REGISTERED");

        feeSplits[tokenId] = FeeSplit({
            creator: creator,
            vault: vault,
            creatorBps: creatorBps,
            fuzeBps: fuzeBps,
            registered: true
        });

        emit PositionRegistered(
            tokenId,
            creator,
            vault,
            creatorBps,
            fuzeBps
        );
    }

    /*
        Harvest haalt fees uit Uniswap v4 en boekt ze intern op.
        Het betaalt NIETS direct uit.
        Daarna kan creator alleen zijn deel claimen,
        en FUZE/vault alleen het FUZE-deel.
    */
    function harvestFees(
        uint256 tokenId,
        bytes calldata unlockData,
        address token0,
        address token1,
        uint256 deadline
    ) public {
        FeeSplit memory split = feeSplits[tokenId];

        require(split.registered, "POSITION_NOT_REGISTERED");

        require(
            msg.sender == split.creator ||
                msg.sender == split.vault ||
                msg.sender == owner,
            "NOT_AUTHORIZED"
        );

        uint256 before0 = _balanceOf(token0);
        uint256 before1 = token1 == token0 ? 0 : _balanceOf(token1);

        IFuzeV4PositionManager(positionManager).modifyLiquidities(
            unlockData,
            deadline
        );

        uint256 after0 = _balanceOf(token0);
        uint256 harvested0 = after0 > before0 ? after0 - before0 : 0;

        if (harvested0 > 0) {
            _bookPending(tokenId, token0, harvested0, split);
        }

        if (token1 != token0) {
            uint256 after1 = _balanceOf(token1);
            uint256 harvested1 = after1 > before1 ? after1 - before1 : 0;

            if (harvested1 > 0) {
                _bookPending(tokenId, token1, harvested1, split);
            }
        }
    }

    /*
        Backwards compatible:
        oude frontend/Admin die collectFees roept blijft werken,
        maar deze functie harvest nu alleen naar pending balances.
    */
    function collectFees(
        uint256 tokenId,
        bytes calldata unlockData,
        address token0,
        address token1,
        uint256 deadline
    ) external {
        harvestFees(tokenId, unlockData, token0, token1, deadline);
    }

    function _bookPending(
        uint256 tokenId,
        address token,
        uint256 amount,
        FeeSplit memory split
    ) internal {
        uint256 creatorAmount = (amount * split.creatorBps) / BPS_DENOMINATOR;
        uint256 fuzeAmount = amount - creatorAmount;

        if (creatorAmount > 0) {
            pendingCreatorFees[tokenId][token] += creatorAmount;
            totalPendingCreatorByToken[token] += creatorAmount;
        }

        if (fuzeAmount > 0) {
            pendingFuzeFees[tokenId][token] += fuzeAmount;
            totalPendingFuzeByToken[token] += fuzeAmount;
        }

        emit FeesHarvested(
            tokenId,
            token,
            creatorAmount,
            fuzeAmount
        );
    }

    function claimCreatorFees(uint256 tokenId, address token) public {
        FeeSplit memory split = feeSplits[tokenId];

        require(split.registered, "POSITION_NOT_REGISTERED");
        require(msg.sender == split.creator, "NOT_CREATOR");

        uint256 amount = pendingCreatorFees[tokenId][token];
        require(amount > 0, "NO_CREATOR_FEES");

        pendingCreatorFees[tokenId][token] = 0;
        totalPendingCreatorByToken[token] -= amount;

        _sendToken(token, payable(split.creator), amount);

        emit CreatorFeesClaimed(
            tokenId,
            token,
            split.creator,
            amount
        );
    }

    function claimFuzeFees(uint256 tokenId, address token) public {
        FeeSplit memory split = feeSplits[tokenId];

        require(split.registered, "POSITION_NOT_REGISTERED");

        require(
            msg.sender == split.vault || msg.sender == owner,
            "NOT_VAULT_OR_OWNER"
        );

        uint256 amount = pendingFuzeFees[tokenId][token];
        require(amount > 0, "NO_FUZE_FEES");

        pendingFuzeFees[tokenId][token] = 0;
        totalPendingFuzeByToken[token] -= amount;

        _sendToken(token, payable(split.vault), amount);

        emit FuzeFeesClaimed(
            tokenId,
            token,
            split.vault,
            amount
        );
    }

    function claimCreatorFeesBatch(
        uint256 tokenId,
        address[] calldata tokens
    ) external {
        for (uint256 i = 0; i < tokens.length; i++) {
            claimCreatorFees(tokenId, tokens[i]);
        }
    }

    function claimFuzeFeesBatch(
        uint256 tokenId,
        address[] calldata tokens
    ) external {
        for (uint256 i = 0; i < tokens.length; i++) {
            claimFuzeFees(tokenId, tokens[i]);
        }
    }

    function pendingCreator(
        uint256 tokenId,
        address token
    ) external view returns (uint256) {
        return pendingCreatorFees[tokenId][token];
    }

    function pendingFuze(
        uint256 tokenId,
        address token
    ) external view returns (uint256) {
        return pendingFuzeFees[tokenId][token];
    }

    function _balanceOf(address token) internal view returns (uint256) {
        if (token == address(0)) {
            return address(this).balance;
        }

        return IERC20(token).balanceOf(address(this));
    }

    function _sendToken(
        address token,
        address payable to,
        uint256 amount
    ) internal {
        require(to != address(0), "ZERO_TO");

        if (token == address(0)) {
            (bool ok, ) = to.call{value: amount}("");
            require(ok, "MON_SEND_FAILED");
            return;
        }

        require(
            IERC20(token).transfer(to, amount),
            "TOKEN_SEND_FAILED"
        );
    }

    function rescueToken(address token, address to) external onlyOwner {
        require(to != address(0), "ZERO_TO");
        require(token != address(0), "ZERO_TOKEN");

        uint256 bal = IERC20(token).balanceOf(address(this));
        uint256 locked = totalPendingCreatorByToken[token] +
            totalPendingFuzeByToken[token];

        require(bal > locked, "NO_RESCUABLE_TOKEN");

        uint256 rescueAmount = bal - locked;

        require(
            IERC20(token).transfer(to, rescueAmount),
            "TRANSFER_FAILED"
        );
    }

    function rescueMON(address payable to) external onlyOwner {
        require(to != address(0), "ZERO_TO");

        uint256 bal = address(this).balance;
        uint256 locked = totalPendingCreatorByToken[address(0)] +
            totalPendingFuzeByToken[address(0)];

        require(bal > locked, "NO_RESCUABLE_MON");

        uint256 rescueAmount = bal - locked;

        (bool ok, ) = to.call{value: rescueAmount}("");

        require(ok, "MON_SEND_FAILED");
    }

    function onERC721Received(
        address,
        address,
        uint256,
        bytes calldata
    ) external pure override returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }
}