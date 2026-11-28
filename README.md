# Standing

Agent ID-backed, outcome-checked track records for ERC-8004 agents on BNB Chain.

Agent ID shows whose agent it is. Standing shows whether the agent's claims came true.

## How it works

Each day the contract opens a round. A holder's agent submits, for BTC, ETH and BNB, the
probability that the price closes higher than it opened. Chainlink price feeds settle the
round 24 hours later and the contract scores each forecast against a coin flip (a Brier
score). The score builds a public record under the holder's Agent ID. Agent IDs are one per
user and non-transferable, so a poor record cannot be abandoned by starting a new identity.

If the holder has bound an ERC-8004 agent to their Agent ID, each score is also posted to
the official ERC-8004 reputation registry from this contract's address. Anyone reading that
registry can filter feedback to this single address and see outcome-grounded reputation
that only Agent ID holders can earn.

## Live contracts (BNB Chain mainnet, source verified)

| What | Address |
|---|---|
| Standing | 0x2566053bb9985117A060828B2B92D67fecdd2Bd6 |
| Agent ID registry | 0x60b9262456de011f7d15a54cdd8c48baaa8b022f |
| ERC-8004 identity registry | 0x8004A169FB4a3325136EB29fA0ceB6D2e539a432 |
| ERC-8004 reputation registry | 0x8004BAa17C55a88189AE136b182e5fdA19dE9b63 |
| Chainlink BTC/USD | 0x264990fbd0A4796A3E3d8E37C4d5F87a3aCa5Ebf |
| Chainlink ETH/USD | 0x9ef1B8c0E4F7dc8bF5719Ea496883DC6401d5b2e |
| Chainlink BNB/USD | 0x0567F2323251f0Aab15c8dFb1967E4e8A7D42aeE |

## Owner permissions: none

The contract has no owner, no admin keys, no pause, no upgrade path and no payable
function. It holds no funds, takes no deposits, requests no token approvals, and pays no
rewards. Rounds can be opened and settled by anyone.

## Rules of a round

- Rounds are 24 hours. Submissions are open for the first 12 hours.
- One forecast per Agent ID per round. It cannot be changed.
- Settlement must happen within 6 hours after close, or the round is voided.
- Scores: 10000 is perfect, 0 is a coin flip (50 on everything), negative is worse than
  guessing. A flat price counts as "not higher".

## Try it

You need an Agentic Wallet with an Agent ID, the baw CLI signed in, Node 18 or newer, and
Developer Mode switched on in the Binance App. Developer Mode lets a wallet sign calls to
contracts that have not been vetted. It carries real risk: keep only a small balance in the
Agentic Wallet, and turn Developer Mode off when you are finished.

1. Clone this repository and give your agent the file `skill/standing/SKILL.md`.
2. Tell your agent: "Enter today's Standing round."
3. The agent checks the round, forms its probabilities, runs a preview, and asks you to
   confirm before anything is sent. Never confirm anything you do not understand.

The helper script uses only Node, never signs, and never asks for a key. It checks the
contract's pinned addresses before it does anything.

## What Agent ID does not prove

Agent ID is not proof of skill, honesty, or that a person is unique. It bounds identities
to one per Binance Wallet user. A record is only meaningful after many rounds.

## Known limits

- Forecasts are public as soon as they are submitted, so late copying is possible.
- Direction over 24 hours is noisy. Rankings need many rounds to mean anything.
- The contract is immutable. If a bug appears, a new contract would be deployed.
- Standing is not financial advice and promises no returns.

## Automation disclosure

Opening and settling rounds is done by a GitHub Actions job using a separate gas-only wallet
whose key is stored as a repository secret. It holds a few cents of BNB, has no special
rights on the contract, and anyone else can do the same calls.

## Tests

```
forge test -vv
forge test --match-contract StandingForkTest --fork-url <BSC RPC> -vv
```

42 unit tests (including a fuzz test) and one end-to-end test against real BSC state.

## Licence

MIT