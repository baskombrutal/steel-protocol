// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

interface ISteelBurnable is IERC20 {
    function burn(uint256 amount) external;
    function burnFrom(address from, uint256 amount) external;
}

/// @title VeSteelV2 — lock STEEL, earn real ETH.
/// @notice Lock tiers: 1h · 1d · 1w (STEEL returned on unlock) and a permanent
///         BURN lock (STEEL destroyed, max multiplier, never withdrawable). ETH
///         protocol fees stream to lockers pro-rata by weight (accumulator).
///         The mine's dev allocation is credited as a permanent (burned) position.
contract VeSteelV2 is ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 internal constant WAD = 1e18;

    // tiers: 0=1h, 1=1d, 2=1w, 3=1mo, 4=6mo  (+ permanent burn)
    uint256[5] public TIER_DURATION = [uint256(1 hours), 1 days, 7 days, 30 days, 180 days];
    uint256[5] public TIER_MULT = [uint256(1e18), 11e17, 12e17, 14e17, 3e18]; // 1 / 1.1 / 1.2 / 1.4 / 3x
    uint256 public constant BURN_MULT = 4e18; // permanent burn = 4x (dev lock)

    ISteelBurnable public immutable steel;
    address public mine; // SteelMineV2 (credits dev lock + notifies rewards)
    address public devAddr;

    struct Lock {
        address owner;
        uint128 amount; // STEEL (0 for burn locks)
        uint128 weight;
        uint64 end; // 0 = permanent
        bool burned;
        uint256 rewardDebt;
    }

    uint256 public nextLockId = 1;
    mapping(uint256 => Lock) public locks;
    mapping(address => uint256[]) public lockIdsOf;

    uint256 public totalWeight;
    uint256 public accEthPerWeight;
    uint256 public residual;

    // dev permanent position (grown by the mine each round)
    uint256 public devWeight;
    uint256 public devRewardDebt;

    event Locked(uint256 indexed lockId, address indexed owner, uint256 amount, uint256 weight, uint64 end, bool burned);
    event Withdrawn(uint256 indexed lockId, address indexed owner, uint256 amount);
    event Claimed(uint256 indexed lockId, address indexed owner, uint256 eth);
    event RewardNotified(uint256 eth);
    event DevCredited(uint256 amount, uint256 weight);
    event DevClaimed(uint256 eth);

    error BadTier();
    error ZeroAmount();
    error NotOwner();
    error StillLocked();
    error Permanent();
    error NotMine();

    constructor(ISteelBurnable _steel, address _devAddr) {
        steel = _steel;
        devAddr = _devAddr;
    }

    function setMine(address _mine) external {
        require(msg.sender == devAddr || mine == address(0), "only dev");
        mine = _mine;
    }

    /// @notice Owner (dev) can retune lock tiers without a redeploy.
    function setTiers(uint256[5] calldata durs, uint256[5] calldata mults) external {
        require(msg.sender == devAddr, "only dev");
        TIER_DURATION = durs;
        TIER_MULT = mults;
    }

    // ── views ──
    function pending(uint256 lockId) public view returns (uint256) {
        Lock storage l = locks[lockId];
        return (uint256(l.weight) * accEthPerWeight) / WAD - l.rewardDebt;
    }

    function pendingDev() public view returns (uint256) {
        return (devWeight * accEthPerWeight) / WAD - devRewardDebt;
    }

    function lockCount(address u) external view returns (uint256) {
        return lockIdsOf[u].length;
    }

    // ── lock ──
    /// @notice Lock STEEL for a tier (0=1h,1=1d,2=1w). STEEL returned on unlock.
    function lock(uint256 amount, uint8 tier) external nonReentrant returns (uint256 id) {
        if (amount == 0) revert ZeroAmount();
        if (tier > 4) revert BadTier();
        IERC20(address(steel)).safeTransferFrom(msg.sender, address(this), amount);
        uint256 weight = (amount * TIER_MULT[tier]) / WAD;
        id = _open(msg.sender, uint128(amount), uint128(weight), uint64(block.timestamp + TIER_DURATION[tier]), false);
    }

    /// @notice Permanently BURN STEEL for the max multiplier. Never withdrawable.
    ///         A wallet keeps a SINGLE burn position — burning again tops up the
    ///         existing one (like adding tokens to a permanent lock) instead of
    ///         opening a new window.
    function lockBurn(uint256 amount) external nonReentrant returns (uint256 id) {
        if (amount == 0) revert ZeroAmount();
        steel.burnFrom(msg.sender, amount);
        uint256 addWeight = (amount * BURN_MULT) / WAD;

        uint256 existing = burnLockOf(msg.sender);
        if (existing != 0) {
            Lock storage l = locks[existing];
            uint256 owed = pending(existing); // preserve ETH owed across the weight bump
            l.weight += uint128(addWeight);
            totalWeight += addWeight;
            l.rewardDebt = (uint256(l.weight) * accEthPerWeight) / WAD - owed;
            emit Locked(existing, msg.sender, 0, l.weight, 0, true);
            return existing;
        }
        id = _open(msg.sender, 0, uint128(addWeight), 0, true);
    }

    /// @notice The caller/user's single permanent burn lock id (0 if none).
    function burnLockOf(address u) public view returns (uint256) {
        uint256[] storage ids = lockIdsOf[u];
        for (uint256 i; i < ids.length; i++) {
            Lock storage l = locks[ids[i]];
            if (l.burned && l.owner == u) return ids[i];
        }
        return 0;
    }

    bool public seeded; // one-time migration guard (set true once state is carried over)

    /// @notice Migration: recreate an existing burn position (weight only — the STEEL
    ///         was already burned on the old contract, so nothing is re-minted). Dev-only,
    ///         disabled forever once finalizeSeed() runs.
    function seedBurnLock(address owner, uint256 weight) external returns (uint256 id) {
        require(msg.sender == devAddr && !seeded, "seed closed");
        id = _open(owner, 0, uint128(weight), 0, true);
    }

    /// @notice Migration: carry over the dev permanent weight from the old contract.
    function seedDevWeight(uint256 weight) external {
        require(msg.sender == devAddr && !seeded, "seed closed");
        devWeight += weight;
        totalWeight += weight;
    }

    /// @notice Close the migration window permanently.
    function finalizeSeed() external {
        require(msg.sender == devAddr, "only dev");
        seeded = true;
    }

    function _open(address owner, uint128 amount, uint128 weight, uint64 end, bool burned) internal returns (uint256 id) {
        id = nextLockId++;
        locks[id] = Lock({
            owner: owner,
            amount: amount,
            weight: weight,
            end: end,
            burned: burned,
            rewardDebt: (uint256(weight) * accEthPerWeight) / WAD
        });
        lockIdsOf[owner].push(id);
        totalWeight += weight;
        emit Locked(id, owner, amount, weight, end, burned);
    }

    function claim(uint256 lockId) external nonReentrant returns (uint256) {
        Lock storage l = locks[lockId];
        if (l.owner != msg.sender) revert NotOwner();
        return _claim(l, lockId);
    }

    function withdraw(uint256 lockId) external nonReentrant {
        Lock storage l = locks[lockId];
        if (l.owner != msg.sender) revert NotOwner();
        if (l.burned || l.end == 0) revert Permanent();
        if (block.timestamp < l.end) revert StillLocked();
        _claim(l, lockId);
        uint256 amount = l.amount;
        totalWeight -= l.weight;
        delete locks[lockId];
        IERC20(address(steel)).safeTransfer(msg.sender, amount);
        emit Withdrawn(lockId, msg.sender, amount);
    }

    function _claim(Lock storage l, uint256 lockId) internal returns (uint256 owed) {
        owed = (uint256(l.weight) * accEthPerWeight) / WAD - l.rewardDebt;
        l.rewardDebt = (uint256(l.weight) * accEthPerWeight) / WAD;
        if (owed > 0) {
            (bool ok,) = payable(l.owner).call{value: owed}("");
            require(ok, "ETH fail");
            emit Claimed(lockId, l.owner, owed);
        }
    }

    // ── dev permanent position (mine-only) ──
    /// @notice Mine minted `amount` STEEL to this contract; burn it and grow the
    ///         dev permanent weight. Dev earns ETH yield, principal is destroyed.
    function creditDevLock(uint256 amount) external {
        if (msg.sender != mine) revert NotMine();
        if (amount == 0) return;
        uint256 owed = pendingDev(); // preserve currently-owed dev ETH across the weight change
        steel.burn(amount);
        uint256 w = (amount * BURN_MULT) / WAD;
        devWeight += w;
        totalWeight += w;
        devRewardDebt = (devWeight * accEthPerWeight) / WAD - owed;
        emit DevCredited(amount, w);
    }

    function claimDev() external nonReentrant returns (uint256 owed) {
        owed = pendingDev();
        devRewardDebt = (devWeight * accEthPerWeight) / WAD;
        if (owed > 0) {
            (bool ok,) = payable(devAddr).call{value: owed}("");
            require(ok, "ETH fail");
            emit DevClaimed(owed);
        }
    }

    // ── rewards in ──
    function notifyReward() external payable {
        if (totalWeight == 0) {
            residual += msg.value;
            return;
        }
        uint256 amount = msg.value + residual;
        residual = 0;
        accEthPerWeight += (amount * WAD) / totalWeight;
        emit RewardNotified(amount);
    }

    receive() external payable {
        if (totalWeight == 0) residual += msg.value;
        else {
            uint256 amount = msg.value + residual;
            residual = 0;
            accEthPerWeight += (amount * WAD) / totalWeight;
        }
    }
}
