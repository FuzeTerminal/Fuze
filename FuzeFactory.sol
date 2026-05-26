// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./FuzePool.sol";

interface IFuzeV4HookAllowed {
    function setAllowedPool(address pool, bool allowed) external;
}

contract FuzeFactory {
    address public owner;
    address public vault;

    address public v4PoolManager;
    address public v4PositionManager;
    address public v4Hook;
    address public v4FeeLocker;
    address public universalRouter;
    address public wmon;

    uint256 public creationFee = 100 ether;
    uint256 public ignitionTargetMon = 20 ether;

    uint256 public fuzeTradeFeeBps = 60;
    uint256 public creatorTradeFeeBps = 60;
    uint256 public ignitionFeeBps = 100;

    uint256 public antiSnipeSeconds = 60;
    uint256 public antiSnipeMaxSupplyBps = 100;
    uint256 public bondingTokenPercentBps = 8000;

    uint24 public v4LpFee = 3000;
    int24 public tickSpacing = 60;
    int24 public tickLower = -887220;
    int24 public tickUpper = 887220;

    address[] public allPools;

    event PoolCreated(
        address indexed creator,
        address indexed pool,
        address indexed token,
        uint256 creationFee,
        uint256 initialBuy
    );

    event VaultUpdated(address vault);
    event OwnershipTransferred(address oldOwner, address newOwner);

    modifier onlyOwner() {
        require(msg.sender == owner, "OWN");
        _;
    }

    constructor(
        address vault_,
        address v4PoolManager_,
        address v4PositionManager_,
        address v4Hook_,
        address v4FeeLocker_,
        address universalRouter_,
        address wmon_
    ) {
        require(vault_ != address(0), "VLT");
        require(v4PoolManager_ != address(0), "PM");
        require(v4PositionManager_ != address(0), "POS");
        require(v4Hook_ != address(0), "HOOK");
        require(v4FeeLocker_ != address(0), "LOCKER");
        require(wmon_ != address(0), "WMON");

        owner = msg.sender;
        vault = vault_;
        v4PoolManager = v4PoolManager_;
        v4PositionManager = v4PositionManager_;
        v4Hook = v4Hook_;
        v4FeeLocker = v4FeeLocker_;
        universalRouter = universalRouter_;
        wmon = wmon_;
    }

    function createPool(
        string memory name_,
        string memory symbol_,
        string memory uri_
    ) external payable returns (address pool, address token) {
        return _createPool(name_, symbol_, uri_, bytes32(0));
    }

    function createPoolWithSalts(
        string memory name_,
        string memory symbol_,
        string memory uri_,
        bytes32 poolSalt_,
        bytes32 tokenSalt_
    ) external payable returns (address pool, address token) {
        tokenSalt_;
        return _createPool(name_, symbol_, uri_, poolSalt_);
    }

    function allPoolsLength() external view returns (uint256) {
        return allPools.length;
    }

    function setLaunchConfig(
        uint256 creationFee_,
        uint256 ignitionTargetMon_,
        uint256 fuzeTradeFeeBps_,
        uint256 creatorTradeFeeBps_,
        uint256 ignitionFeeBps_,
        uint256 antiSnipeSeconds_,
        uint256 antiSnipeMaxSupplyBps_,
        uint256 bondingTokenPercentBps_
    ) external onlyOwner {
        require(creationFee_ <= 10_000 ether, "CF");
        require(ignitionTargetMon_ > 0, "TGT");

        require(
            fuzeTradeFeeBps_ + creatorTradeFeeBps_ <= 500,
            "TF"
        );

        require(ignitionFeeBps_ <= 500, "IF");
        require(antiSnipeSeconds_ <= 3600, "AS");
        require(antiSnipeMaxSupplyBps_ <= 1000, "ASB");

        require(
            bondingTokenPercentBps_ >= 5000 &&
                bondingTokenPercentBps_ <= 9500,
            "BB"
        );

        creationFee = creationFee_;
        ignitionTargetMon = ignitionTargetMon_;
        fuzeTradeFeeBps = fuzeTradeFeeBps_;
        creatorTradeFeeBps = creatorTradeFeeBps_;
        ignitionFeeBps = ignitionFeeBps_;
        antiSnipeSeconds = antiSnipeSeconds_;
        antiSnipeMaxSupplyBps = antiSnipeMaxSupplyBps_;
        bondingTokenPercentBps = bondingTokenPercentBps_;
    }

    function setV4Config(
        address v4PoolManager_,
        address v4PositionManager_,
        address v4Hook_,
        address v4FeeLocker_,
        address universalRouter_,
        address wmon_,
        uint24 v4LpFee_,
        int24 tickSpacing_,
        int24 tickLower_,
        int24 tickUpper_
    ) external onlyOwner {
        require(v4PoolManager_ != address(0), "PM");
        require(v4PositionManager_ != address(0), "POS");
        require(v4Hook_ != address(0), "HOOK");
        require(v4FeeLocker_ != address(0), "LOCKER");
        require(wmon_ != address(0), "WMON");
        require(tickSpacing_ > 0, "SP");
        require(tickLower_ < tickUpper_, "TK");

        require(
            tickLower_ % tickSpacing_ == 0 &&
                tickUpper_ % tickSpacing_ == 0,
            "TS"
        );

        v4PoolManager = v4PoolManager_;
        v4PositionManager = v4PositionManager_;
        v4Hook = v4Hook_;
        v4FeeLocker = v4FeeLocker_;
        universalRouter = universalRouter_;
        wmon = wmon_;

        v4LpFee = v4LpFee_;
        tickSpacing = tickSpacing_;
        tickLower = tickLower_;
        tickUpper = tickUpper_;
    }

    function setVault(address newVault) external onlyOwner {
        require(newVault != address(0), "VLT");

        vault = newVault;

        emit VaultUpdated(newVault);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "OWN0");

        emit OwnershipTransferred(owner, newOwner);

        owner = newOwner;
    }

    function _createPool(
        string memory name_,
        string memory symbol_,
        string memory uri_,
        bytes32 poolSalt_
    ) internal returns (address pool, address token) {
        require(msg.value >= creationFee, "FEE");

        uint256 initialBuy = msg.value - creationFee;

        FuzePool.PoolConfig memory config = FuzePool.PoolConfig({
            factory: address(this),
            creator: msg.sender,
            vault: vault,
            v4PoolManager: v4PoolManager,
            v4PositionManager: v4PositionManager,
            v4Hook: v4Hook,
            v4FeeLocker: v4FeeLocker,
            wmon: wmon,
            ignitionTargetMon: ignitionTargetMon,
            fuzeTradeFeeBps: fuzeTradeFeeBps,
            creatorTradeFeeBps: creatorTradeFeeBps,
            ignitionFeeBps: ignitionFeeBps,
            antiSnipeSeconds: antiSnipeSeconds,
            antiSnipeMaxSupplyBps: antiSnipeMaxSupplyBps,
            bondingTokenPercentBps: bondingTokenPercentBps,
            reservedTokenSupply: 0,
            v4LpFee: v4LpFee,
            tickSpacing: tickSpacing,
            tickLower: tickLower,
            tickUpper: tickUpper
        });

        FuzePool newPool = new FuzePool{salt: poolSalt_}(
            name_,
            symbol_,
            uri_,
            config
        );

        pool = address(newPool);
        token = address(newPool.token());

        IFuzeV4FeeLocker(v4FeeLocker).setAllowedPool(pool, true);
        IFuzeV4HookAllowed(v4Hook).setAllowedPool(pool, true);

        allPools.push(pool);

        _sendMon(vault, creationFee);

        if (initialBuy > 0) {
            newPool.buyForInitialCreator{value: initialBuy}(msg.sender);
        }

        emit PoolCreated(
            msg.sender,
            pool,
            token,
            creationFee,
            initialBuy
        );
    }

    function _sendMon(address to, uint256 amount) internal {
        if (amount == 0) return;

        (bool ok, ) = payable(to).call{value: amount}("");

        require(ok, "MON");
    }
}
