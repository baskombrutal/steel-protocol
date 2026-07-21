// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {Steel} from "../src/Steel.sol";
import {SteelMineV2, ISteelToken, IVeSteelV2} from "../src/SteelMineV2.sol";
import {VeSteelV2, ISteelBurnable} from "../src/VeSteelV2.sol";
import {IDrandOracle} from "../src/interfaces/IDrandOracle.sol";
import {MockDrand} from "../src/mocks/MockDrand.sol";

/// @notice v2.2 fresh migration: brand-new STEEL token (1k premine) + VeSteelV2 +
///         SteelMineV2 (auto-settle + auto-deploy). Reuses the existing MockDrand relay.
///         Applies the live economics (60/20 window, motherlode 0.05).
///
/// Env:
///   PRIVATE_KEY   deployer (= token owner + dev + keeper relayer)
///   DRAND         existing MockDrand
///   PREMINE       initial STEEL minted to deployer (default 1000e18)
contract DeploySteelV2 is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(pk);
        address drand = vm.envOr("DRAND", address(0)); // if unset, deploy a fresh MockDrand below

        uint256 maxSupply = vm.envOr("MAX_SUPPLY", uint256(500_000e18));
        uint256 premine = vm.envOr("PREMINE", uint256(1_000e18)); // genesis mint
        uint256 miningCap = vm.envOr("MINING_CAP", uint256(495_000e18));
        uint256 squares = vm.envOr("SQUARES", uint256(25));
        uint256 roundDur = vm.envOr("ROUND_DURATION", uint256(80)); // 60 betting + 20 reveal
        uint256 bettingDur = vm.envOr("BETTING_DURATION", uint256(60));
        uint256 drandGenesis = vm.envOr("DRAND_GENESIS", uint256(1727521075));
        uint256 drandPeriod = vm.envOr("DRAND_PERIOD", uint256(3));
        uint64 drandSafety = uint64(vm.envOr("DRAND_SAFETY", uint256(2)));

        vm.startBroadcast(pk);

        // fresh drand relay owned by this deployer (operator) unless one was provided
        if (drand == address(0)) drand = address(new MockDrand(deployer));

        // fresh token — 1k genesis mint to deployer (for LP/liquidity), rest earned by mining
        Steel token = new Steel("Steel", "STEEL", maxSupply, premine, deployer);

        VeSteelV2 ve = new VeSteelV2(ISteelBurnable(address(token)), deployer);

        SteelMineV2 mine = new SteelMineV2(
            ISteelToken(address(token)),
            IDrandOracle(drand),
            deployer,
            squares,
            miningCap,
            roundDur,
            drandGenesis,
            drandPeriod,
            drandSafety,
            deployer
        );

        ve.setMine(address(mine));
        mine.setVeSteel(IVeSteelV2(address(ve)));
        token.setMinter(address(mine));

        // live economics: 60s betting / 20s reveal, motherlode 0.05 (500 bps)
        mine.setBettingWindow(bettingDur);
        // protocolFee, jackpotFee, steelPerRound, devBps, motherlodeBps(500=0.05), jackpotOdds, refiningFee
        mine.setEconomics(1000, 200, 1e18, 800, 500, 625, 1000, 200); // +keeperFeeBps 2% (self-funds keeper)
        // keeper-gas reimbursement, charged from each auto-deploy subscriber's escrow
        mine.setAutoFee(0.00002 ether);

        // stake tiers: 1h/1d/1w/1mo/6mo — 6-month tuned to 2.6x (default was 3x)
        uint256[5] memory durs = [uint256(1 hours), 1 days, 7 days, 30 days, 180 days];
        uint256[5] memory mults = [uint256(1e18), 11e17, 12e17, 14e17, 26e17];
        ve.setTiers(durs, mults);

        vm.stopBroadcast();

        console2.log("=========== STEEL v2.2 deployed (fresh) ===========");
        console2.log("STEEL token:", address(token));
        console2.log("VeSteelV2:  ", address(ve));
        console2.log("SteelMineV2:", address(mine));
        console2.log("drand:      ", drand);
        console2.log("owner/dev:  ", deployer);
        console2.log("premine:    ", premine);
    }
}
