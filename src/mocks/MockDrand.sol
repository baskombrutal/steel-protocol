// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IDrandOracle} from "../interfaces/IDrandOracle.sol";

/// @notice Test/testnet stand-in for the drand oracle. An operator pushes
///         randomness per round; the game reads it exactly as it would the
///         live beacon. Swap the address for the real oracle in production.
contract MockDrand is IDrandOracle {
    address public operator;
    uint64 public currentRound;
    mapping(uint64 => bytes32) internal _rand;

    event Pushed(uint64 indexed round, bytes32 randomness);

    error NotOperator();

    constructor(address _operator) {
        operator = _operator == address(0) ? msg.sender : _operator;
    }

    function randomness(uint64 round) external view override returns (bytes32) {
        return _rand[round];
    }

    /// @notice Publish randomness for a round and advance the head if needed.
    function push(uint64 round, bytes32 r) external {
        if (msg.sender != operator) revert NotOperator();
        _rand[round] = r;
        if (round > currentRound) currentRound = round;
        emit Pushed(round, r);
    }

    /// @notice Convenience for tests: advance the head without setting randomness.
    function setCurrentRound(uint64 round) external {
        if (msg.sender != operator) revert NotOperator();
        currentRound = round;
    }
}
