// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {
    BeforeSwapDelta,
    BeforeSwapDeltaLibrary
} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";

contract FuzeV4Hook {
    using PoolIdLibrary for PoolKey;

    address public owner;
    address public factory;
    address public feeLocker;

    struct PoolConfig {
        address creator;
        address vault;
        uint256 fuzeFeeBps;
        uint256 creatorFeeBps;
        bool enabled;
    }

    mapping(bytes32 => PoolConfig) public poolConfigs;
    mapping(address => bool) public allowedPools;

    event FactoryUpdated(address indexed factory);
    event FeeLockerUpdated(address indexed feeLocker);
    event AllowedPoolUpdated(address indexed pool, bool allowed);
    event OwnershipTransferred(address indexed oldOwner, address indexed newOwner);

    event PoolConfigSet(
        bytes32 indexed poolId,
        address indexed creator,
        address indexed vault,
        uint256 fuzeFeeBps,
        uint256 creatorFeeBps
    );

    event PoolConfigDisabled(bytes32 indexed poolId);

    modifier onlyOwner() {
        require(msg.sender == owner, "NOT_OWNER");
        _;
    }

    modifier onlyFactoryOwnerOrPool() {
        require(
            msg.sender == factory ||
                msg.sender == owner ||
                allowedPools[msg.sender],
            "NOT_AUTHORIZED"
        );
        _;
    }

    constructor(address owner_) {
        require(owner_ != address(0), "ZERO_OWNER");
        owner = owner_;
    }

    function setFactory(address factory_) external onlyOwner {
        require(factory_ != address(0), "ZERO_FACTORY");
        factory = factory_;
        emit FactoryUpdated(factory_);
    }

    function setFeeLocker(address feeLocker_) external onlyOwner {
        require(feeLocker_ != address(0), "ZERO_FEE_LOCKER");
        feeLocker = feeLocker_;
        emit FeeLockerUpdated(feeLocker_);
    }

    function setAllowedPool(
        address pool,
        bool allowed
    ) external onlyFactoryOwnerOrPool {
        require(pool != address(0), "ZERO_POOL");
        allowedPools[pool] = allowed;
        emit AllowedPoolUpdated(pool, allowed);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "ZERO_OWNER");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function setPoolConfig(
        bytes32 poolId,
        address creator,
        address vault,
        uint256 fuzeFeeBps,
        uint256 creatorFeeBps
    ) public onlyFactoryOwnerOrPool {
        require(poolId != bytes32(0), "ZERO_POOL_ID");
        require(creator != address(0), "ZERO_CREATOR");
        require(vault != address(0), "ZERO_VAULT");
        require(fuzeFeeBps + creatorFeeBps <= 500, "FEE_TOO_HIGH");

        poolConfigs[poolId] = PoolConfig({
            creator: creator,
            vault: vault,
            fuzeFeeBps: fuzeFeeBps,
            creatorFeeBps: creatorFeeBps,
            enabled: true
        });

        emit PoolConfigSet(
            poolId,
            creator,
            vault,
            fuzeFeeBps,
            creatorFeeBps
        );
    }

    function setPoolConfigForKey(
        PoolKey calldata key,
        address creator,
        address vault,
        uint256 fuzeFeeBps,
        uint256 creatorFeeBps
    ) external onlyFactoryOwnerOrPool {
        PoolId poolId = key.toId();

        setPoolConfig(
            PoolId.unwrap(poolId),
            creator,
            vault,
            fuzeFeeBps,
            creatorFeeBps
        );
    }

    function disablePoolConfig(
        bytes32 poolId
    ) external onlyFactoryOwnerOrPool {
        require(poolId != bytes32(0), "ZERO_POOL_ID");
        require(poolConfigs[poolId].enabled, "POOL_NOT_ENABLED");

        poolConfigs[poolId].enabled = false;

        emit PoolConfigDisabled(poolId);
    }

    function isPoolEnabled(
        bytes32 poolId
    ) external view returns (bool) {
        return poolConfigs[poolId].enabled;
    }

    function getPoolConfig(
        bytes32 poolId
    )
        external
        view
        returns (
            address creator,
            address vault,
            uint256 fuzeFeeBps,
            uint256 creatorFeeBps,
            bool enabled
        )
    {
        PoolConfig memory cfg = poolConfigs[poolId];

        return (
            cfg.creator,
            cfg.vault,
            cfg.fuzeFeeBps,
            cfg.creatorFeeBps,
            cfg.enabled
        );
    }

    function getHookPermissions()
        public
        pure
        returns (Hooks.Permissions memory)
    {
        return Hooks.Permissions({
            beforeInitialize: false,
            afterInitialize: false,
            beforeAddLiquidity: false,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: false,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    function beforeSwap(
        address,
        PoolKey calldata key,
        SwapParams calldata,
        bytes calldata
    )
        external
        view
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        PoolId poolId = key.toId();

        PoolConfig memory cfg = poolConfigs[PoolId.unwrap(poolId)];

        require(cfg.enabled, "FUZE_POOL_NOT_REGISTERED");

        return (
            this.beforeSwap.selector,
            BeforeSwapDeltaLibrary.ZERO_DELTA,
            0
        );
    }
}