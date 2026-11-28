// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IAgentID {
    function balanceOf(address owner) external view returns (uint256);
}

contract Ping {
    IAgentID public immutable registry;
    mapping(address => uint256) public pings;

    event Pinged(address indexed holder, uint256 count);
    error NoAgentID();

    constructor(address registry_) {
        registry = IAgentID(registry_);
    }

    function ping() external {
        if (registry.balanceOf(msg.sender) == 0) revert NoAgentID();
        uint256 c = ++pings[msg.sender];
        emit Pinged(msg.sender, c);
    }
}