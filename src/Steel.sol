// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Burnable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title Steel ($STEEL)
/// @notice Fixed-supply emission token for STEEL RUSH.
///         - Hard cap of 500,000 STEEL that can NEVER be exceeded.
///         - A premine (for LP + dev) is minted at deploy; the rest is minted
///           by the mine as mining rewards, up to the cap.
///         - Minting is restricted to the mine and can be permanently locked.
///         - Anyone can burn their own tokens (reinforce / insure sinks).
contract Steel is ERC20, ERC20Burnable, Ownable {
    /// @notice Absolute supply ceiling. Enforced on every mint; set once at deploy.
    uint256 public immutable MAX_SUPPLY;

    /// @notice The only address allowed to mint ongoing rewards (the SteelMineV2).
    address public minter;

    /// @notice Once locked, the minter can never be changed again.
    bool public minterLocked;

    event MinterSet(address indexed minter);
    event MinterLocked();

    error NotMinter();
    error MinterIsLocked();
    error ZeroAddress();
    error CapExceeded();

    /// @param name_      ERC20 token name (e.g. "Steel")
    /// @param symbol_    ERC20 token symbol (e.g. "STEEL")
    /// @param maxSupply_ absolute supply ceiling (e.g. 500,000e18)
    /// @param premine    amount minted at deploy (LP + dev allocation)
    /// @param premineTo  recipient of the premine (deployer / treasury)
    constructor(
        string memory name_,
        string memory symbol_,
        uint256 maxSupply_,
        uint256 premine,
        address premineTo
    )
        ERC20(name_, symbol_)
        Ownable(msg.sender)
    {
        if (premine > maxSupply_) revert CapExceeded();
        MAX_SUPPLY = maxSupply_;
        if (premine > 0) {
            if (premineTo == address(0)) revert ZeroAddress();
            _mint(premineTo, premine);
        }
    }

    /// @notice Wire up the mine as the sole minter. Call once, then `lockMinter`.
    function setMinter(address _minter) external onlyOwner {
        if (minterLocked) revert MinterIsLocked();
        if (_minter == address(0)) revert ZeroAddress();
        minter = _minter;
        emit MinterSet(_minter);
    }

    /// @notice Permanently freeze the minter so it can never be repointed.
    function lockMinter() external onlyOwner {
        minterLocked = true;
        emit MinterLocked();
    }

    /// @notice Mint mining rewards. Reverts past MAX_SUPPLY.
    function mint(address to, uint256 amount) external {
        if (msg.sender != minter) revert NotMinter();
        if (totalSupply() + amount > MAX_SUPPLY) revert CapExceeded();
        _mint(to, amount);
    }

    /// @notice STEEL still mintable as rewards (cap minus current supply).
    function mintable() external view returns (uint256) {
        return MAX_SUPPLY - totalSupply();
    }
}
