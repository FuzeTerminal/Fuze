// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IFuzeV4Hook {
    function setPoolConfig(
        bytes32 poolId,
        address creator,
        address vault,
        uint256 fuzeFeeBps,
        uint256 creatorFeeBps
    ) external;
}
