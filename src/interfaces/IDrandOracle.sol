// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Minimal interface for an on-chain drand randomness oracle.
/// @dev    Robinhood Chain exposes a drand beacon oracle (the same one RBC
///         point-mining uses). The exact ABI must be confirmed before pointing
///         the mine at the live oracle; until then `MockDrand` implements this
///         interface so the full game is testable on any network.
interface IDrandOracle {
    /// @return the latest drand round number the oracle has ingested.
    function currentRound() external view returns (uint64);

    /// @return the beacon randomness for `round`, or bytes32(0) if not yet available.
    function randomness(uint64 round) external view returns (bytes32);
}
