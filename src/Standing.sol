// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IAgentID {
    function balanceOf(address owner) external view returns (uint256);
    function ownerOf(uint256 tokenId) external view returns (address);
    function handleOf(address owner) external view returns (string memory);
}

interface IIdentity8004 {
    function ownerOf(uint256 agentId) external view returns (address);
}

interface IReputation8004 {
    function giveFeedback(
        uint256 agentId,
        int128 value,
        uint8 valueDecimals,
        string calldata tag1,
        string calldata tag2,
        string calldata endpoint,
        string calldata feedbackURI,
        bytes32 feedbackHash
    ) external;
}

interface IFeed {
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80);
}

/// @title Standing
/// @notice Agent ID-backed, outcome-checked track records for ERC-8004 agents.
/// Owner permissions: NONE. No owner, no pause, no upgrade, holds no funds.
contract Standing {
    error NoAgentID();
    error ZeroAddress();
    error ZeroAgent();
    error NotOwnerOfAgent();
    error AlreadyBound();
    error HolderMismatch();
    error NotRoundOpen();
    error TooEarly();
    error TooLate();
    error WrongStatus();
    error BadProbability();
    error AlreadySubmitted();
    error StaleFeed();
    error NotScorable();
    error AlreadyScored();
    error GasTooLow();

    enum Status { None, Open, Settled, Void }

    struct Round {
        uint64 openedAt;
        Status status;
        int256[3] openPrice;
        int256[3] closePrice;
    }

    struct Record {
        uint32 rounds;
        int256 sumSkillBps;
    }

    uint256 public constant ROUND_LENGTH = 24 hours;
    uint256 public constant SUBMIT_WINDOW = 12 hours;
    uint256 public constant SETTLE_WINDOW = 6 hours;
    uint256 public constant MAX_FEED_AGE = 1 hours;
    uint256 public constant MIN_FEEDBACK_GAS = 500_000;

    IAgentID public immutable AGENT_ID;
    IIdentity8004 public immutable IDENTITY;
    IReputation8004 public immutable REPUTATION;
    IFeed public immutable FEED_BTC;
    IFeed public immutable FEED_ETH;
    IFeed public immutable FEED_BNB;

    uint256 public roundCount;
    mapping(uint256 => Round) private rounds;
    mapping(uint256 => mapping(uint256 => uint32)) public forecast; // roundId => key => packed
    mapping(uint256 => mapping(uint256 => bool)) public scored;     // roundId => key => scored
    mapping(uint256 => Record) public records;                      // key => record
    mapping(uint256 => address) public holderOf;                    // key => holder wallet
    mapping(uint256 => uint256) public boundAgent;                  // key => ERC-8004 agentId
    mapping(uint256 => uint256) public boundKey;                    // ERC-8004 agentId => key

    event RoundOpened(uint256 indexed roundId, uint64 openedAt);
    event ForecastSubmitted(uint256 indexed roundId, uint256 indexed key, address holder, uint8 pBtc, uint8 pEth, uint8 pBnb);
    event RoundSettled(uint256 indexed roundId);
    event RoundVoided(uint256 indexed roundId);
    event ScoreApplied(uint256 indexed roundId, uint256 indexed key, int256 skillBps);
    event Bound(uint256 indexed key, address indexed holder, uint256 indexed agentId);

    constructor(
        address agentIdRegistry,
        address identity8004,
        address reputation8004,
        address feedBtc,
        address feedEth,
        address feedBnb
    ) {
        if (
            agentIdRegistry == address(0) || identity8004 == address(0) || reputation8004 == address(0)
                || feedBtc == address(0) || feedEth == address(0) || feedBnb == address(0)
        ) revert ZeroAddress();
        AGENT_ID = IAgentID(agentIdRegistry);
        IDENTITY = IIdentity8004(identity8004);
        REPUTATION = IReputation8004(reputation8004);
        FEED_BTC = IFeed(feedBtc);
        FEED_ETH = IFeed(feedEth);
        FEED_BNB = IFeed(feedBnb);
    }

    // ---------------------------------------------------------------- identity

    function _identityOf(address holder) internal view returns (uint256 key) {
        if (AGENT_ID.balanceOf(holder) == 0) revert NoAgentID();
        string memory h = AGENT_ID.handleOf(holder);
        if (bytes(h).length == 0) revert NoAgentID();
        key = uint256(keccak256(bytes(h)));
        if (AGENT_ID.ownerOf(key) != holder) revert NoAgentID();
    }

    /// @notice Non-reverting identity lookup for sites and skills.
    function identityOf(address holder) external view returns (uint256 key, bool ok) {
        try AGENT_ID.balanceOf(holder) returns (uint256 b) {
            if (b == 0) return (0, false);
        } catch {
            return (0, false);
        }
        try AGENT_ID.handleOf(holder) returns (string memory h) {
            if (bytes(h).length == 0) return (0, false);
            key = uint256(keccak256(bytes(h)));
        } catch {
            return (0, false);
        }
        try AGENT_ID.ownerOf(key) returns (address o) {
            ok = (o == holder);
        } catch {
            ok = false;
        }
    }

    function _setHolder(uint256 key) internal {
        address h = holderOf[key];
        if (h == address(0)) {
            holderOf[key] = msg.sender;
        } else if (h != msg.sender) {
            revert HolderMismatch();
        }
    }

    // ---------------------------------------------------------------- binding

    /// @notice Bind an ERC-8004 agent you own to your Agent ID. Irreversible.
    function bind(uint256 agentId) external {
        if (agentId == 0) revert ZeroAgent();
        uint256 key = _identityOf(msg.sender);
        if (IDENTITY.ownerOf(agentId) != msg.sender) revert NotOwnerOfAgent();
        if (boundAgent[key] != 0 || boundKey[agentId] != 0) revert AlreadyBound();
        _setHolder(key);
        boundAgent[key] = agentId;
        boundKey[agentId] = key;
        emit Bound(key, msg.sender, agentId);
    }

    /// @notice True only while the bound holder still owns both the Agent ID and the ERC-8004 agent.
    function isBacked(uint256 agentId) public view returns (bool) {
        uint256 key = boundKey[agentId];
        if (key == 0) return false;
        return _backed(key, agentId);
    }

    function _backed(uint256 key, uint256 agentId) internal view returns (bool) {
        address h = holderOf[key];
        if (h == address(0)) return false;
        try IDENTITY.ownerOf(agentId) returns (address o) {
            if (o != h) return false;
        } catch {
            return false;
        }
        try AGENT_ID.ownerOf(key) returns (address o2) {
            return o2 == h;
        } catch {
            return false;
        }
    }

    // ---------------------------------------------------------------- rounds

    function _price(uint256 i) internal view returns (int256) {
        IFeed f = i == 0 ? FEED_BTC : (i == 1 ? FEED_ETH : FEED_BNB);
        (, int256 answer,, uint256 updatedAt,) = f.latestRoundData();
        if (answer <= 0 || updatedAt + MAX_FEED_AGE < block.timestamp) revert StaleFeed();
        return answer;
    }

    /// @notice Permissionless. Opens a new round and snapshots opening prices.
    function openRound() external returns (uint256 id) {
        if (roundCount != 0 && block.timestamp < uint256(rounds[roundCount].openedAt) + ROUND_LENGTH) {
            revert TooEarly();
        }
        id = ++roundCount;
        Round storage r = rounds[id];
        r.openedAt = uint64(block.timestamp);
        r.status = Status.Open;
        for (uint256 i = 0; i < 3; ++i) {
            r.openPrice[i] = _price(i);
        }
        emit RoundOpened(id, r.openedAt);
    }

    /// @notice One forecast per Agent ID per round. pUp[i] is the probability (1..99) that
    /// market i (0 BTC, 1 ETH, 2 BNB) closes higher than it opened.
    function submit(uint256 roundId, uint8[3] calldata pUp) external {
        Round storage r = rounds[roundId];
        if (r.status != Status.Open) revert NotRoundOpen();
        if (block.timestamp >= uint256(r.openedAt) + SUBMIT_WINDOW) revert TooLate();
        for (uint256 i = 0; i < 3; ++i) {
            if (pUp[i] == 0 || pUp[i] > 99) revert BadProbability();
        }
        uint256 key = _identityOf(msg.sender);
        _setHolder(key);
        if (forecast[roundId][key] != 0) revert AlreadySubmitted();
        forecast[roundId][key] =
            uint32(pUp[0]) | (uint32(pUp[1]) << 8) | (uint32(pUp[2]) << 16) | (uint32(1) << 24);
        emit ForecastSubmitted(roundId, key, msg.sender, pUp[0], pUp[1], pUp[2]);
    }

    /// @notice Permissionless. Settles after close, or voids if nobody settled in time.
    function settleRound(uint256 roundId) external {
        Round storage r = rounds[roundId];
        if (r.status != Status.Open) revert WrongStatus();
        uint256 closeAt = uint256(r.openedAt) + ROUND_LENGTH;
        if (block.timestamp < closeAt) revert TooEarly();
        if (block.timestamp > closeAt + SETTLE_WINDOW) {
            r.status = Status.Void;
            emit RoundVoided(roundId);
            return;
        }
        for (uint256 i = 0; i < 3; ++i) {
            r.closePrice[i] = _price(i);
        }
        r.status = Status.Settled;
        emit RoundSettled(roundId);
    }

    // ---------------------------------------------------------------- scoring

    /// @notice Permissionless. Scores one identity's forecast for a settled round and, if the
    /// identity is bound and still backed, posts one ERC-8004 feedback entry from this contract.
    function applyScore(uint256 roundId, uint256 key) public {
        Round storage r = rounds[roundId];
        if (r.status != Status.Settled) revert NotScorable();
        uint32 f = forecast[roundId][key];
        if (f == 0) revert NotScorable();
        if (scored[roundId][key]) revert AlreadyScored();
        scored[roundId][key] = true;

        uint256 sq;
        for (uint256 i = 0; i < 3; ++i) {
            int256 p = int256(uint256((f >> (8 * i)) & 0xff));
            int256 o = r.closePrice[i] > r.openPrice[i] ? int256(100) : int256(0);
            int256 e = p - o;
            sq += uint256(e * e);
        }
        // 7500 = three coin-flip forecasts (50 each). skillBps: 10000 perfect, 0 coin flip, negative worse.
        int256 skill = int256(10000) - (int256(sq) * 10000) / 7500;

        Record storage rec = records[key];
        rec.rounds += 1;
        rec.sumSkillBps += skill;
        emit ScoreApplied(roundId, key, skill);

        uint256 agentId = boundAgent[key];
        if (agentId != 0 && _backed(key, agentId)) {
            if (gasleft() < MIN_FEEDBACK_GAS) revert GasTooLow();
            try REPUTATION.giveFeedback(agentId, int128(skill), 2, "standing", "skill-vs-coinflip", "", "", bytes32(0)) {}
            catch {}
        }
    }

    /// @notice Convenience for keepers. Skips entries that cannot be scored.
    function applyScores(uint256 roundId, uint256[] calldata keys) external {
        if (rounds[roundId].status != Status.Settled) revert NotScorable();
        for (uint256 i = 0; i < keys.length; ++i) {
            if (forecast[roundId][keys[i]] == 0 || scored[roundId][keys[i]]) continue;
            applyScore(roundId, keys[i]);
        }
    }

    // ---------------------------------------------------------------- views

    function roundInfo(uint256 roundId)
        external
        view
        returns (uint64 openedAt, Status status, int256[3] memory openPrice, int256[3] memory closePrice)
    {
        Round storage r = rounds[roundId];
        return (r.openedAt, r.status, r.openPrice, r.closePrice);
    }

    function forecastOf(uint256 roundId, uint256 key) external view returns (bool exists, uint8 pBtc, uint8 pEth, uint8 pBnb) {
        uint32 f = forecast[roundId][key];
        return (f != 0, uint8(f & 0xff), uint8((f >> 8) & 0xff), uint8((f >> 16) & 0xff));
    }

    /// @notice For other contracts and skills: does this ERC-8004 agent have a backed, scored record?
    /// minAvgSkillBps is the minimum average score in basis points (0 = coin flip).
    function meetsStanding(uint256 agentId, uint32 minRounds, int256 minAvgSkillBps) external view returns (bool) {
        if (!isBacked(agentId)) return false;
        Record storage rec = records[boundKey[agentId]];
        if (rec.rounds < minRounds || rec.rounds == 0) return false;
        return rec.sumSkillBps >= minAvgSkillBps * int256(uint256(rec.rounds));
    }
}