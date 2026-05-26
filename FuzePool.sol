// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./FuzeToken.sol";
import "./IFuzeV4Hook.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {ActionConstants} from "@uniswap/v4-periphery/src/libraries/ActionConstants.sol";

interface IERC20Like {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IWrappedNative is IERC20Like {
    function deposit() external payable;
}

interface IPositionManager {
    function modifyLiquidities(
        bytes calldata unlockData,
        uint256 deadline
    ) external payable;
}

interface IFuzeV4FeeLocker {
    function setAllowedPool(address pool, bool allowed) external;

    function registerPosition(
        uint256 tokenId,
        address creator,
        address vault,
        uint256 creatorBps,
        uint256 fuzeBps
    ) external;
}

interface IFuzeV4PositionManager is IPositionManager {
    function nextTokenId() external view returns (uint256);
}

library Actions {
    uint256 internal constant MINT_POSITION = 0x02;
    uint256 internal constant SETTLE = 0x0b;
    uint256 internal constant SWEEP = 0x14;
}

contract FuzePool {
    using PoolIdLibrary for PoolKey;

    uint256 public constant TOTAL_SUPPLY = 1_000_000_000 ether;
    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint256 internal constant Q96 = 0x1000000000000000000000000;

    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;

    struct PoolConfig {
        address factory;
        address creator;
        address vault;
        address v4PoolManager;
        address v4PositionManager;
        address v4Hook;
        address v4FeeLocker;
        address wmon;
        uint256 ignitionTargetMon;
        uint256 fuzeTradeFeeBps;
        uint256 creatorTradeFeeBps;
        uint256 ignitionFeeBps;
        uint256 antiSnipeSeconds;
        uint256 antiSnipeMaxSupplyBps;
        uint256 bondingTokenPercentBps;
        uint256 reservedTokenSupply;
        uint24 v4LpFee;
        int24 tickSpacing;
        int24 tickLower;
        int24 tickUpper;
    }

    address public immutable factory;
    address public immutable creator;
    address public immutable vault;
    address public immutable v4PoolManager;
    address public immutable v4PositionManager;
    address public immutable v4Hook;
    address public immutable v4FeeLocker;
    address public immutable wmon;

    uint256 public immutable createdAt;
    uint256 public immutable ignitionTargetMon;

    uint256 public immutable fuzeTradeFeeBps;
    uint256 public immutable creatorTradeFeeBps;
    uint256 public immutable totalTradeFeeBps;
    uint256 public immutable ignitionFeeBps;

    uint256 public immutable antiSnipeSeconds;
    uint256 public immutable antiSnipeMaxSupplyBps;

    uint256 public immutable bondingTokenPercentBps;
    uint256 public immutable bondingTokenSupply;
    uint256 public immutable liquidityTokenSupply;
    uint256 public immutable reservedTokenSupply;

    bool public reservedTokensClaimed;

    uint24 public immutable v4LpFee;
    int24 public immutable tickSpacing;
    int24 public immutable tickLower;
    int24 public immutable tickUpper;

    FuzeToken public token;

    bool public ignited;
    bool private locked;

    uint256 public reserveMon;
    uint256 public soldBondingTokens;
    uint256 public pendingCreatorFees;

    bytes32 public v4PoolId;
    uint256 public v4LpTokenId;

    event Buy(
        address indexed buyer,
        uint256 grossMonIn,
        uint256 netMonIn,
        uint256 fuzeFee,
        uint256 creatorFee,
        uint256 refund,
        uint256 tokenOut
    );

    event Sell(
        address indexed seller,
        uint256 tokenIn,
        uint256 grossMonOut,
        uint256 monOut,
        uint256 fuzeFee,
        uint256 creatorFee
    );

    event CreatorFeesClaimed(address indexed creator, uint256 amount);

    event IgniteStep(string step);

    event Ignited(
        address indexed token,
        bytes32 indexed v4PoolId,
        uint256 lpTokenId,
        uint256 monLiquidity,
        uint256 tokenLiquidity,
        uint256 ignitionFee
    );

    modifier nonReentrant() {
        require(!locked, "LOCKED");
        locked = true;
        _;
        locked = false;
    }

    modifier onlyFactory() {
        require(msg.sender == factory, "NOT_FACTORY");
        _;
    }

    constructor(
        string memory name_,
        string memory symbol_,
        string memory uri_,
        PoolConfig memory config_
    ) {
        require(config_.factory != address(0), "ZERO_FACTORY");
        require(config_.creator != address(0), "ZERO_CREATOR");
        require(config_.vault != address(0), "ZERO_VAULT");
        require(config_.v4PoolManager != address(0), "ZERO_POOL_MANAGER");
        require(config_.v4PositionManager != address(0), "ZERO_POSITION_MANAGER");
        require(config_.v4Hook != address(0), "ZERO_HOOK");
        require(config_.v4FeeLocker != address(0), "ZERO_FEE_LOCKER");
        require(config_.wmon != address(0), "ZERO_WMON");
        require(config_.ignitionTargetMon > 0, "ZERO_TARGET");

        require(
            config_.fuzeTradeFeeBps + config_.creatorTradeFeeBps <= 500,
            "TRADE_FEE_TOO_HIGH"
        );

        require(config_.ignitionFeeBps <= 500, "IGNITION_FEE_TOO_HIGH");
        require(config_.antiSnipeSeconds <= 3600, "ANTI_SNIPE_TOO_LONG");
        require(config_.antiSnipeMaxSupplyBps <= 1000, "ANTI_SNIPE_TOO_HIGH");

        require(
            config_.bondingTokenPercentBps >= 5000 &&
                config_.bondingTokenPercentBps <= 9500,
            "BAD_BONDING_BPS"
        );

        require(config_.tickSpacing > 0, "BAD_SPACING");
        require(config_.tickLower < config_.tickUpper, "BAD_TICKS");

        require(
            config_.tickLower % config_.tickSpacing == 0 &&
                config_.tickUpper % config_.tickSpacing == 0,
            "TICK_SPACING"
        );

        factory = config_.factory;
        creator = config_.creator;
        vault = config_.vault;
        v4PoolManager = config_.v4PoolManager;
        v4PositionManager = config_.v4PositionManager;
        v4Hook = config_.v4Hook;
        v4FeeLocker = config_.v4FeeLocker;
        wmon = config_.wmon;

        createdAt = block.timestamp;
        ignitionTargetMon = config_.ignitionTargetMon;

        fuzeTradeFeeBps = config_.fuzeTradeFeeBps;
        creatorTradeFeeBps = config_.creatorTradeFeeBps;

        totalTradeFeeBps =
            config_.fuzeTradeFeeBps +
            config_.creatorTradeFeeBps;

        ignitionFeeBps = config_.ignitionFeeBps;

        antiSnipeSeconds = config_.antiSnipeSeconds;
        antiSnipeMaxSupplyBps = config_.antiSnipeMaxSupplyBps;

        bondingTokenPercentBps = config_.bondingTokenPercentBps;

        bondingTokenSupply =
            (TOTAL_SUPPLY * config_.bondingTokenPercentBps) /
            BPS_DENOMINATOR;

        require(
            bondingTokenSupply + config_.reservedTokenSupply <= TOTAL_SUPPLY,
            "BAD_RESERVED_SUPPLY"
        );

        reservedTokenSupply = config_.reservedTokenSupply;

        liquidityTokenSupply =
            TOTAL_SUPPLY - bondingTokenSupply - reservedTokenSupply;

        v4LpFee = config_.v4LpFee;
        tickSpacing = config_.tickSpacing;
        tickLower = config_.tickLower;
        tickUpper = config_.tickUpper;

        token = new FuzeToken(
            name_,
            symbol_,
            uri_,
            address(this),
            TOTAL_SUPPLY
        );
    }


    function claimReservedTokens(address to) external onlyFactory nonReentrant {
        require(!reservedTokensClaimed, "RESERVED_CLAIMED");
        require(to != address(0), "ZERO_TO");
        require(reservedTokenSupply > 0, "NO_RESERVED");

        reservedTokensClaimed = true;

        require(
            token.transfer(to, reservedTokenSupply),
            "RESERVED_TRANSFER_FAIL"
        );
    }

    function buy() external payable nonReentrant {
        _buy(msg.sender, msg.value, true);
    }

    function buyForInitialCreator(
        address to
    ) external payable onlyFactory nonReentrant {
        require(to == creator, "ONLY_CREATOR_INITIAL");
        _buy(to, msg.value, false);
    }

    function sell(uint256 tokenAmount) external nonReentrant {
        require(!ignited, "IGNITED");
        require(tokenAmount > 0, "ZERO");
        require(tokenAmount <= soldBondingTokens, "TOO_MUCH");

        require(
            token.transferFrom(msg.sender, address(this), tokenAmount),
            "TOKEN_TRANSFER_FROM_FAIL"
        );

        uint256 grossMonOut = _monForTokens(tokenAmount);

        require(grossMonOut > 0, "ZERO_OUT");
        require(grossMonOut <= reserveMon, "INSUFFICIENT_RESERVE");

        uint256 fuzeFee =
            (grossMonOut * fuzeTradeFeeBps) /
            BPS_DENOMINATOR;

        uint256 creatorFee =
            (grossMonOut * creatorTradeFeeBps) /
            BPS_DENOMINATOR;

        uint256 monOut = grossMonOut - fuzeFee - creatorFee;

        reserveMon -= grossMonOut;
        soldBondingTokens -= tokenAmount;
        pendingCreatorFees += creatorFee;

        _sendMon(vault, fuzeFee);
        _sendMon(msg.sender, monOut);

        emit Sell(
            msg.sender,
            tokenAmount,
            grossMonOut,
            monOut,
            fuzeFee,
            creatorFee
        );
    }

    function ignite() external nonReentrant {
        emit IgniteStep("START");

        require(!ignited, "ALREADY");
        require(soldBondingTokens >= bondingTokenSupply, "NOT_SOLD_OUT");
        require(reserveMon >= ignitionTargetMon, "TARGET_NOT_REACHED");

        emit IgniteStep("CHECKS_OK");

        uint256 ignitionFee =
            (reserveMon * ignitionFeeBps) /
            BPS_DENOMINATOR;

        uint256 liquidityMon = reserveMon - ignitionFee;
        uint256 liquidityToken = liquidityTokenSupply;

        reserveMon = 0;
        ignited = true;

        _sendMon(vault, ignitionFee);

        emit IgniteStep("FEE_SENT");

        PoolKey memory key = _poolKey();
        bool tokenIsCurrency0 = Currency.unwrap(key.currency0) == address(token);
        uint256 amount0 = tokenIsCurrency0 ? liquidityToken : liquidityMon;
        uint256 amount1 = tokenIsCurrency0 ? liquidityMon : liquidityToken;
        address sweepRecipient0 = tokenIsCurrency0 ? DEAD : v4FeeLocker;
        address sweepRecipient1 = tokenIsCurrency0 ? v4FeeLocker : DEAD;
        PoolId poolId = key.toId();

        emit IgniteStep("POOLKEY_OK");

        v4PoolId = PoolId.unwrap(poolId);

        IFuzeV4Hook(v4Hook).setPoolConfig(
            v4PoolId,
            creator,
            vault,
            fuzeTradeFeeBps,
            creatorTradeFeeBps
        );

        emit IgniteStep("HOOK_CONFIG_OK");

        uint160 sqrtPriceX96 =
            _encodeSqrtRatioX96(amount1, amount0);

        emit IgniteStep("PRICE_OK");

        IPoolManager(v4PoolManager).initialize(key, sqrtPriceX96);

        emit IgniteStep("INITIALIZE_OK");

        uint128 liquidity =
            _getLiquidityForAmounts(
                sqrtPriceX96,
                TickMath.getSqrtPriceAtTick(tickLower),
                TickMath.getSqrtPriceAtTick(tickUpper),
                amount0,
                amount1
            );

        require(liquidity > 0, "ZERO_LIQUIDITY");

        emit IgniteStep("LIQUIDITY_CALC_OK");

        uint256 expectedTokenId =
            IFuzeV4PositionManager(v4PositionManager).nextTokenId();

        require(
            token.transfer(v4PositionManager, liquidityToken),
            "TOKEN_TRANSFER_POSITION_MANAGER_FAIL"
        );

        emit IgniteStep("TOKEN_TRANSFER_PM_OK");

        bytes memory actions =
            abi.encodePacked(
                uint8(Actions.MINT_POSITION),
                uint8(Actions.SETTLE),
                uint8(Actions.SETTLE),
                uint8(Actions.SWEEP),
                uint8(Actions.SWEEP)
            );

        bytes[] memory params = new bytes[](5);

        params[0] = abi.encode(
            key,
            tickLower,
            tickUpper,
            liquidity,
            uint128(amount0),
            uint128(amount1),
            v4FeeLocker,
            bytes("")
        );

        params[1] = abi.encode(
    key.currency0,
    ActionConstants.OPEN_DELTA,
    false
);

        params[2] = abi.encode(
            key.currency1,
            ActionConstants.OPEN_DELTA,
            false
        );

        params[3] = abi.encode(
            key.currency0,
            sweepRecipient0
        );

        params[4] = abi.encode(
            key.currency1,
            sweepRecipient1
        );

        emit IgniteStep("BEFORE_MODIFY_LIQUIDITIES");

        IPositionManager(v4PositionManager).modifyLiquidities{value: liquidityMon}(
            abi.encode(actions, params),
            block.timestamp
        );

        emit IgniteStep("MODIFY_LIQUIDITIES_OK");

        v4LpTokenId = expectedTokenId;

        uint256 totalFeeSplitBps =
    creatorTradeFeeBps + fuzeTradeFeeBps;

uint256 creatorSplitBps =
    totalFeeSplitBps == 0
        ? 0
        : (creatorTradeFeeBps * BPS_DENOMINATOR) / totalFeeSplitBps;

uint256 fuzeSplitBps =
    BPS_DENOMINATOR - creatorSplitBps;

IFuzeV4FeeLocker(v4FeeLocker).registerPosition(
    expectedTokenId,
    creator,
    vault,
    creatorSplitBps,
    fuzeSplitBps
);

        emit IgniteStep("REGISTER_POSITION_OK");

        uint256 dustToken = token.balanceOf(address(this));

        if (dustToken > 0) {
            require(token.transfer(DEAD, dustToken), "DUST_TOKEN_FAIL");
        }

        emit Ignited(
            address(token),
            v4PoolId,
            expectedTokenId,
            liquidityMon,
            liquidityToken,
            ignitionFee
        );
    }

    function claimCreatorFees() external nonReentrant {
        require(msg.sender == creator, "NOT_CREATOR");

        uint256 amount = pendingCreatorFees;

        require(amount > 0, "NO_FEES");

        pendingCreatorFees = 0;

        _sendMon(creator, amount);

        emit CreatorFeesClaimed(creator, amount);
    }

    function progressBps() external view returns (uint256) {
        uint256 bps =
            (soldBondingTokens * BPS_DENOMINATOR) /
            bondingTokenSupply;

        return bps > BPS_DENOMINATOR ? BPS_DENOMINATOR : bps;
    }

    function currentPriceMonPerToken() external view returns (uint256) {
        if (soldBondingTokens == 0) return 0;

        return
            (2 * ignitionTargetMon * soldBondingTokens) /
            (bondingTokenSupply * bondingTokenSupply);
    }

    function quoteBuy(
        uint256 grossMonIn
    )
        external
        view
        returns (
            uint256 grossUsed,
            uint256 netMonIn,
            uint256 fuzeFee,
            uint256 creatorFee,
            uint256 refund,
            uint256 tokenOut
        )
    {
        if (grossMonIn == 0 || ignited) {
            return (0, 0, 0, 0, 0, 0);
        }

        if (
            reserveMon >= ignitionTargetMon ||
            soldBondingTokens >= bondingTokenSupply
        ) {
            return (0, 0, 0, 0, grossMonIn, 0);
        }

        uint256 remainingNetMon = ignitionTargetMon - reserveMon;
        uint256 remainingTokens = bondingTokenSupply - soldBondingTokens;

        uint256 maxNetFromInput =
            (grossMonIn * (BPS_DENOMINATOR - totalTradeFeeBps)) /
            BPS_DENOMINATOR;

        grossUsed = grossMonIn;
        netMonIn = maxNetFromInput;

        if (maxNetFromInput >= remainingNetMon) {
            netMonIn = remainingNetMon;

            grossUsed = _ceilDiv(
                netMonIn * BPS_DENOMINATOR,
                BPS_DENOMINATOR - totalTradeFeeBps
            );

            refund = grossMonIn - grossUsed;
            tokenOut = remainingTokens;
        } else {
            tokenOut = _tokensForNetMon(netMonIn);
        }

        fuzeFee =
            (grossUsed * fuzeTradeFeeBps) /
            BPS_DENOMINATOR;

        creatorFee =
            (grossUsed * creatorTradeFeeBps) /
            BPS_DENOMINATOR;
    }

    function quoteSell(
        uint256 tokenAmount
    )
        external
        view
        returns (
            uint256 grossMonOut,
            uint256 monOut,
            uint256 fuzeFee,
            uint256 creatorFee
        )
    {
        if (
            tokenAmount == 0 ||
            ignited ||
            tokenAmount > soldBondingTokens
        ) {
            return (0, 0, 0, 0);
        }

        grossMonOut = _monForTokens(tokenAmount);

        fuzeFee =
            (grossMonOut * fuzeTradeFeeBps) /
            BPS_DENOMINATOR;

        creatorFee =
            (grossMonOut * creatorTradeFeeBps) /
            BPS_DENOMINATOR;

        monOut = grossMonOut - fuzeFee - creatorFee;
    }

    function _buy(
        address to,
        uint256 monIn,
        bool applyAntiSnipe
    ) internal {
        require(!ignited, "IGNITED");
        require(to != address(0), "ZERO_TO");
        require(monIn > 0, "ZERO");

        require(reserveMon < ignitionTargetMon, "TARGET_REACHED");
        require(soldBondingTokens < bondingTokenSupply, "BONDING_SOLD_OUT");

        uint256 remainingNetMon = ignitionTargetMon - reserveMon;
        uint256 remainingTokens = bondingTokenSupply - soldBondingTokens;

        uint256 maxNetFromInput =
            (monIn * (BPS_DENOMINATOR - totalTradeFeeBps)) /
            BPS_DENOMINATOR;

        uint256 grossUsed = monIn;
        uint256 netMonIn = maxNetFromInput;
        uint256 refund = 0;
        uint256 tokenOut;

        if (maxNetFromInput >= remainingNetMon) {
            netMonIn = remainingNetMon;

            grossUsed = _ceilDiv(
                netMonIn * BPS_DENOMINATOR,
                BPS_DENOMINATOR - totalTradeFeeBps
            );

            refund = monIn - grossUsed;
            tokenOut = remainingTokens;
        } else {
            tokenOut = _tokensForNetMon(netMonIn);
        }

        uint256 fuzeFee =
            (grossUsed * fuzeTradeFeeBps) /
            BPS_DENOMINATOR;

        uint256 creatorFee =
            (grossUsed * creatorTradeFeeBps) /
            BPS_DENOMINATOR;

        require(tokenOut > 0, "ZERO_OUT");
        require(
            soldBondingTokens + tokenOut <= bondingTokenSupply,
            "BONDING_SOLD_OUT"
        );

        if (applyAntiSnipe) {
            _checkAntiSnipe(to, tokenOut);
        }

        reserveMon += netMonIn;
        soldBondingTokens += tokenOut;
        pendingCreatorFees += creatorFee;

        _sendMon(vault, fuzeFee);

        require(token.transfer(to, tokenOut), "TOKEN_TRANSFER_FAIL");

        if (refund > 0) {
            _sendMon(to, refund);
        }

        emit Buy(
            to,
            grossUsed,
            netMonIn,
            fuzeFee,
            creatorFee,
            refund,
            tokenOut
        );
    }

    function _poolKey() internal view returns (PoolKey memory) {
        return
            PoolKey({
                currency0: Currency.wrap(address(0)),
                currency1: Currency.wrap(address(token)),
                fee: v4LpFee,
                tickSpacing: tickSpacing,
                hooks: IHooks(v4Hook)
            });
    }

    function _tokensForNetMon(
        uint256 netMonIn
    ) internal view returns (uint256) {
        if (netMonIn == 0) return 0;

        uint256 oldSold = soldBondingTokens;

        uint256 newSold =
            _sqrt(
                oldSold *
                    oldSold +
                    (
                        (netMonIn *
                            bondingTokenSupply *
                            bondingTokenSupply) / ignitionTargetMon
                    )
            );

        if (newSold > bondingTokenSupply) {
            newSold = bondingTokenSupply;
        }

        return newSold - oldSold;
    }

    function _monForTokens(
        uint256 tokenAmount
    ) internal view returns (uint256) {
        uint256 oldSold = soldBondingTokens;
        uint256 newSold = oldSold - tokenAmount;

        return
            (ignitionTargetMon *
                ((oldSold * oldSold) - (newSold * newSold))) /
            (bondingTokenSupply * bondingTokenSupply);
    }

    function _checkAntiSnipe(
        address to,
        uint256 tokenOut
    ) internal view {
        if (antiSnipeSeconds == 0 || antiSnipeMaxSupplyBps == 0) {
            return;
        }

        if (block.timestamp > createdAt + antiSnipeSeconds) {
            return;
        }

        uint256 maxBalance =
            (TOTAL_SUPPLY * antiSnipeMaxSupplyBps) /
            BPS_DENOMINATOR;

        require(
            token.balanceOf(to) + tokenOut <= maxBalance,
            "ANTI_SNIPE_LIMIT"
        );
    }

    function _encodeSqrtRatioX96(
        uint256 amount1,
        uint256 amount0
    ) internal pure returns (uint160) {
        require(amount0 > 0 && amount1 > 0, "BAD_PRICE");

        uint256 ratioX192 =
            FullMath.mulDiv(amount1, Q96, amount0) * Q96;

        return uint160(_sqrt(ratioX192));
    }

    function _getLiquidityForAmounts(
        uint160 sqrtPriceX96,
        uint160 sqrtRatioAX96,
        uint160 sqrtRatioBX96,
        uint256 amount0,
        uint256 amount1
    ) internal pure returns (uint128 liquidity) {
        if (sqrtRatioAX96 > sqrtRatioBX96) {
            (sqrtRatioAX96, sqrtRatioBX96) = (
                sqrtRatioBX96,
                sqrtRatioAX96
            );
        }

        if (sqrtPriceX96 <= sqrtRatioAX96) {
            liquidity = _getLiquidityForAmount0(
                sqrtRatioAX96,
                sqrtRatioBX96,
                amount0
            );
        } else if (sqrtPriceX96 < sqrtRatioBX96) {
            uint128 liquidity0 =
                _getLiquidityForAmount0(
                    sqrtPriceX96,
                    sqrtRatioBX96,
                    amount0
                );

            uint128 liquidity1 =
                _getLiquidityForAmount1(
                    sqrtRatioAX96,
                    sqrtPriceX96,
                    amount1
                );

            liquidity = liquidity0 < liquidity1 ? liquidity0 : liquidity1;
        } else {
            liquidity = _getLiquidityForAmount1(
                sqrtRatioAX96,
                sqrtRatioBX96,
                amount1
            );
        }
    }

    function _getLiquidityForAmount0(
        uint160 sqrtRatioAX96,
        uint160 sqrtRatioBX96,
        uint256 amount0
    ) internal pure returns (uint128) {
        if (sqrtRatioAX96 > sqrtRatioBX96) {
            (sqrtRatioAX96, sqrtRatioBX96) = (
                sqrtRatioBX96,
                sqrtRatioAX96
            );
        }

        uint256 intermediate =
            FullMath.mulDiv(sqrtRatioAX96, sqrtRatioBX96, Q96);

        return
            _toUint128(
                FullMath.mulDiv(
                    amount0,
                    intermediate,
                    sqrtRatioBX96 - sqrtRatioAX96
                )
            );
    }

    function _getLiquidityForAmount1(
        uint160 sqrtRatioAX96,
        uint160 sqrtRatioBX96,
        uint256 amount1
    ) internal pure returns (uint128) {
        if (sqrtRatioAX96 > sqrtRatioBX96) {
            (sqrtRatioAX96, sqrtRatioBX96) = (
                sqrtRatioBX96,
                sqrtRatioAX96
            );
        }

        return
            _toUint128(
                FullMath.mulDiv(
                    amount1,
                    Q96,
                    sqrtRatioBX96 - sqrtRatioAX96
                )
            );
    }

    function _toUint128(uint256 x) internal pure returns (uint128 y) {
        require((y = uint128(x)) == x, "UINT128_OVERFLOW");
    }

    function _sqrt(uint256 x) internal pure returns (uint256 y) {
        if (x == 0) return 0;

        uint256 z = (x + 1) / 2;
        y = x;

        while (z < y) {
            y = z;
            z = (x / z + z) / 2;
        }
    }

    function _ceilDiv(uint256 a, uint256 b) internal pure returns (uint256) {
        return a == 0 ? 0 : ((a - 1) / b) + 1;
    }

    function _sendMon(address to, uint256 amount) internal {
        if (amount == 0) return;

        (bool ok, ) = payable(to).call{value: amount}("");

        require(ok, "MON_TRANSFER_FAIL");
    }

    receive() external payable {}
}
