import fs from 'node:fs';
import { createPublicClient, createWalletClient, http, parseAbi, parseAbiItem, formatEther } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { bsc } from 'viem/chains';

try { process.loadEnvFile('.env'); } catch {}
const PK = process.env.PRIVATE_KEY;
if (!PK) {
  console.error('PRIVATE_KEY is missing in .env');
  process.exit(1);
}

const STANDING = '0x2566053bb9985117A060828B2B92D67fecdd2Bd6';
const RPC = process.env.BSC_RPC || 'https://bsc-dataseed.bnbchain.org';
const LOGS_RPC = process.env.BSC_LOGS_RPC || 'https://bsc-rpc.publicnode.com';
const START_BLOCK = 136281000n; // shortly before deployment
const ROUND = 86400n;
const SETTLE_WINDOW = 21600n;
const DO_SCORE = process.env.KEEPER_SCORE === '1';
const MIN_BAL = 50_000_000_000_000n; // 0.00005 BNB: below this, skip scoring

const abi = parseAbi([
  'function roundCount() view returns (uint256)',
  'function roundInfo(uint256) view returns (uint64 openedAt, uint8 status, int256[3] openPrice, int256[3] closePrice)',
  'function scored(uint256,uint256) view returns (bool)',
  'function openRound() returns (uint256)',
  'function settleRound(uint256)',
  'function applyScore(uint256 roundId, uint256 key)',
]);
const submitted = parseAbiItem(
  'event ForecastSubmitted(uint256 indexed roundId, uint256 indexed key, address holder, uint8 pBtc, uint8 pEth, uint8 pBnb)'
);

const account = privateKeyToAccount(PK);
const pub = createPublicClient({ chain: bsc, transport: http(RPC) });
const logsPub = createPublicClient({ chain: bsc, transport: http(LOGS_RPC) });
const wallet = createWalletClient({ account, chain: bsc, transport: http(RPC) });

const STATE_FILE = 'keeper-state.json';
let state = fs.existsSync(STATE_FILE)
  ? JSON.parse(fs.readFileSync(STATE_FILE, 'utf8'))
  : { cursor: START_BLOCK.toString(), keys: {} };
const save = () => fs.writeFileSync(STATE_FILE, JSON.stringify(state, null, 2));
const log = (m) => console.log(`[${new Date().toISOString()}] ${m}`);

const info = (id) => pub.readContract({ address: STANDING, abi, functionName: 'roundInfo', args: [id] });

async function send(functionName, args = [], gas) {
  try {
    const { request } = await pub.simulateContract({ address: STANDING, abi, functionName, args, account });
    const gasPrice = await pub.getGasPrice();
    const hash = await wallet.writeContract({ ...request, type: 'legacy', gasPrice, ...(gas ? { gas } : {}) });
    log(`${functionName}(${args.join(',')}) sent ${hash}`);
    const rc = await pub.waitForTransactionReceipt({ hash });
    log(`  result: ${rc.status}, gas used ${rc.gasUsed}`);
    return rc.status === 'success';
  } catch (e) {
    log(`${functionName}(${args.join(',')}) skipped: ${(e.shortMessage || e.message).split('\n')[0]}`);
    return false;
  }
}

async function scanLogs() {
  const head = await logsPub.getBlockNumber();
  let from = BigInt(state.cursor);
  const startCursor = from;
  let newKey = false;
  let step = 2000n;
  while (from <= head) {
    const to = from + step - 1n > head ? head : from + step - 1n;
    try {
      const logs = await logsPub.getLogs({ address: STANDING, event: submitted, fromBlock: from, toBlock: to });
      for (const l of logs) {
        const r = l.args.roundId.toString();
        const k = l.args.key.toString();
        state.keys[r] ??= [];
        if (!state.keys[r].includes(k)) { state.keys[r].push(k); newKey = true; }
      }
      from = to + 1n;
      state.cursor = from.toString();
    } catch (e) {
      if (step > 100n) step = step / 2n;
      else throw e;
    }
  }
  if (newKey || BigInt(state.cursor) - startCursor > 40000n) save();
}

async function tick() {
  const now = BigInt(Math.floor(Date.now() / 1000));
  const bal = await pub.getBalance({ address: account.address });
  log(`keeper balance ${formatEther(bal)} BNB`);

  let count = await pub.readContract({ address: STANDING, abi, functionName: 'roundCount' });
  if (count === 0n) {
    await send('openRound');
  } else {
    const [openedAt] = await info(count);
    if (now >= openedAt + ROUND) await send('openRound');
  }

  count = await pub.readContract({ address: STANDING, abi, functionName: 'roundCount' });
  const firstId = count > 4n ? count - 4n : 1n;
  for (let id = firstId; id <= count; id++) {
    const [openedAt, status] = await info(id);
    const closeAt = openedAt + ROUND;
    if (status === 1 && now >= closeAt && now <= closeAt + SETTLE_WINDOW) {
      await send('settleRound', [id]);
    } else if (status === 1 && now > closeAt + SETTLE_WINDOW) {
      log(`round ${id} is past its settle window (it will show as void once someone settles)`);
    }
  }

  await scanLogs();
  const distinct = new Set(Object.values(state.keys).flat()).size;
  log(`distinct Agent IDs that have submitted so far: ${distinct}`);

  if (DO_SCORE && bal >= MIN_BAL) {
    for (let id = firstId; id <= count; id++) {
      const [, status] = await info(id);
      if (status !== 2) continue;
      for (const k of state.keys[id.toString()] ?? []) {
        const done = await pub.readContract({ address: STANDING, abi, functionName: 'scored', args: [id, BigInt(k)] });
        if (!done) await send('applyScore', [id, BigInt(k)], 800000n);
      }
    }
  }
}

const once = process.argv.includes('--once');
log(`keeper ${account.address} watching ${STANDING}`);
do {
  try {
    await tick();
  } catch (e) {
    log('tick error: ' + (e.shortMessage || e.message).split('\n')[0]);
  }
  if (!once) await new Promise((r) => setTimeout(r, 60_000));
} while (!once);