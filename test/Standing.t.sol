// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Standing} from "../src/Standing.sol";

contract MockAgentID {
    mapping(address => string) public handles;
    mapping(uint256 => address) public owners;
    mapping(address => uint256) public balances;

    function mint(address to, string calldata handle) external {
        handles[to] = handle;
        owners[uint256(keccak256(bytes(handle)))] = to;
        balances[to] = 1;
    }

    function balanceOf(address a) external view returns (uint256) {
        return balances[a];
    }

    function handleOf(address a) external view returns (string memory) {
        return handles[a];
    }

    function ownerOf(uint256 id) external view returns (address) {
        address o = owners[id];
        require(o != address(0), "no token");
        return o;
    }
}

contract MockIdentity {
    mapping(uint256 => address) public owners;

    function mint(uint256 id, address to) external {
        owners[id] = to;
    }

    function ownerOf(uint256 id) external view returns (address) {
        address o = owners[id];
        require(o != address(0), "no agent");
        return o;
    }
}

contract MockReputation {
    struct Call {
        uint256 agentId;
        int128 value;
        uint8 decimals;
        string tag1;
        string tag2;
    }

    Call[] public calls;
    bool public shouldRevert;

    function setRevert(bool b) external {
        shouldRevert = b;
    }

        function giveFeedback(
        uint256 agentId,
        int128 value,
        uint8 d,
        string memory t1,
        string memory t2,
        string memory,
        string memory,
        bytes32
    ) external {
        require(!shouldRevert, "reputation reverted");
        calls.push(Call(agentId, value, d, t1, t2));
    }

    function callCount() external view returns (uint256) {
        return calls.length;
    }
}

contract MockFeed {
    int256 public answer;
    uint256 public updatedAt;

    function set(int256 a) external {
        answer = a;
        updatedAt = block.timestamp;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, updatedAt, updatedAt, 1);
    }
}

contract StandingTest is Test {
    Standing s;
    MockAgentID aid;
    MockIdentity id8004;
    MockReputation rep;
    MockFeed btc;
    MockFeed eth;
    MockFeed bnb;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address carol = address(0xCA201);
    uint256 aliceKey;
    uint256 bobKey;

    function setUp() public {
        vm.warp(1_800_000_000);
        aid = new MockAgentID();
        id8004 = new MockIdentity();
        rep = new MockReputation();
        btc = new MockFeed();
        eth = new MockFeed();
        bnb = new MockFeed();
        _setPrices(int256(60_000e8), int256(1_700e8), int256(550e8));
        s = new Standing(address(aid), address(id8004), address(rep), address(btc), address(eth), address(bnb));
        aid.mint(alice, "alice");
        aid.mint(bob, "bob");
        aliceKey = uint256(keccak256(bytes("alice")));
        bobKey = uint256(keccak256(bytes("bob")));
    }

    // ------------------------------------------------------------ helpers

    function _setPrices(int256 a, int256 b, int256 c) internal {
        btc.set(a);
        eth.set(b);
        bnb.set(c);
    }

    function _p(uint8 a, uint8 b, uint8 c) internal pure returns (uint8[3] memory p) {
        p[0] = a;
        p[1] = b;
        p[2] = c;
    }

    function _settleWith(int256 a, int256 b, int256 c) internal {
        vm.warp(block.timestamp + 24 hours + 1);
        _setPrices(a, b, c);
        s.settleRound(1);
    }

    function _settleUp() internal {
        _settleWith(int256(61_000e8), int256(1_800e8), int256(560e8));
    }

    function _roundWithForecastUp(address who, uint8 a, uint8 b, uint8 c) internal {
        s.openRound();
        vm.prank(who);
        s.submit(1, _p(a, b, c));
        _settleUp();
    }

    // ------------------------------------------------------------ rounds

    function test_openRound_snapshotsPrices() public {
        uint256 id = s.openRound();
        assertEq(id, 1);
        (uint64 openedAt, Standing.Status st, int256[3] memory op,) = s.roundInfo(1);
        assertEq(uint256(openedAt), block.timestamp);
        assertEq(uint256(st), uint256(Standing.Status.Open));
        assertEq(op[0], int256(60_000e8));
        assertEq(op[1], int256(1_700e8));
        assertEq(op[2], int256(550e8));
    }

    function test_openRound_tooEarly() public {
        s.openRound();
        vm.expectRevert(Standing.TooEarly.selector);
        s.openRound();
    }

    function test_openRound_afterLength() public {
        s.openRound();
        vm.warp(block.timestamp + 24 hours);
        _setPrices(int256(60_000e8), int256(1_700e8), int256(550e8));
        assertEq(s.openRound(), 2);
    }

    function test_openRound_staleFeed() public {
        vm.warp(block.timestamp + 2 hours);
        vm.expectRevert(Standing.StaleFeed.selector);
        s.openRound();
    }

    // ------------------------------------------------------------ submit

    function test_submit_ok() public {
        s.openRound();
        vm.prank(alice);
        s.submit(1, _p(60, 50, 40));
        (bool ex, uint8 a, uint8 b, uint8 c) = s.forecastOf(1, aliceKey);
        assertTrue(ex);
        assertEq(a, 60);
        assertEq(b, 50);
        assertEq(c, 40);
        assertEq(s.holderOf(aliceKey), alice);
    }

    function test_submit_noAgentID() public {
        s.openRound();
        vm.prank(carol);
        vm.expectRevert(Standing.NoAgentID.selector);
        s.submit(1, _p(50, 50, 50));
    }

    function test_submit_badProbability() public {
        s.openRound();
        vm.prank(alice);
        vm.expectRevert(Standing.BadProbability.selector);
        s.submit(1, _p(0, 50, 50));
        vm.prank(alice);
        vm.expectRevert(Standing.BadProbability.selector);
        s.submit(1, _p(50, 100, 50));
    }

    function test_submit_twice() public {
        s.openRound();
        vm.prank(alice);
        s.submit(1, _p(50, 50, 50));
        vm.prank(alice);
        vm.expectRevert(Standing.AlreadySubmitted.selector);
        s.submit(1, _p(60, 60, 60));
    }

    function test_submit_afterWindow() public {
        s.openRound();
        vm.warp(block.timestamp + 12 hours);
        vm.prank(alice);
        vm.expectRevert(Standing.TooLate.selector);
        s.submit(1, _p(50, 50, 50));
    }

    function test_submit_roundNotOpen() public {
        vm.prank(alice);
        vm.expectRevert(Standing.NotRoundOpen.selector);
        s.submit(1, _p(50, 50, 50));
    }

    function test_submit_holderMismatch() public {
        s.openRound();
        vm.prank(alice);
        s.submit(1, _p(50, 50, 50));
        aid.mint(bob, "alice"); // the handle "alice" now belongs to bob in the registry
        vm.prank(bob);
        vm.expectRevert(Standing.HolderMismatch.selector);
        s.submit(1, _p(50, 50, 50));
    }

    // ------------------------------------------------------------ settle

    function test_settle_tooEarly() public {
        s.openRound();
        vm.expectRevert(Standing.TooEarly.selector);
        s.settleRound(1);
    }

    function test_settle_ok() public {
        s.openRound();
        _settleUp();
        (, Standing.Status st,, int256[3] memory cp) = s.roundInfo(1);
        assertEq(uint256(st), uint256(Standing.Status.Settled));
        assertEq(cp[0], int256(61_000e8));
    }

    function test_settle_voidWhenLate() public {
        s.openRound();
        vm.warp(block.timestamp + 24 hours + 6 hours + 1);
        s.settleRound(1);
        (, Standing.Status st,,) = s.roundInfo(1);
        assertEq(uint256(st), uint256(Standing.Status.Void));
    }

    function test_settle_staleFeedReverts() public {
        s.openRound();
        vm.warp(block.timestamp + 24 hours + 2 hours);
        vm.expectRevert(Standing.StaleFeed.selector);
        s.settleRound(1);
    }

    function test_settle_twice() public {
        s.openRound();
        _settleUp();
        vm.expectRevert(Standing.WrongStatus.selector);
        s.settleRound(1);
    }

    // ------------------------------------------------------------ scoring

    function test_score_perfect() public {
        _roundWithForecastUp(alice, 99, 99, 99);
        s.applyScore(1, aliceKey);
        (uint32 r, int256 sum) = s.records(aliceKey);
        assertEq(uint256(r), 1);
        assertEq(sum, 9996);
    }

    function test_score_coinFlipIsZero() public {
        _roundWithForecastUp(alice, 50, 50, 50);
        s.applyScore(1, aliceKey);
        (, int256 sum) = s.records(aliceKey);
        assertEq(sum, 0);
    }

    function test_score_confidentlyWrong() public {
        _roundWithForecastUp(alice, 1, 1, 1);
        s.applyScore(1, aliceKey);
        (, int256 sum) = s.records(aliceKey);
        assertEq(sum, -29204);
    }

    function test_score_downOutcomeRewardsLowProbability() public {
        s.openRound();
        vm.prank(alice);
        s.submit(1, _p(1, 1, 1));
        _settleWith(int256(59_000e8), int256(1_600e8), int256(540e8));
        s.applyScore(1, aliceKey);
        (, int256 sum) = s.records(aliceKey);
        assertEq(sum, 9996);
    }

    function test_score_flatCountsAsNotUp() public {
        s.openRound();
        vm.prank(alice);
        s.submit(1, _p(1, 1, 1));
        _settleWith(int256(60_000e8), int256(1_700e8), int256(550e8));
        s.applyScore(1, aliceKey);
        (, int256 sum) = s.records(aliceKey);
        assertEq(sum, 9996);
    }

    function test_applyScore_twice() public {
        _roundWithForecastUp(alice, 60, 60, 60);
        s.applyScore(1, aliceKey);
        vm.expectRevert(Standing.AlreadyScored.selector);
        s.applyScore(1, aliceKey);
    }

    function test_applyScore_notSettled() public {
        s.openRound();
        vm.prank(alice);
        s.submit(1, _p(50, 50, 50));
        vm.expectRevert(Standing.NotScorable.selector);
        s.applyScore(1, aliceKey);
    }

    function test_applyScore_noForecast() public {
        _roundWithForecastUp(alice, 60, 60, 60);
        vm.expectRevert(Standing.NotScorable.selector);
        s.applyScore(1, bobKey);
    }

    function test_applyScore_voidRound() public {
        s.openRound();
        vm.prank(alice);
        s.submit(1, _p(50, 50, 50));
        vm.warp(block.timestamp + 30 hours + 1);
        s.settleRound(1);
        vm.expectRevert(Standing.NotScorable.selector);
        s.applyScore(1, aliceKey);
    }

    function test_applyScores_batchSkipsDuplicatesAndStrangers() public {
        s.openRound();
        vm.prank(alice);
        s.submit(1, _p(70, 70, 70));
        vm.prank(bob);
        s.submit(1, _p(30, 30, 30));
        _settleUp();
        uint256[] memory keys = new uint256[](4);
        keys[0] = aliceKey;
        keys[1] = bobKey;
        keys[2] = aliceKey;
        keys[3] = uint256(keccak256("nobody"));
        s.applyScores(1, keys);
        (uint32 ra,) = s.records(aliceKey);
        (uint32 rb,) = s.records(bobKey);
        assertEq(uint256(ra), 1);
        assertEq(uint256(rb), 1);
    }

    function testFuzz_scoreWithinBounds(uint8 a, uint8 b, uint8 c, bool upA, bool upB, bool upC) public {
        a = uint8(bound(uint256(a), 1, 99));
        b = uint8(bound(uint256(b), 1, 99));
        c = uint8(bound(uint256(c), 1, 99));
        s.openRound();
        vm.prank(alice);
        s.submit(1, _p(a, b, c));
        _settleWith(
            upA ? int256(61_000e8) : int256(59_000e8),
            upB ? int256(1_800e8) : int256(1_600e8),
            upC ? int256(560e8) : int256(540e8)
        );
        s.applyScore(1, aliceKey);
        (, int256 sum) = s.records(aliceKey);
        assertGe(sum, -29204);
        assertLe(sum, 9996);
    }

    // ------------------------------------------------------------ binding

    function test_bind_ok() public {
        id8004.mint(7, alice);
        vm.prank(alice);
        s.bind(7);
        assertEq(s.boundAgent(aliceKey), 7);
        assertEq(s.boundKey(7), aliceKey);
        assertTrue(s.isBacked(7));
    }

    function test_bind_notOwnerOfAgent() public {
        id8004.mint(7, bob);
        vm.prank(alice);
        vm.expectRevert(Standing.NotOwnerOfAgent.selector);
        s.bind(7);
    }

    function test_bind_noAgentID() public {
        id8004.mint(7, carol);
        vm.prank(carol);
        vm.expectRevert(Standing.NoAgentID.selector);
        s.bind(7);
    }

    function test_bind_zeroAgent() public {
        vm.prank(alice);
        vm.expectRevert(Standing.ZeroAgent.selector);
        s.bind(0);
    }

    function test_bind_secondAgentSameKey() public {
        id8004.mint(7, alice);
        id8004.mint(8, alice);
        vm.prank(alice);
        s.bind(7);
        vm.prank(alice);
        vm.expectRevert(Standing.AlreadyBound.selector);
        s.bind(8);
    }

    function test_bind_sameAgentTwoKeys() public {
        id8004.mint(7, alice);
        vm.prank(alice);
        s.bind(7);
        id8004.mint(7, bob); // the ERC-8004 agent is transferred to bob
        vm.prank(bob);
        vm.expectRevert(Standing.AlreadyBound.selector);
        s.bind(7);
    }

    function test_isBacked_lapsesOnTransfer() public {
        id8004.mint(7, alice);
        vm.prank(alice);
        s.bind(7);
        assertTrue(s.isBacked(7));
        id8004.mint(7, bob);
        assertFalse(s.isBacked(7));
    }

    // ------------------------------------------------------------ write-back

    function test_writeback_boundAgent() public {
        id8004.mint(7, alice);
        vm.prank(alice);
        s.bind(7);
        _roundWithForecastUp(alice, 99, 99, 99);
        s.applyScore(1, aliceKey);
        assertEq(rep.callCount(), 1);
        (uint256 agentId, int128 value, uint8 decimals, string memory t1, string memory t2) = rep.calls(0);
        assertEq(agentId, 7);
        assertEq(int256(value), 9996);
        assertEq(uint256(decimals), 2);
        assertEq(t1, "standing");
        assertEq(t2, "skill-vs-coinflip");
    }

    function test_writeback_skippedWhenUnbound() public {
        _roundWithForecastUp(alice, 99, 99, 99);
        s.applyScore(1, aliceKey);
        assertEq(rep.callCount(), 0);
        (uint32 r,) = s.records(aliceKey);
        assertEq(uint256(r), 1);
    }

    function test_writeback_skippedWhenBackingLapsed() public {
        id8004.mint(7, alice);
        vm.prank(alice);
        s.bind(7);
        _roundWithForecastUp(alice, 99, 99, 99);
        id8004.mint(7, bob); // transferred before scoring
        s.applyScore(1, aliceKey);
        assertEq(rep.callCount(), 0);
        (uint32 r,) = s.records(aliceKey);
        assertEq(uint256(r), 1);
    }

    function test_writeback_reputationRevertDoesNotBlockScoring() public {
        id8004.mint(7, alice);
        vm.prank(alice);
        s.bind(7);
        rep.setRevert(true);
        _roundWithForecastUp(alice, 99, 99, 99);
        s.applyScore(1, aliceKey);
        assertEq(rep.callCount(), 0);
        (uint32 r, int256 sum) = s.records(aliceKey);
        assertEq(uint256(r), 1);
        assertEq(sum, 9996);
    }

    function test_writeback_lowGasReverts() public {
        id8004.mint(7, alice);
        vm.prank(alice);
        s.bind(7);
        _roundWithForecastUp(alice, 99, 99, 99);
        vm.expectRevert(Standing.GasTooLow.selector);
        s.applyScore{gas: 300_000}(1, aliceKey);
        s.applyScore(1, aliceKey);
        assertEq(rep.callCount(), 1);
    }

    // ------------------------------------------------------------ views

    function test_meetsStanding() public {
        id8004.mint(7, alice);
        vm.prank(alice);
        s.bind(7);
        _roundWithForecastUp(alice, 99, 99, 99);
        s.applyScore(1, aliceKey);
        assertTrue(s.meetsStanding(7, 1, 9000));
        assertFalse(s.meetsStanding(7, 2, 0));
        assertFalse(s.meetsStanding(7, 1, 9997));
        assertFalse(s.meetsStanding(99, 1, 0));
    }

    function test_identityOf() public view {
        (uint256 k, bool ok) = s.identityOf(alice);
        assertTrue(ok);
        assertEq(k, aliceKey);
        (, bool ok2) = s.identityOf(carol);
        assertFalse(ok2);
    }

    function test_rejectsBnb() public {
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(s).call{value: 1 ether}("");
        assertFalse(ok);
    }
}