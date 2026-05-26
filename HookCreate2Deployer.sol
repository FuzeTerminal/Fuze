// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract HookCreate2Deployer {
    event Deployed(address addr, bytes32 salt);

    function deploy(
        bytes32 salt,
        bytes memory bytecode
    ) external payable returns (address addr) {
        assembly {
            addr := create2(
                callvalue(),
                add(bytecode, 0x20),
                mload(bytecode),
                salt
            )

            if iszero(extcodesize(addr)) {
                revert(0, 0)
            }
        }

        emit Deployed(addr, salt);
    }
}