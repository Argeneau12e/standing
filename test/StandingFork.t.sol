// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Standing} from "../src/Standing.sol";

interface IIdentityFull {
    function register(string calldata uri) external returns (uint256);
}

interface IRepFull {
    function getSummary(uint256 agentId, address[] calldata clients, string calldata tag1, string calldata tag2)
        external
        view
        returns (uint256 count, int256 summaryValue, uint256 decimals);
}

contract StandingForkTest is Test {
    function _mockFeed(address f, int256 price) internal {
        vm.mockCall(
            f,
            abi.encodeWithSignature("latestRoundData()"),
            abi.encode(uint80(1), price, block.timestamp, block.timestamp, uint80(1))
        );
    }

    function test_fork_endToEnd() public {
        if (block.chainid != 56) {
            vm.skip(true);
            return;
        }

        address agentIdReg = vm.parseAddress("0x60b9262456de011f7d15a54cdd8c48baaa8b022f");
        address identity = vm.parseAddress("0x8004A169FB4a3325136EB29fA0ceB6D2e539a432");
        address reputation = vm.parseAddress("0x8004BAa17C55a88189AE136b182e5fdA19dE9b63");
        address btc = vm.parseAddress("0x264990fbd0A4796A3E3d8E37C4d5F87a3aCa5Ebf");
        address eth = vm.parseAddress("0x9ef1B8c0E4F7dc8bF5719Ea496883DC6401d5b2e");
        address bnb = vm.parseAddress("0x0567F2323251f0Aab15c8dFb1967E4e8A7D42aeE");
        address holder = vm.parseAddress("0xEc6c5e4066c8fe0dE522c14B757AF63467Be8c97");

        Standing s = new Standing(agentIdReg, identity, reputation, btc, eth, bnb);

        (uint256 key, bool ok) = s.identityOf(holder);
        assertTrue(ok, "holder should have a real Agent ID");

        vm.prank(holder);
        uint256 erc8004Id = IIdentityFull(identity).register("https://example.com/agent.json");
        vm.prank(holder);
        s.bind(erc8004Id);
        assertTrue(s.isBacked(erc8004Id));

        s.openRound();
        vm.prank(holder);
        s.submit(1, [uint8(80), 80, 80]);

        (,, int256[3] memory op,) = s.roundInfo(1);
        vm.warp(block.timestamp + 24 hours + 1);
        _mockFeed(btc, op[0] + 1e8);
        _mockFeed(eth, op[1] + 1e8);
        _mockFeed(bnb, op[2] + 1e8);

        s.settleRound(1);
        s.applyScore(1, key);

        (uint32 rounds, int256 sum) = s.records(key);
        assertEq(uint256(rounds), 1);
        assertEq(sum, 8400);

        address[] memory clients = new address[](1);
        clients[0] = address(s);
        (uint256 count, int256 value, uint256 decimals) =
            IRepFull(reputation).getSummary(erc8004Id, clients, "standing", "skill-vs-coinflip");
        emit log_named_uint("feedback count", count);
        emit log_named_int("summary value", value);
        emit log_named_uint("summary decimals", decimals);
        assertEq(count, 1, "feedback should be recorded by the real registry");
    }
}