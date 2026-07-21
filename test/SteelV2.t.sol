// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Steel} from "../src/Steel.sol";
import {SteelMineV2, ISteelToken, IVeSteelV2} from "../src/SteelMineV2.sol";
import {VeSteelV2, ISteelBurnable} from "../src/VeSteelV2.sol";
import {MockDrand} from "../src/mocks/MockDrand.sol";
import {IDrandOracle} from "../src/interfaces/IDrandOracle.sol";

contract SteelV2Test is Test {
    Steel steel;
    VeSteelV2 ve;
    SteelMineV2 mine;
    MockDrand drand;

    address dev = makeAddr("dev");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");

    uint256 constant CAP = 495_000e18;
    uint256 constant ROUND = 60;
    uint256 constant HIGH_ODDS = 1_000_000_000; // effectively no jackpot

    function setUp() public {
        steel = new Steel("Steel", "STEEL", 500_000e18, 20_000e18, address(this));
        drand = new MockDrand(address(this));
        ve = new VeSteelV2(ISteelBurnable(address(steel)), dev);
        mine = new SteelMineV2(
            ISteelToken(address(steel)), IDrandOracle(address(drand)), dev,
            25, CAP, ROUND, block.timestamp, 3, 2, address(this)
        );
        steel.setMinter(address(mine));
        mine.setVeSteel(IVeSteelV2(address(ve)));
        ve.setMine(address(mine));
        // default economics but jackpot effectively off
        mine.setEconomics(1000, 200, 1e18, 800, 1000, HIGH_ODDS, 1000, 200);

        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(carol, 100 ether);
    }

    function _one(uint8 s) internal pure returns (uint8[] memory a) {
        a = new uint8[](1);
        a[0] = s;
    }

    // find a rand giving winner=W and desired solo flag (jackpot off via HIGH_ODDS)
    function _resolve(uint256 rid, uint8 W, bool solo) internal {
        bytes32 rand;
        for (uint256 i = 1; i < 100000; i++) {
            rand = bytes32(i);
            if (uint256(rand) % 25 != W) continue;
            if ((uint256(keccak256(abi.encode(rand, "solo"))) % 2 == 0) != solo) continue;
            break;
        }
        vm.warp(mine.roundEndsAt(rid));
        drand.push(mine.drandRoundFor(rid), rand);
        mine.resolveRound(rid);
    }

    // ── fee split + emission ──
    function test_FeeSplitAndEmission() public {
        vm.prank(alice);
        mine.commit{value: 1 ether}(_one(5));
        _resolve(0, 5, false);

        assertEq(address(ve).balance, 0.06 ether, "6% stakers (8% - 2% keeper cut)");
        assertEq(mine.pendingEth(dev), 0.02 ether, "2% keeper self-funding cut -> devAddr");
        assertEq(mine.motherlodeEth(), 0.02 ether, "2% motherlode ETH");
        assertEq(mine.motherlodeSteel(), 0.1e18, "10% motherlode STEEL");
        assertEq(ve.devWeight(), 0.32e18, "dev 0.08 * 4x burn weight");
    }

    // ── split vs solo STEEL ──
    function test_SplitRoundSharesSteel() public {
        vm.prank(alice);
        mine.commit{value: 1 ether}(_one(5));
        vm.prank(bob);
        mine.commit{value: 1 ether}(_one(5));
        _resolve(0, 5, false); // split

        (uint256 aEth, uint256 aSteel) = mine.roundShare(0, alice);
        (, uint256 bSteel) = mine.roundShare(0, bob);
        assertEq(aSteel, 0.5e18, "alice half STEEL");
        assertEq(bSteel, 0.5e18, "bob half STEEL");
        assertEq(aEth, 0.9 ether, "alice half of 90% pool (pot 2, pool 1.8)");
    }

    function test_SoloRoundOneWinner() public {
        vm.prank(alice);
        mine.commit{value: 1 ether}(_one(5));
        vm.prank(bob);
        mine.commit{value: 1 ether}(_one(5));
        _resolve(0, 5, true); // solo

        (, uint256 aSteel) = mine.roundShare(0, alice);
        (, uint256 bSteel) = mine.roundShare(0, bob);
        // exactly one of them gets the full 1 STEEL, the other 0
        assertTrue((aSteel == 1e18 && bSteel == 0) || (aSteel == 0 && bSteel == 1e18), "solo winner takes all STEEL");
        assertEq(aSteel + bSteel, 1e18);
    }

    // ── auto-settle: winners credited at resolve, claim is one tx ──
    function test_AutoSettleCreditsWinnersAtResolve() public {
        vm.prank(alice);
        mine.commit{value: 1 ether}(_one(5));
        vm.prank(bob);
        mine.commit{value: 1 ether}(_one(5));
        _resolve(0, 5, false); // split

        // no claim(rid) call — resolve already pushed ETH into pendingEth + STEEL into unrefined
        assertEq(mine.pendingEth(alice), 0.9 ether, "alice ETH auto-settled");
        assertEq(mine.pendingEth(bob), 0.9 ether, "bob ETH auto-settled");
        (uint256 aGross,,) = mine.refinable(alice);
        (uint256 bGross,,) = mine.refinable(bob);
        assertEq(aGross, 0.5e18, "alice STEEL auto-settled unrefined");
        assertEq(bGross, 0.5e18, "bob STEEL auto-settled unrefined");

        // one tx each to withdraw — ETH out, STEEL refined
        uint256 balBefore = alice.balance;
        vm.prank(alice);
        mine.claimAll();
        assertEq(alice.balance, balBefore + 0.9 ether, "alice withdrew ETH in one tx");
        assertEq(steel.balanceOf(alice), 0.45e18, "alice refined 0.5 - 10% fee");
    }

    function test_SoloSplitsEthButConcentratesSteel() public {
        vm.prank(alice);
        mine.commit{value: 1 ether}(_one(5));
        vm.prank(bob);
        mine.commit{value: 1 ether}(_one(5));
        _resolve(0, 5, true); // solo

        // ETH ALWAYS splits pro-rata — even on a solo round. Equal bets -> 0.9 each.
        assertEq(mine.pendingEth(alice), 0.9 ether, "alice ETH pro-rata on solo");
        assertEq(mine.pendingEth(bob), 0.9 ether, "bob ETH pro-rata on solo");
        assertEq(mine.pendingEth(alice) + mine.pendingEth(bob), 1.8 ether, "no ETH stranded");

        // STEEL keeps the solo lottery: exactly one of them takes the full 1 STEEL.
        (uint256 aGross,,) = mine.refinable(alice);
        (uint256 bGross,,) = mine.refinable(bob);
        assertTrue((aGross == 1e18 && bGross == 0) || (aGross == 0 && bGross == 1e18), "solo winner takes all STEEL");
        assertEq(aGross + bGross, 1e18, "full emission to one winner");
    }

    // ── auto-deploy (keeper commits for you each round from escrow) ──
    function test_AutoDeployRunsAndAutoSettles() public {
        uint8[] memory sq = _one(5);
        vm.prank(alice);
        mine.autoSubscribe{value: 1 ether}(sq, 1 ether, 1, false); // fixed single round

        (, uint256 roundsLeft,, bool active, uint256 bal,) = mine.autoInfo(alice);
        assertEq(roundsLeft, 1);
        assertTrue(active);
        assertEq(bal, 1 ether);
        assertFalse(mine.autoReady(alice), "not ready in the subscribe round");

        // advance to round 1, keeper fires the batch
        vm.warp(mine.roundEndsAt(0) + 1);
        assertEq(mine.currentRound(), 1);
        assertTrue(mine.autoReady(alice));
        address[] memory users = new address[](1);
        users[0] = alice;
        mine.autoExecuteMany(users);

        assertEq(mine.squarePot(1, 5), 1 ether, "auto committed 1 ETH for alice");
        (, uint256 rl2,, bool active2, uint256 bal2,) = mine.autoInfo(alice);
        assertEq(rl2, 0, "the one round consumed");
        assertFalse(active2, "sub deactivated after its last round");
        assertEq(bal2, 0, "escrow fully spent");

        // sub now INACTIVE -> winnings auto-settle to pendingEth (claimable), no compound
        _resolve(1, 5, false);
        assertEq(mine.pendingEth(alice), 0.9 ether, "winnings settle to pendingEth when sub inactive");
    }

    function test_AutoReloadRunsUntilFundsGone() public {
        uint8[] memory sq = _one(9);
        vm.prank(alice);
        // reload=true, roundsCount ignored — fund 2 rounds' worth (2 ETH)
        mine.autoSubscribe{value: 2 ether}(sq, 1 ether, 0, true);
        (, uint256 rl,,, uint256 bal, bool reload) = mine.autoInfo(alice);
        assertTrue(reload, "reload mode on");
        assertEq(rl, 0, "roundsLeft unused in reload");
        assertEq(bal, 2 ether);

        address[] memory users = new address[](1);
        users[0] = alice;

        // round 1: fires (balance 2 -> 1), still active because reload
        vm.warp(mine.roundEndsAt(0) + 1);
        mine.autoExecuteMany(users);
        assertEq(mine.squarePot(1, 9), 1 ether);
        (,,, bool a1,,) = mine.autoInfo(alice);
        assertTrue(a1, "still active after round 1 (reload)");

        // round 2: fires (balance 1 -> 0), still active but now underfunded
        vm.warp(mine.roundEndsAt(1) + 1);
        mine.autoExecuteMany(users);
        assertEq(mine.squarePot(2, 9), 1 ether);

        // round 3: underfunded -> stops (active=false), no commit
        vm.warp(mine.roundEndsAt(2) + 1);
        mine.autoExecuteMany(users);
        assertEq(mine.squarePot(3, 9), 0, "stopped when escrow empty");
        (,,, bool a3,,) = mine.autoInfo(alice);
        assertFalse(a3, "auto-off when out of funds");
    }

    function test_AutoDeployCompoundsWinningsIntoEscrow() public {
        uint8[] memory sq = _one(5);
        vm.prank(alice);
        mine.autoSubscribe{value: 3 ether}(sq, 1 ether, 0, true); // reload

        address[] memory users = new address[](1);
        users[0] = alice;
        vm.warp(mine.roundEndsAt(0) + 1);
        mine.autoExecuteMany(users); // round 1: bets 1 ETH, escrow 3 -> 2
        (,,,, uint256 balAfterBet,) = mine.autoInfo(alice);
        assertEq(balAfterBet, 2 ether, "1 ETH spent from escrow");

        // alice (sole winner, active auto-sub) — winnings COMPOUND into escrow, not pendingEth
        _resolve(1, 5, false);
        assertEq(mine.pendingEth(alice), 0, "no unclaimed ETH while auto-sub active");
        (,,,, uint256 balAfterWin,) = mine.autoInfo(alice);
        assertEq(balAfterWin, 2.9 ether, "0.9 ETH winnings compounded into escrow (2 + 0.9)");
    }

    function test_AutoDeployNoReloadSettlesWinningsEachRound() public {
        uint8[] memory sq = _one(5);
        vm.prank(alice);
        mine.autoSubscribe{value: 2 ether}(sq, 1 ether, 2, false); // 2 fixed rounds, NO reload

        address[] memory users = new address[](1);
        users[0] = alice;

        // round 1: keeper bets 1 ETH (escrow 2 -> 1), roundsLeft 2 -> 1, still active
        vm.warp(mine.roundEndsAt(0) + 1);
        mine.autoExecuteMany(users);
        (, uint256 rl1,, bool act1, uint256 bal1,) = mine.autoInfo(alice);
        assertEq(rl1, 1, "one round consumed, one left");
        assertTrue(act1, "still active with a round remaining");
        assertEq(bal1, 1 ether, "1 ETH spent from escrow");

        // resolve round 1 with alice winning — reload is OFF, so winnings settle to the
        // claimable balance each round and the escrow is NOT topped up (the reported bug).
        _resolve(1, 5, false);
        assertEq(mine.pendingEth(alice), 0.9 ether, "winnings -> unclaimed each round when reload off");
        (,,,, uint256 balAfterWin,) = mine.autoInfo(alice);
        assertEq(balAfterWin, 1 ether, "escrow untouched by winnings when reload off");
    }

    function test_FundMotherlode() public {
        uint256 e0 = mine.motherlodeEth();
        uint256 s0 = mine.motherlodeSteel();
        // anyone can boost the ETH jackpot
        vm.prank(alice);
        mine.fundMotherlode{value: 0.5 ether}(0);
        assertEq(mine.motherlodeEth(), e0 + 0.5 ether, "ETH jackpot boosted by anyone");
        // owner can add STEEL (reserved vs cap)
        mine.fundMotherlode(3e18);
        assertEq(mine.motherlodeSteel(), s0 + 3e18, "STEEL jackpot boosted by owner");
        // non-owner STEEL top-up reverts
        vm.prank(bob);
        vm.expectRevert();
        mine.fundMotherlode(1e18);
    }

    function test_SeedMigration() public {
        vm.deal(address(this), 1 ether);
        address[] memory users = new address[](2);
        users[0] = alice;
        users[1] = bob;
        uint256[] memory amts = new uint256[](2);
        amts[0] = 5e18;
        amts[1] = 3e18;

        mine.seedUnrefined(users, amts);
        (uint256 aGross,,) = mine.refinable(alice);
        (uint256 bGross,,) = mine.refinable(bob);
        assertEq(aGross, 5e18, "alice seeded 5 unrefined");
        assertEq(bGross, 3e18, "bob seeded 3 unrefined");

        mine.seedMotherlode{value: 0.1 ether}(2e18);
        assertEq(mine.motherlodeEth(), 0.1 ether, "motherlode ETH carried");
        assertEq(mine.motherlodeSteel(), 2e18, "motherlode STEEL carried");

        mine.finalizeSeed();
        vm.expectRevert();
        mine.seedUnrefined(users, amts); // locked after finalize

        // seeded STEEL is real — alice refines it to her wallet on the new mine
        vm.prank(alice);
        mine.claimAll();
        assertEq(steel.balanceOf(alice), 4.5e18, "refined 5 - 10% fee");
    }

    function test_AutoCancelRefunds() public {
        uint8[] memory sq = _one(3);
        vm.prank(alice);
        mine.autoSubscribe{value: 2 ether}(sq, 1 ether, 2, false);

        uint256 before = alice.balance;
        vm.prank(alice);
        mine.autoCancel();
        assertEq(alice.balance, before + 2 ether, "full escrow refunded");
        (,,, bool active,,) = mine.autoInfo(alice);
        assertFalse(active, "subscription off");
    }

    function test_AutoStopsWhenOutOfFunds() public {
        uint8[] memory sq = _one(7);
        vm.prank(alice);
        mine.autoSubscribe{value: 1 ether}(sq, 1 ether, 1, false); // funds exactly one round
        address[] memory users = new address[](1);
        users[0] = alice;

        vm.warp(mine.roundEndsAt(0) + 1);
        mine.autoExecuteMany(users); // round 1: fires, balance -> 0, roundsLeft -> 0
        (, uint256 rl,,, uint256 bal,) = mine.autoInfo(alice);
        assertEq(rl, 0);
        assertEq(bal, 0);

        vm.warp(mine.roundEndsAt(1) + 1);
        mine.autoExecuteMany(users); // round 2: nothing left, no-op (no revert)
        assertEq(mine.squarePot(2, 7), 0, "no commit when exhausted");
    }

    // ── refining + dividends ──
    function test_RefiningFeeSharedToUnrefinedHolders() public {
        vm.prank(alice);
        mine.commit{value: 1 ether}(_one(5));
        vm.prank(bob);
        mine.commit{value: 1 ether}(_one(5));
        _resolve(0, 5, false);

        // winnings auto-settle at resolve — both already hold 0.5 unrefined, no claim() needed
        (uint256 bobGrossBefore,,) = mine.refinable(bob);
        assertEq(bobGrossBefore, 0.5e18);

        // alice refines -> 10% (0.05) fee redistributes to bob (only other holder)
        vm.prank(alice);
        mine.claimAll();
        assertEq(steel.balanceOf(alice), 0.45e18, "alice minted 0.5 - 10%");

        (uint256 bobGrossAfter,,) = mine.refinable(bob);
        assertEq(bobGrossAfter, 0.55e18, "bob gains alice's 0.05 fee as dividend");
    }

    // ── jackpot fold ──
    function test_JackpotFoldsMotherlodeToWinners() public {
        // round 0: seed the motherlode, no winner-square roll matters
        vm.prank(alice);
        mine.commit{value: 1 ether}(_one(5));
        _resolve(0, 5, false); // motherlodeEth=0.02, motherlodeSteel=0.1
        assertEq(mine.motherlodeEth(), 0.02 ether);

        // round 1: force jackpot on
        mine.setEconomics(1000, 200, 1e18, 800, 1000, 1, 1000, 200); // odds 1 => always hit
        vm.warp(mine.genesis() + ROUND + 1); // enter round 1
        vm.prank(bob);
        mine.commit{value: 1 ether}(_one(9));
        _resolve(1, 9, false);

        SteelMineV2.Round memory r = mine.getRound(1);
        assertTrue(r.winnersPool > 0.9 ether, "motherlode ETH folded in");
        assertEq(mine.motherlodeEth(), 0, "motherlode reset after hit");
        assertGt(r.steelForWinners, 1e18, "motherlode STEEL folded in");
    }

    /// @notice The round-734 fix: a MOTHERLODE hit is a shared prize — the round is
    ///         forced non-solo, so BOTH the ETH (pot + folded motherlode) AND the STEEL
    ///         (emission + folded motherlode STEEL) split pro-rata to ALL winners.
    function test_JackpotSplitsBothEthAndSteel() public {
        vm.prank(alice);
        mine.commit{value: 1 ether}(_one(5));
        _resolve(0, 5, false); // seed motherlode
        assertGt(mine.motherlodeEth(), 0, "motherlode seeded");

        mine.setEconomics(1000, 200, 1e18, 800, 1000, 1, 1000, 200); // odds 1 => jackpot always
        vm.warp(mine.genesis() + ROUND + 1);
        vm.prank(bob);
        mine.commit{value: 2 ether}(_one(9)); // two winners on the square, 2:1
        vm.prank(carol);
        mine.commit{value: 1 ether}(_one(9));
        _resolve(1, 9, false); // jackpot forces non-solo regardless

        SteelMineV2.Round memory r = mine.getRound(1);
        assertTrue(r.jackpotHit, "jackpot hit");
        assertFalse(r.solo, "a jackpot round is never solo");
        assertGt(r.winnersPool, 2.7 ether, "pot 3 - fee + motherlode ETH folded in");
        assertGt(r.steelForWinners, 1e18, "motherlode STEEL folded in");

        // ETH split pro-rata 2:1 (incl. motherlode) — nobody stranded
        uint256 bE = mine.pendingEth(bob);
        uint256 cE = mine.pendingEth(carol);
        assertApproxEqAbs(bE, cE * 2, 1e9, "ETH 2:1");
        assertApproxEqAbs(bE + cE, r.winnersPool, 2, "all ETH split");

        // STEEL ALSO split pro-rata 2:1 (incl. motherlode STEEL) — both get STEEL
        (, uint256 bS) = mine.roundShare(1, bob);
        (, uint256 cS) = mine.roundShare(1, carol);
        assertGt(bS, 0, "bob gets STEEL");
        assertGt(cS, 0, "carol gets STEEL");
        assertApproxEqAbs(bS, cS * 2, 1e9, "STEEL 2:1 pro-rata");
        assertApproxEqAbs(bS + cS, r.steelForWinners, 2, "all motherlode STEEL split, none solo");
    }

    // ── carry on no-winner ──
    function test_NoWinnerCarriesForward() public {
        vm.prank(alice);
        mine.commit{value: 1 ether}(_one(5));
        _resolve(0, 9, false); // nobody bet square 9 -> no winner
        assertGt(mine.carryEth(), 0, "eth carried");
        assertGt(mine.carrySteel(), 0, "steel carried");

        SteelMineV2.Round memory r = mine.getRound(0);
        assertTrue(r.resolved && !r.hasWinner);
    }

    // ── staking: tiers, burn, rewards, dev ──
    function test_StakingLockBurnAndRewards() public {
        steel.transfer(alice, 1000e18);
        steel.transfer(bob, 1000e18);

        vm.startPrank(alice);
        steel.approve(address(ve), type(uint256).max);
        uint256 id = ve.lock(100e18, 4); // 6 months => 3x => weight 300e18
        vm.stopPrank();
        (,, uint128 wA,,,) = ve.locks(id);
        assertEq(wA, 300e18);

        vm.startPrank(bob);
        steel.approve(address(ve), type(uint256).max);
        ve.lockBurn(100e18); // burn => 4x => weight 400e18
        vm.stopPrank();
        assertEq(steel.balanceOf(bob), 900e18, "burned 100");

        // distribute 7 ETH: alice 300/700, bob 400/700
        (bool ok,) = address(ve).call{value: 7 ether}("");
        assertTrue(ok);
        assertEq(ve.pending(id), 3 ether, "alice 3/7");
        assertEq(ve.pending(2), 4 ether, "bob 4/7");
    }

    // burning again tops up the SAME permanent lock instead of opening a new one
    function test_BurnLockConsolidates() public {
        steel.transfer(bob, 1000e18);
        vm.startPrank(bob);
        steel.approve(address(ve), type(uint256).max);
        uint256 first = ve.lockBurn(100e18); // weight 400e18
        assertEq(ve.lockCount(bob), 1, "one lock");

        // fund rewards so the top-up must preserve already-owed ETH
        vm.stopPrank();
        (bool ok,) = address(ve).call{value: 4 ether}("");
        assertTrue(ok);
        assertEq(ve.pending(first), 4 ether, "bob sole staker earns all 4 ETH");

        vm.prank(bob);
        uint256 second = ve.lockBurn(50e18); // top-up => +200e18 weight
        assertEq(second, first, "same lock id");
        assertEq(ve.lockCount(bob), 1, "still one lock");
        (,, uint128 w,,,) = ve.locks(first);
        assertEq(w, 600e18, "weight 400 + 200");
        assertEq(ve.pending(first), 4 ether, "owed ETH preserved across top-up");
    }

    function test_DevLockAndYield() public {
        // one resolved round mints 0.08 dev STEEL -> burned into dev weight 0.32
        vm.prank(alice);
        mine.commit{value: 1 ether}(_one(5));
        _resolve(0, 5, false);
        assertEq(ve.devWeight(), 0.32e18, "0.08 * 4x");

        // dev already earned the round's 0.06 staker fee (only weight; 8% - 2% keeper); fund 1 more
        (bool ok,) = address(ve).call{value: 1 ether}("");
        assertTrue(ok);
        assertApproxEqAbs(ve.pendingDev(), 1.06 ether, 1e6);
    }

    // ── ETH conservation ──
    function test_EthConserved() public {
        vm.prank(alice);
        mine.commit{value: 3 ether}(_one(5));
        vm.prank(bob);
        mine.commit{value: 2 ether}(_one(5));
        vm.prank(carol);
        mine.commit{value: 1 ether}(_one(11));
        _resolve(0, 5, false);

        uint256 winnersPool = mine.getRound(0).winnersPool;
        uint256 stakers = address(ve).balance;
        uint256 mlode = mine.motherlodeEth();
        uint256 keeper = mine.pendingEth(dev); // 2% keeper self-funding cut
        assertEq(stakers + mlode + keeper + winnersPool, 6 ether, "all ETH accounted");
    }
}
